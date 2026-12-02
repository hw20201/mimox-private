// Package sysproxy sets and restores the desktop system proxy (SPEC §6.2,
// docs/architecture/runtime-contract.md §4 "Windows 用户态与系统代理").
//
// Ownership is decided from a persistent receipt, written before the first
// registry write: the exact original values (present or not, type, raw
// bytes), the values MimoX writes, and the stage. Setting re-reads every
// value right before writing it and stops when another program changed it;
// restoring writes back only the fields that still hold MimoX's own value.
// When MimoX values and foreign values are mixed, or when ownership cannot
// be proven at all, nothing is written, the receipt is kept and the caller
// gets a conflict or unknown-owner result for an explicit repair. The
// registry has no cross-process compare-and-swap: re-reading right before
// and after writing narrows, but cannot close, the window in which another
// program writes at the same time.
//
// Only a receipt of a takeover that completed (applied, or restoring one
// that did) is evidence of ownership. A pending receipt (a Set that never
// finished: killed, or stopped and unable to persist what it saw) and an
// unresolved one (a Set stopped with MimoX values left) are not: nothing is
// restored from them automatically, only by the user's explicit repair.
// Operations on one receipt are serialized across processes ([lock]).
package sysproxy

import (
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"unicode/utf16"
)

// Registry value types (winnt.h).
const (
	TypeNone     uint32 = 0
	TypeSZ       uint32 = 1
	TypeExpandSZ uint32 = 2
	TypeDWORD    uint32 = 4
	typeMax      uint32 = 11 // REG_QWORD
)

// The four Internet Settings values MimoX writes, in write order.
var Fields = []string{"ProxyEnable", "ProxyServer", "ProxyOverride", "AutoConfigURL"}

// Value is one registry value exactly as found: absent, or a type and the
// raw bytes the registry returned (strings keep whatever terminators they
// had). Decoding for display is separate ([Decode]).
type Value struct {
	Present bool   `json:"present"`
	Type    uint32 `json:"type,omitempty"`
	Data    []byte `json:"data,omitempty"`
}

// Equal compares presence, type and bytes.
func (v Value) Equal(o Value) bool {
	if v.Present != o.Present {
		return false
	}
	return !v.Present || (v.Type == o.Type && bytes.Equal(v.Data, o.Data))
}

func (v Value) valid() error {
	if !v.Present {
		if v.Type != 0 || len(v.Data) != 0 {
			return errors.New("absent value with a type or data")
		}
		return nil
	}
	if v.Type > typeMax {
		return fmt.Errorf("unknown registry type %d", v.Type)
	}
	if v.Type == TypeDWORD && len(v.Data) != 4 {
		return fmt.Errorf("REG_DWORD with %d bytes", len(v.Data))
	}
	return nil
}

// Snapshot holds the values of [Fields] by name.
type Snapshot map[string]Value

func (s Snapshot) valid() error {
	if len(s) != len(Fields) {
		return fmt.Errorf("%d values, want %d", len(s), len(Fields))
	}
	for _, f := range Fields {
		v, ok := s[f]
		if !ok {
			return fmt.Errorf("%s missing", f)
		}
		if err := v.valid(); err != nil {
			return fmt.Errorf("%s: %w", f, err)
		}
	}
	return nil
}

// Store reads and writes the user's Internet Settings. Read fails as a
// whole when a value cannot be read (for example access denied); a value
// that does not exist is returned as not Present.
type Store interface {
	Read() (Snapshot, error)
	// Write sets a value exactly (type and bytes), or deletes it when v is
	// not Present.
	Write(name string, v Value) error
	// Notify tells WinINet-based programs that the settings changed.
	Notify()
}

// Settings is the decoded view of a snapshot (`mimox-core sysproxy get`,
// and the format of backups written before receipts existed).
type Settings struct {
	Enabled bool   `json:"enabled"`
	Server  string `json:"server"`
	Bypass  string `json:"bypass"`
	PACURL  string `json:"pac_url"`
}

// DefaultBypass keeps local and LAN traffic off the proxy.
const DefaultBypass = "localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>"

