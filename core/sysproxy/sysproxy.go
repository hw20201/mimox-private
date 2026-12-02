// Package sysproxy sets and restores the desktop system proxy (SPEC §6.2,
// docs/architecture/runtime-contract.md §4 "Windows 用户态与系统代理").
//
// Ownership is decided from a persistent receipt, written before the first
// registry write: the exact original values (present or not, type, bytes),
// the values MimoX writes, and the stage. Restoring writes back only the
// fields that still hold MimoX's own value; a field another program changed
// is never overwritten. When MimoX values and foreign values are mixed the
// current settings are kept and a conflict is reported for an explicit
// repair. The registry has no cross-process compare-and-swap: re-reading
// right before and after writing narrows, but cannot close, the window in
// which another program writes at the same time.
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

// Registry value types used here (winnt.h).
const (
	TypeSZ       uint32 = 1
	TypeExpandSZ uint32 = 2
	TypeDWORD    uint32 = 4
)

// The four Internet Settings values MimoX writes, in write order.
var Fields = []string{"ProxyEnable", "ProxyServer", "ProxyOverride", "AutoConfigURL"}

// Value is one registry value exactly as found: absent, or a type and raw
// bytes (strings without their terminating NUL).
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

// Snapshot holds the values of [Fields] by name.
type Snapshot map[string]Value