// ErrUnsupported is returned on platforms without an implementation yet.
var ErrUnsupported = errors.New("system proxy is not supported on this platform yet")

// ErrExternalChange: another program changed a value while MimoX was
// setting the proxy; MimoX did not take over.
var ErrExternalChange = errors.New("another program changed the system proxy while MimoX was setting it")

// ErrOwnershipUnresolved: a receipt whose ownership is unknown or in
// conflict must be repaired before MimoX sets the proxy again.
var ErrOwnershipUnresolved = errors.New("the system proxy has an unresolved MimoX receipt; repair it first")

// DWORD builds a REG_DWORD value.
func DWORD(n uint32) Value {
	b := make([]byte, 4)
	binary.LittleEndian.PutUint32(b, n)
	return Value{Present: true, Type: TypeDWORD, Data: b}
}

// SZ builds a REG_SZ value as Windows stores one written by RegSetValueEx
// with a terminated string: UTF-16LE plus one NUL.
func SZ(s string) Value {
	u := append(utf16.Encode([]rune(s)), 0)
	b := make([]byte, 2*len(u))
	for i, c := range u {
		binary.LittleEndian.PutUint16(b[2*i:], c)
	}
	return Value{Present: true, Type: TypeSZ, Data: b}
}

// str decodes a string value for display: up to the first NUL.
func (v Value) str() string {
	if !v.Present || (v.Type != TypeSZ && v.Type != TypeExpandSZ) {
		return ""
	}
	n := len(v.Data) / 2
	u := make([]uint16, 0, n)
	for i := 0; i < n; i++ {
		c := binary.LittleEndian.Uint16(v.Data[2*i:])
		if c == 0 {
			break
		}
		u = append(u, c)
	}
	return string(utf16.Decode(u))
}

func (v Value) dword() (uint32, bool) {
	if !v.Present || v.Type != TypeDWORD || len(v.Data) < 4 {
		return 0, false
	}
	return binary.LittleEndian.Uint32(v.Data), true
}

// Decode gives the settings view of a snapshot.
func Decode(s Snapshot) Settings {
	en, _ := s["ProxyEnable"].dword()
	return Settings{
		Enabled: en == 1,
		Server:  s["ProxyServer"].str(),
		Bypass:  s["ProxyOverride"].str(),
		PACURL:  s["AutoConfigURL"].str(),
	}
}

// Desired is what MimoX writes to point the system at server.
func Desired(server, bypass string) Snapshot {
	if bypass == "" {
		bypass = DefaultBypass
	}
	return Snapshot{
		"ProxyEnable":   DWORD(1),
		"ProxyServer":   SZ(server),
		"ProxyOverride": SZ(bypass),
		"AutoConfigURL": {},
	}
}

// ---------------------------------------------------------------- receipt

// Receipt stages.
//
//	pending → applied → restoring → (removed)
//	pending → unresolved            (Set stopped, MimoX values left)
//	pending | unresolved → (removed) by an explicit repair, or once every
//	                       value is the original again
//
// pending and unresolved are never trusted for an automatic restore.
const (
	StagePending    = "pending"    // written before the first registry write; Set not finished
	StageApplied    = "applied"    // all values read back as Desired
	StageRestoring  = "restoring"  // restoring an applied takeover started
	StageUnresolved = "unresolved" // Set stopped and could not take everything back
)

// Receipt is the persistent evidence of a MimoX takeover of the user's
// system proxy. Original stays the earliest foreign state across port
// changes; Desired is what MimoX last wrote.
type Receipt struct {
	V        int      `json:"v"`
	Stage    string   `json:"stage"`
	Original Snapshot `json:"original"`
	Desired  Snapshot `json:"desired"`
	// Why the takeover stopped (unresolved only).
	Reason string `json:"reason,omitempty"`

	// Legacy: read from a pre-receipt backup. It recorded the original
	// only; what MimoX wrote, and so who owns the current values, is unknown.
	Legacy bool `json:"-"`
}

// trusted: the receipt proves which values MimoX wrote, so a restore may
// act on it without asking. A Set that did not complete proves nothing
// about values equal to MimoX's (another program may have written them).
func (r *Receipt) trusted() bool {
	return !r.Legacy && (r.Stage == StageApplied || r.Stage == StageRestoring)
}

const receiptVersion = 1

// ErrInvalidReceipt wraps every reason a receipt file cannot be used. The
// file is never removed or acted on in that case.
var ErrInvalidReceipt = errors.New("invalid system proxy receipt")

// LoadReceipt reads the receipt at path; nil when there is none. A receipt
// must match version 1 exactly (all four values, known stage, valid value
// shapes, no unknown fields). A backup from an older MimoX (the exact
// Settings JSON it wrote) is read as a legacy receipt.
func LoadReceipt(path string) (*Receipt, error) {
	buf, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	bad := func(why error) error { return fmt.Errorf("%w %s: %v", ErrInvalidReceipt, path, why) }
	var probe map[string]json.RawMessage
	if err := json.Unmarshal(buf, &probe); err != nil {
		return nil, bad(err)
	}
	if rawV, ok := probe["v"]; ok {
		var v int
		if err := json.Unmarshal(rawV, &v); err != nil {
			return nil, bad(fmt.Errorf("version: %w", err))
		}
		if v != receiptVersion {
			return nil, bad(fmt.Errorf("version %d, this MimoX reads %d", v, receiptVersion))
		}
		var r Receipt
		dec := json.NewDecoder(bytes.NewReader(buf))
		dec.DisallowUnknownFields()
		if err := dec.Decode(&r); err != nil {
			return nil, bad(err)
		}
		switch r.Stage {
		case StagePending, StageApplied, StageRestoring, StageUnresolved:
		default:
			return nil, bad(fmt.Errorf("stage %q", r.Stage))
		}
		if err := r.Original.valid(); err != nil {
			return nil, bad(fmt.Errorf("original: %w", err))
		}
		if err := r.Desired.valid(); err != nil {
			return nil, bad(fmt.Errorf("desired: %w", err))
		}
		return &r, nil
	}
	return loadLegacy(probe, bad)
}

// loadLegacy accepts only what older versions wrote: exactly the four
// Settings keys with their JSON types.
func loadLegacy(probe map[string]json.RawMessage, bad func(error) error) (*Receipt, error) {
	if len(probe) != 4 {
		return nil, bad(fmt.Errorf("legacy backup with %d keys, want enabled/server/bypass/pac_url", len(probe)))
	}
	var old Settings
	for key, dst := range map[string]any{"enabled": &old.Enabled, "server": &old.Server, "bypass": &old.Bypass, "pac_url": &old.PACURL} {
		raw, ok := probe[key]
		if !ok {
			return nil, bad(fmt.Errorf("legacy backup without %q", key))
		}
		if err := json.Unmarshal(raw, dst); err != nil {
			return nil, bad(fmt.Errorf("legacy %q: %w", key, err))
		}
	}
	str := func(s string) Value {
		if s == "" {
			return Value{}
		}
		return SZ(s)
	}
	en := uint32(0)
	if old.Enabled {
		en = 1
	}
	orig := Snapshot{"ProxyEnable": DWORD(en), "ProxyServer": str(old.Server), "ProxyOverride": str(old.Bypass), "AutoConfigURL": str(old.PACURL)}
	return &Receipt{V: receiptVersion, Stage: StageApplied, Legacy: true, Original: orig}, nil
}

func saveReceipt(path string, r *Receipt) error {
	if r.Legacy {
		return errors.New("system proxy: a legacy backup is never rewritten")
	}
	r.V = receiptVersion
	buf, err := json.Marshal(r)
	if err != nil {
		return err
	}
	return writeReceipt(path, buf)
}

// writeReceipt persists a receipt; replaced in tests to fail a write.
var writeReceipt = writeAtomic

// removeReceipt drops a settled receipt; replaced in tests to fail it.
var removeReceipt = os.Remove

// dropReceipt removes the receipt once MimoX holds nothing more. When that
// fails, the result is not reported (the caller gets only the error): the
// receipt stays, and a later restore settles it from what is on disk.
func dropReceipt(res Result, path string) (Result, error) {
	if err := removeReceipt(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return Result{}, fmt.Errorf("system proxy: remove the receipt: %w", err)
	}
	return res, nil
}