// Store reads and writes the user's Internet Settings. Read fails as a
// whole when a value cannot be read (for example access denied); a value
// that does not exist is returned as not Present.
type Store interface {
	Read() (Snapshot, error)
	// Write sets a value, or deletes it when v is not Present.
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

// DWORD builds a REG_DWORD value.
func DWORD(n uint32) Value {
	b := make([]byte, 4)
	binary.LittleEndian.PutUint32(b, n)
	return Value{Present: true, Type: TypeDWORD, Data: b}
}

// SZ builds a REG_SZ value (UTF-16LE, no terminator).
func SZ(s string) Value {
	u := utf16.Encode([]rune(s))
	b := make([]byte, 2*len(u))
	for i, c := range u {
		binary.LittleEndian.PutUint16(b[2*i:], c)
	}
	return Value{Present: true, Type: TypeSZ, Data: b}
}

func (v Value) str() string {
	if !v.Present || (v.Type != TypeSZ && v.Type != TypeExpandSZ) || len(v.Data)%2 != 0 {
		return ""
	}
	u := make([]uint16, len(v.Data)/2)
	for i := range u {
		u[i] = binary.LittleEndian.Uint16(v.Data[2*i:])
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
const (
	StagePending   = "pending"   // written before the first registry write
	StageApplied   = "applied"   // all values read back as Desired
	StageRestoring = "restoring" // restoring started
)

// Receipt is the persistent evidence of a MimoX takeover of the user's
// system proxy. Original stays the earliest foreign state across port
// changes; Desired is what MimoX last wrote.
type Receipt struct {
	V        int      `json:"v"`
	Stage    string   `json:"stage"`
	Original Snapshot `json:"original"`
	Desired  Snapshot `json:"desired"`
	// Legacy: converted from a pre-receipt backup; Desired is inferred.
	Legacy bool `json:"legacy,omitempty"`
}

const receiptVersion = 1

// LoadReceipt reads the receipt at path; nil when there is none. A backup
// from an older MimoX (plain Settings JSON) is converted: its original
// keeps only what that format recorded (an empty string reads as absent),
// and MimoX's values are inferred from what older versions wrote (enabled,
// a loopback server as found in cur, the default bypass, no PAC).
func LoadReceipt(path string, cur Snapshot) (*Receipt, error) {
	buf, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var probe struct {
		V int `json:"v"`
	}
	if err := json.Unmarshal(buf, &probe); err != nil {
		return nil, fmt.Errorf("system proxy receipt %s: %w", path, err)
	}
	if probe.V > receiptVersion {
		return nil, fmt.Errorf("system proxy receipt %s has version %d, newer than this MimoX", path, probe.V)
	}
	if probe.V == receiptVersion {
		var r Receipt
		if err := json.Unmarshal(buf, &r); err != nil {
			return nil, fmt.Errorf("system proxy receipt %s: %w", path, err)
		}
		return &r, nil
	}
	var old Settings
	if err := json.Unmarshal(buf, &old); err != nil {
		return nil, fmt.Errorf("system proxy backup %s: %w", path, err)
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
	server := Value{Present: true, Type: TypeSZ, Data: []byte("\x00not-mimox")}
	if s := cur["ProxyServer"].str(); strings.HasPrefix(s, "127.0.0.1:") {
		server = SZ(s)
	}
	return &Receipt{
		V:        receiptVersion,
		Stage:    StageApplied,
		Legacy:   true,
		Original: Snapshot{"ProxyEnable": DWORD(en), "ProxyServer": str(old.Server), "ProxyOverride": str(old.Bypass), "AutoConfigURL": str(old.PACURL)},
		Desired:  Snapshot{"ProxyEnable": DWORD(1), "ProxyServer": server, "ProxyOverride": SZ(DefaultBypass), "AutoConfigURL": {}},
	}, nil
}

func saveReceipt(path string, r *Receipt) error {
	r.V = receiptVersion
	buf, err := json.Marshal(r)
	if err != nil {
		return err
	}
	return writeAtomic(path, buf)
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
}

// Classify compares cur with the receipt. A field equal to both the
// original and MimoX's value counts as neither.
func Classify(cur Snapshot, r *Receipt) Ownership {
	o := Ownership{Ours: []string{}, External: []string{}}
	for _, f := range Fields {
		c, orig, want := cur[f], r.Original[f], r.Desired[f]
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
// in between becomes the original to come back to.
func Set(st Store, server, bypass, receiptPath string) error {
	cur, err := st.Read()
	if err != nil {
		return err
	}
	desired := Desired(server, bypass)
	orig := Snapshot{}
	prev, err := LoadReceipt(receiptPath, cur)
	if err != nil {
		return err
	}
	for _, f := range Fields {
		orig[f] = cur[f]
		if prev != nil && (cur[f].Equal(prev.Original[f]) || cur[f].Equal(prev.Desired[f])) {
			orig[f] = prev.Original[f]
		}
	}
	r := &Receipt{Stage: StagePending, Original: orig, Desired: desired}
	if err := saveReceipt(receiptPath, r); err != nil {
		return err
	}
	for _, f := range Fields {
		if cur[f].Equal(desired[f]) {
			continue
		}
		if err := st.Write(f, desired[f]); err != nil {
			st.Notify()
			return fmt.Errorf("system proxy: write %s: %w", f, err)
		}
	}
	st.Notify()
	back, err := st.Read()
	if err != nil {
		return fmt.Errorf("system proxy: read back: %w", err)
	}
	if diff := differing(back, desired); len(diff) > 0 {
		return fmt.Errorf("system proxy: %s changed while being set", strings.Join(diff, ", "))
	}
	r.Stage = StageApplied
	return saveReceipt(receiptPath, r)
}

// Restore outcomes.
const (
	OutcomeNothing      = "nothing"       // no receipt: MimoX holds nothing
	OutcomeRestored     = "restored"      // MimoX's values were put back to the original
	OutcomeOriginal     = "original"      // already the original; receipt dropped
	OutcomeKeptExternal = "kept_external" // another program took over; its settings were kept
	OutcomeConflict     = "conflict"      // mixed MimoX and foreign values; nothing written
)

// Result of [Restore] and [Repair].
type Result struct {
	Outcome string `json:"outcome"`
	Ownership
}

// Restore gives the system proxy back. It writes only fields that still
// hold MimoX's value; with foreign values present it writes nothing.
// The receipt is removed once the original is read back (or nothing of
// MimoX's is left), and kept on a conflict or an error.
func Restore(st Store, receiptPath string) (Result, error) {
	if !hasReceipt(receiptPath) {
		return Result{Outcome: OutcomeNothing}, nil
	}
	cur, err := st.Read()
	if err != nil {
		return Result{}, err
	}
	r, err := LoadReceipt(receiptPath, cur)
	if err != nil || r == nil {
		return Result{Outcome: OutcomeNothing}, err
	}
	own := Classify(cur, r)
	switch {
	case contains(own.External, "ProxyServer"):
		// The proxy now points somewhere else: whatever other values still
		// equal MimoX's (ProxyEnable=1 is common to every proxy client)
		// belong to that takeover now.
		return Result{OutcomeKeptExternal, own}, os.Remove(receiptPath)
	case len(own.External) > 0 && len(own.Ours) > 0:
		return Result{OutcomeConflict, own}, nil
	case len(own.External) > 0:
		return Result{OutcomeKeptExternal, own}, os.Remove(receiptPath)
	case len(own.Ours) == 0:
		return Result{OutcomeOriginal, own}, os.Remove(receiptPath)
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

// Repair settles a conflict at the user's explicit request: original puts
// every field back to the original; otherwise the current settings are
// kept and MimoX forgets its takeover.
func Repair(st Store, receiptPath string, original bool) (Result, error) {
	if !hasReceipt(receiptPath) {
		return Result{Outcome: OutcomeNothing}, nil
	}
	cur, err := st.Read()
	if err != nil {
		return Result{}, err
	}
	r, err := LoadReceipt(receiptPath, cur)
	if err != nil || r == nil {
		return Result{Outcome: OutcomeNothing}, err
	}
	own := Classify(cur, r)
	if !original {
		return Result{OutcomeKeptExternal, own}, os.Remove(receiptPath)
	}
	if err := writeBack(st, r.Original, nil, differing(cur, r.Original)); err != nil {
		return Result{}, err
	}
	return confirm(st, r, receiptPath, OutcomeRestored)
}

// Status reports ownership without writing anything; nil without a receipt.
func Status(st Store, receiptPath string) (*Ownership, error) {
	if !hasReceipt(receiptPath) {
		return nil, nil
	}
	cur, err := st.Read()
	if err != nil {
		return nil, err
	}
	r, err := LoadReceipt(receiptPath, cur)
	if err != nil || r == nil {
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
			return Result{OutcomeConflict, own}, nil
		}
		return Result{}, fmt.Errorf("system proxy: %s did not come back", strings.Join(diff, ", "))
	}
	return Result{outcome, Classify(back, r)}, os.Remove(receiptPath)
}

// hasReceipt is false only when the file certainly does not exist: any
// other stat error is left to the read that follows.
func hasReceipt(path string) bool {
	_, err := os.Stat(path)
	return !errors.Is(err, os.ErrNotExist)
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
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

// Get reads the current OS settings.
func Get() (Settings, error) {
	if OS == nil {
		return Settings{}, ErrUnsupported
	}
	s, err := OS.Read()
	return Decode(s), err
}