func writeAtomic(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".sysproxy-*.tmp")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// ---------------------------------------------------------------- ownership

// Ownership says, field by field, who the current value belongs to.
type Ownership struct {
	// Fields still holding MimoX's value (different from the original).
	Ours []string `json:"ours"`
	// Fields holding a value neither original nor MimoX's: another program
	// (or the user) changed them.
	External []string `json:"external"`
	// Fields whose owner cannot be told (legacy backup: MimoX's values were
	// never recorded).
	Unknown []string `json:"unknown"`
}

// Classify compares cur with the receipt. A field equal to both the
// original and MimoX's value counts as neither. With a receipt that is not
// trusted (legacy, pending, unresolved) every field different from the
// original is Unknown: MimoX cannot prove it wrote it.
func Classify(cur Snapshot, r *Receipt) Ownership {
	return classify(cur, r, !r.trusted())
}

// classify with untrusted false reads the receipt as evidence as is (Set
// does so with the receipt it holds in memory and has just checked).
func classify(cur Snapshot, r *Receipt, untrusted bool) Ownership {
	o := Ownership{Ours: []string{}, External: []string{}, Unknown: []string{}}
	for _, f := range Fields {
		c, orig := cur[f], r.Original[f]
		if r.Legacy || untrusted {
			if !c.Equal(orig) {
				o.Unknown = append(o.Unknown, f)
			}
			continue
		}
		want := r.Desired[f]
		switch {
		case c.Equal(want) && !c.Equal(orig):
			o.Ours = append(o.Ours, f)
		case !c.Equal(orig) && !c.Equal(want):
			o.External = append(o.External, f)
		}
	}
	return o
}

// ---------------------------------------------------------------- operations

// Set points the system proxy at server. The receipt is written first; a
// port change keeps the earliest original, and a value another program set
// in between becomes the original to come back to. Each value is re-read
// right before it is written: when another program changed it since the
// first read, MimoX records that value as the original, puts back what it
// already wrote and returns [ErrExternalChange] (fail closed).
func Set(st Store, server, bypass, receiptPath string) error {
	unlock, err := lock(receiptPath)
	if err != nil {
		return err
	}
	defer unlock()
	prev, err := LoadReceipt(receiptPath)
	if err != nil {
		return err
	}
	cur, err := st.Read()
	if err != nil {
		return err
	}
	if prev != nil && !prev.trusted() {
		// A receipt that proves nothing (an old backup, a Set that did not
		// finish): carrying its MimoX values over would count another
		// program's equal value as MimoX's. Only when every value is the
		// original again is there nothing to carry over.
		if len(differing(cur, prev.Original)) > 0 {
			return ErrOwnershipUnresolved
		}
		prev = nil
	}
	desired := Desired(server, bypass)
	orig := Snapshot{}
	for _, f := range Fields {
		orig[f] = cur[f]
		if prev != nil && (cur[f].Equal(prev.Original[f]) || (!prev.Legacy && cur[f].Equal(prev.Desired[f]))) {
			orig[f] = prev.Original[f]
		}
	}
	r := &Receipt{Stage: StagePending, Original: orig, Desired: desired}
	if err := saveReceipt(receiptPath, r); err != nil {
		return err
	}
	var written []string
	for _, f := range Fields {
		now, err := st.Read()
		if err != nil {
			return abortSet(st, r, receiptPath, written, nil, fmt.Errorf("system proxy: re-read before writing %s: %w", f, err))
		}
		// Any change since the first read is another program's, even one
		// that equals MimoX's value: skipping it would let a later restore
		// take that program's value for MimoX's and write over it.
		if !now[f].Equal(cur[f]) {
			return abortSet(st, r, receiptPath, written, Snapshot{f: now[f]}, fmt.Errorf("%w (%s)", ErrExternalChange, f))
		}
		if now[f].Equal(desired[f]) {
			// Already MimoX's value before this Set touched it (its own
			// earlier takeover, or the original): nothing to write.
			continue
		}
		if err := st.Write(f, desired[f]); err != nil {
			return abortSet(st, r, receiptPath, written, nil, fmt.Errorf("system proxy: write %s: %w", f, err))
		}
		written = append(written, f)
	}
	st.Notify()
	back, err := st.Read()
	if err != nil {
		// The receipt stays pending: nothing is restored from it unasked.
		return fmt.Errorf("system proxy: read back: %w", err)
	}
	if diff := differing(back, desired); len(diff) > 0 {
		foreign := Snapshot{}
		for _, f := range diff {
			foreign[f] = back[f]
		}
		return abortSet(st, r, receiptPath, written, foreign, fmt.Errorf("%w (%s)", ErrExternalChange, strings.Join(diff, ", ")))
	}
	r.Stage = StageApplied
	if err := saveReceipt(receiptPath, r); err != nil {
		// The receipt on disk stays pending: a later restore will not act
		// on it unasked, although every value is MimoX's.
		return fmt.Errorf("system proxy: record the takeover: %w", err)
	}
	return nil
}

// abortSet stops a takeover that cannot finish. foreign holds the values
// Set saw another program write (field → value as observed); each becomes
// the original as is, also when it equals MimoX's value. The receipt is
// marked unresolved and persisted before anything is put back. The values
// MimoX already wrote are put back where they still hold MimoX's value; the
// receipt is removed only when the read-back shows nothing of MimoX's left
// (judged from the evidence in memory, which has the foreign values).
// Otherwise it stays, and no restore acts on it unasked: unresolved when it
// could be saved, still pending (equally untrusted) when the disk refused
// every save. The returned error keeps every cause.
func abortSet(st Store, r *Receipt, receiptPath string, written []string, foreign Snapshot, cause error) error {
	for f, v := range foreign {
		r.Original[f] = v
	}
	r.Stage, r.Reason = StageUnresolved, cause.Error()
	errs := []error{cause}
	var saveErr error
	if err := saveReceipt(receiptPath, r); err != nil {
		saveErr = fmt.Errorf("system proxy: update the receipt: %w", err)
	}
	if err := writeBack(st, r.Original, r.Desired, written); err != nil {
		errs = append(errs, fmt.Errorf("system proxy: take back MimoX's values: %w", err))
	}
	back, err := st.Read()
	if err != nil {
		errs = append(errs, fmt.Errorf("system proxy: read back after stopping: %w", err))
	} else if own := classify(back, r, false); len(own.Ours) == 0 {
		// Nothing of MimoX's is left: the receipt (stale or not) goes, and
		// a failed update of it no longer matters.
		if err := removeReceipt(receiptPath); err != nil && !errors.Is(err, os.ErrNotExist) {
			errs = append(errs, saveErr, fmt.Errorf("system proxy: remove the receipt: %w", err))
		}
		return errors.Join(errs...)
	}
	if saveErr != nil {
		errs = append(errs, saveErr)
		if err := saveReceipt(receiptPath, r); err != nil {
			errs = append(errs, fmt.Errorf("system proxy: update the receipt again: %w", err))
		}
	}
	return errors.Join(append(errs, ErrOwnershipUnresolved)...)
}

// Restore outcomes.
const (
	OutcomeNothing      = "nothing"       // no receipt: MimoX holds nothing
	OutcomeRestored     = "restored"      // MimoX's values were put back to the original
	OutcomeOriginal     = "original"      // already the original; receipt dropped
	OutcomeKeptExternal = "kept_external" // another program took over; its settings were kept
	OutcomeConflict     = "conflict"      // mixed MimoX and foreign values; nothing written
	OutcomeUnknownOwner = "unknown_owner" // a legacy backup cannot prove who set the values; nothing written
	OutcomeUnresolved   = "unresolved"    // a Set that did not complete: ownership unproven; nothing written
)

// Result of [Restore] and [Repair].
type Result struct {
	Outcome string `json:"outcome"`
	Ownership
	// Why the receipt is unresolved (OutcomeUnresolved).
	Reason string `json:"reason,omitempty"`
}

func unresolved(r *Receipt, own Ownership) Result {
	why := r.Reason
	if why == "" {
		why = "a system proxy takeover did not finish"
	}
	return Result{Outcome: OutcomeUnresolved, Ownership: own, Reason: why}
}

// Restore gives the system proxy back. It writes only fields that still
// hold MimoX's value; with foreign values present, or when ownership
// cannot be proven, it writes nothing. The receipt is removed once the
// original is read back (or nothing of MimoX's is left), and kept on a
// conflict, an unknown owner or an error.
func Restore(st Store, receiptPath string) (Result, error) {
	unlock, err := lock(receiptPath)
	if err != nil {
		return Result{}, err
	}
	defer unlock()
	r, err := LoadReceipt(receiptPath)
	if err != nil || r == nil {
		return Result{Outcome: OutcomeNothing}, err
	}
	cur, err := st.Read()
	if err != nil {
		return Result{}, err
	}
	own := Classify(cur, r)
	switch {
	case r.Legacy && len(own.Unknown) > 0:
		return Result{Outcome: OutcomeUnknownOwner, Ownership: own}, nil
	case len(own.Unknown) > 0:
		// Pending or unresolved: the receipt cannot prove which values are
		// MimoX's. Nothing is written; the receipt stays for a repair.
		return unresolved(r, own), nil
	case len(own.External) > 0 && len(own.Ours) > 0:
		// Another program changed some values while others still hold
		// MimoX's (even when it moved ProxyServer: an original PAC URL or
		// switch state MimoX replaced is still only in the receipt).
		// Nothing is written; the receipt stays until the user decides.
		return Result{Outcome: OutcomeConflict, Ownership: own}, nil
	case len(own.External) > 0:
		// Nothing of MimoX's is left: a complete takeover. Kept as is.
		return dropReceipt(Result{Outcome: OutcomeKeptExternal, Ownership: own}, receiptPath)
	case len(own.Ours) == 0:
		// Every value is the original (also for an untrusted receipt):
		// nothing to write, nothing left to protect.
		return dropReceipt(Result{Outcome: OutcomeOriginal, Ownership: own}, receiptPath)
	}
	r.Stage = StageRestoring
	if err := saveReceipt(receiptPath, r); err != nil {
		return Result{}, err
	}
	if err := writeBack(st, r.Original, r.Desired, own.Ours); err != nil {
		return Result{}, err
	}
	return confirm(st, r, receiptPath, OutcomeRestored)
}

// Repair settles a conflict, an unknown owner or an unresolved receipt at
// the user's explicit request: original puts every field back to the
// original (overwriting what is there now, which the user is warned of);
// otherwise the current settings are kept and MimoX forgets its takeover.
func Repair(st Store, receiptPath string, original bool) (Result, error) {
	unlock, err := lock(receiptPath)
	if err != nil {
		return Result{}, err
	}
	defer unlock()
	r, err := LoadReceipt(receiptPath)
	if err != nil || r == nil {
		return Result{Outcome: OutcomeNothing}, err
	}
	cur, err := st.Read()
	if err != nil {
		return Result{}, err
	}
	own := Classify(cur, r)
	if !original {
		return dropReceipt(Result{Outcome: OutcomeKeptExternal, Ownership: own}, receiptPath)
	}
	// Each field is re-read right before its write and skipped unless it
	// still holds the value read above: a change made while repairing
	// (another program, or the user) is kept, the read-back reports it as
	// a conflict and the receipt stays for another repair. The registry
	// has no compare-and-swap, so a change between that re-read and the
	// write can still be lost; the window is only narrowed.
	if err := writeBack(st, r.Original, cur, differing(cur, r.Original)); err != nil {
		return Result{}, err
	}
	return confirm(st, r, receiptPath, OutcomeRestored)
}

// Status reports ownership without writing anything; nil without a receipt.
func Status(st Store, receiptPath string) (*Ownership, error) {
	unlock, err := lock(receiptPath)
	if err != nil {
		return nil, err
	}
	defer unlock()
	r, err := LoadReceipt(receiptPath)
	if err != nil || r == nil {
		return nil, err
	}
	cur, err := st.Read()
	if err != nil {
		return nil, err
	}
	own := Classify(cur, r)
	return &own, nil
}

// writeBack restores fields in reverse write order (PAC and bypass before
// the switch that turns the proxy off). With expect set, each field is
// re-read right before its write and skipped unless it still holds the
// expected (MimoX's) value: a program that wrote in between keeps its value
// and the read-back reports the conflict.
func writeBack(st Store, orig, expect Snapshot, fields []string) error {
	set := map[string]bool{}
	for _, f := range fields {
		set[f] = true
	}
	defer st.Notify()
	for i := len(Fields) - 1; i >= 0; i-- {
		f := Fields[i]
		if !set[f] {
			continue
		}
		if expect != nil {
			now, err := st.Read()
			if err != nil {
				return fmt.Errorf("system proxy: re-read before restoring %s: %w", f, err)
			}
			if !now[f].Equal(expect[f]) {
				continue
			}
		}
		if err := st.Write(f, orig[f]); err != nil {
			return fmt.Errorf("system proxy: restore %s: %w", f, err)
		}
	}
	return nil
}

func confirm(st Store, r *Receipt, receiptPath, outcome string) (Result, error) {
	back, err := st.Read()
	if err != nil {
		return Result{}, fmt.Errorf("system proxy: read back: %w", err)
	}
	if diff := differing(back, r.Original); len(diff) > 0 {
		own := Classify(back, r)
		if len(own.External) > 0 {
			return Result{Outcome: OutcomeConflict, Ownership: own}, nil
		}
		if r.Legacy && len(own.Unknown) > 0 {
			return Result{Outcome: OutcomeUnknownOwner, Ownership: own}, nil
		}
		if len(own.Unknown) > 0 {
			// Changed while repairing an unresolved receipt: kept.
			return unresolved(r, own), nil
		}
		return Result{}, fmt.Errorf("system proxy: %s did not come back", strings.Join(diff, ", "))
	}
	return dropReceipt(Result{Outcome: outcome, Ownership: Classify(back, r)}, receiptPath)
}

func differing(a, b Snapshot) []string {
	var out []string
	for _, f := range Fields {
		if !a[f].Equal(b[f]) {
			out = append(out, f)
		}
	}
	return out
}

// OS is the user's real Internet Settings (nil where unsupported).
var OS Store = osStore()

// Observation is what the OS system proxy is right now and, from the
// receipt, which of it MimoX can prove is its own. Reading never writes.
type Observation struct {
	// Settings as the OS reports them now.
	Settings Settings `json:"settings"`
	// A receipt exists (MimoX may hold some values).
	Receipt bool `json:"receipt"`
	// Field ownership against the receipt; nil without one.
	Ownership *Ownership `json:"ownership,omitempty"`
	// Every value is exactly what the receipt says MimoX wrote (also when
	// some of them equal the original, which Ownership counts as nobody's).
	Applied bool `json:"applied,omitempty"`
	// Why the receipt could not be used (invalid): ownership unknown.
	ReceiptError string `json:"receipt_error,omitempty"`
	// The receipt's stage; pending or unresolved: ownership unproven.
	Stage string `json:"stage,omitempty"`
}

// Observe reads the system proxy and classifies it against the receipt
// without changing either. A failed registry read is an error (the state
// is unknown, never "off"); an invalid receipt still reports the settings.
func Observe(st Store, receiptPath string) (Observation, error) {
	unlock, err := lock(receiptPath)
	if err != nil {
		return Observation{}, err
	}
	defer unlock()
	cur, err := st.Read()
	if err != nil {
		return Observation{}, err
	}
	o := Observation{Settings: Decode(cur)}
	r, err := LoadReceipt(receiptPath)
	switch {
	case err != nil:
		o.Receipt, o.ReceiptError = true, err.Error()
	case r != nil:
		own := Classify(cur, r)
		o.Receipt, o.Ownership, o.Stage = true, &own, r.Stage
		o.Applied = r.trusted() && len(differing(cur, r.Desired)) == 0
	}
	return o, nil
}

// Get reads the current OS settings.
func Get() (Settings, error) {
	if OS == nil {
		return Settings{}, ErrUnsupported
	}
	s, err := OS.Read()
	return Decode(s), err
}
