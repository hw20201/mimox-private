// Package sysproxy sets, inspects, and reconciles the desktop system proxy
// (SPEC §6.2, docs/architecture/runtime-contract.md §4).
//
// Before mutating OS settings, Set writes a durable ownership receipt recording
// the earliest external 4-field snapshot (existence, registry value type, and
// values), the desired target snapshot, and the operation phase. Across port
// reloads the earliest external snapshot is preserved. Restore / Reconcile
// reads back all four fields and only restores when ownership is provable
// (matches applied state or a provable intermediate prefix of the 4-field write
// sequence). External modifications are preserved with conflict details until
// the user explicitly invokes ForceRestore.
package sysproxy

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// Settings is the legacy summary snapshot of the OS proxy configuration.
type Settings struct {
	Enabled bool   `json:"enabled"`
	Server  string `json:"server"`
	Bypass  string `json:"bypass"`
	PACURL  string `json:"pac_url"`
}

// FieldState captures existence, OS value type, and value for one proxy field.
type FieldState struct {
	Exists    bool   `json:"exists"`
	ValueType string `json:"value_type,omitempty"` // "dword" | "sz" | "expand_sz" | "unknown" | ""
	DwordVal  uint32 `json:"dword_val,omitempty"`
	StringVal string `json:"string_val,omitempty"`
}

// Equal reports whether two FieldState snapshots are semantically identical,
// including existence and type.
func (f FieldState) Equal(other FieldState) bool {
	if f.Exists != other.Exists {
		return false
	}
	if !f.Exists {
		return true
	}
	if f.ValueType != other.ValueType {
		return false
	}
	if f.ValueType == "dword" {
		return f.DwordVal == other.DwordVal
	}
	return f.StringVal == other.StringVal
}

// Snapshot is the complete 4-field OS proxy state read atomically as a group.
type Snapshot struct {
	Enable     FieldState `json:"enable"`
	Server     FieldState `json:"server"`
	Override   FieldState `json:"override"`
	AutoConfig FieldState `json:"auto_config"`
}

// Equal reports whether all 4 fields match.
func (s Snapshot) Equal(other Snapshot) bool {
	return s.Enable.Equal(other.Enable) &&
		s.Server.Equal(other.Server) &&
		s.Override.Equal(other.Override) &&
		s.AutoConfig.Equal(other.AutoConfig)
}

// HasTypeAnomaly reports whether any existing field has an unexpected OS type.
func (s Snapshot) HasTypeAnomaly() bool {
	for _, f := range []FieldState{s.Enable, s.Server, s.Override, s.AutoConfig} {
		if f.Exists && f.ValueType == "unknown" {
			return true
		}
	}
	return false
}

// ToSettings projects the 4-field snapshot to the legacy Settings view.
func (s Snapshot) ToSettings() Settings {
	return Settings{
		Enabled: s.Enable.Exists && s.Enable.ValueType == "dword" && s.Enable.DwordVal == 1,
		Server:  s.Server.StringVal,
		Bypass:  s.Override.StringVal,
		PACURL:  s.AutoConfig.StringVal,
	}
}

// SnapshotFromSettings builds a normalized Snapshot representing Settings.
func SnapshotFromSettings(st Settings) Snapshot {
	enableVal := uint32(0)
	if st.Enabled {
		enableVal = 1
	}
	strField := func(v string) FieldState {
		if v == "" {
			return FieldState{Exists: false}
		}
		return FieldState{Exists: true, ValueType: "sz", StringVal: v}
	}
	return Snapshot{
		Enable:     FieldState{Exists: true, ValueType: "dword", DwordVal: enableVal},
		Server:     strField(st.Server),
		Override:   strField(st.Bypass),
		AutoConfig: strField(st.PACURL),
	}
}

// ReceiptFormatVersion is the current durable receipt format.
const ReceiptFormatVersion = 2

// Receipt is persisted at backupPath before modifying OS proxy settings.
// Records the pre-takeover Original snapshot, the target Desired snapshot,
// and the most recently confirmed readback snapshot (LastConfirmed) (P1-02).
type Receipt struct {
	FormatVersion   int       `json:"format_version"`
	Owner           string    `json:"owner,omitempty"`
	Phase           string    `json:"phase"` // "applying" | "applied" | "restoring"
	Original        Snapshot  `json:"original"`
	Desired         Snapshot  `json:"desired"`
	LastConfirmed   *Snapshot `json:"last_confirmed,omitempty"`
	PreviousApplied *Snapshot `json:"previous_applied,omitempty"`
	UpdatedAt       string    `json:"updated_at"`
}

// ReconcileClass categorizes observed OS state relative to the receipt (R3).
type ReconcileClass string

const (
	ClassNone                 ReconcileClass = "none"
	ClassMatchesOriginal      ReconcileClass = "matches_original"
	ClassMatchesApplied       ReconcileClass = "matches_applied"
	ClassProvableIntermediate ReconcileClass = "provable_intermediate"
	ClassExternallyModified   ReconcileClass = "externally_modified"
	ClassUnknown              ReconcileClass = "unknown"
)

// FieldConflict explains a field mismatch when external modification is detected.
type FieldConflict struct {
	Field    string     `json:"field"`
	Original FieldState `json:"original"`
	Expected FieldState `json:"expected"`
	Observed FieldState `json:"observed"`
	Reason   string     `json:"reason"`
}

// RestoreReport describes the outcome of Inspect, RestoreWithReport, or ForceRestore.
type RestoreReport struct {
	Status            string          `json:"status"` // "noop" | "restored" | "already_original" | "preserved_external" | "unknown"
	Classification    ReconcileClass  `json:"classification"`
	Restored          bool            `json:"restored"`
	PreservedExternal bool            `json:"preserved_external"`
	Conflicts         []FieldConflict `json:"conflicts,omitempty"`
	Current           *Snapshot       `json:"current,omitempty"`
	Original          *Snapshot       `json:"original,omitempty"`
	Error             string          `json:"error,omitempty"`
}

// DefaultBypass keeps local and LAN traffic off the proxy.
const DefaultBypass = "localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>"

// ErrUnsupported is returned on platforms without an implementation yet.
var ErrUnsupported = errors.New("system proxy is not supported on this platform yet")

// ErrExternalModified indicates OS proxy settings were changed by another program.
var ErrExternalModified = errors.New("system proxy was modified externally; current settings preserved")

// ErrOwnershipUnknown indicates ownership could not be verified safely.
var ErrOwnershipUnknown = errors.New("system proxy ownership could not be verified")

// Store abstracts OS proxy storage so tests can inject partial-write faults,
// external modifications, missing keys, type anomalies, and permission errors.
type Store interface {
	ReadSnapshot() (Snapshot, error)
	WriteField(field string, state FieldState) error
	NotifyChanged()
}

// Ordered 4-field write sequence matching Windows Internet Settings.
var fieldOrder = []string{"ProxyEnable", "ProxyServer", "ProxyOverride", "AutoConfigURL"}

func snapshotField(s Snapshot, name string) FieldState {
	switch name {
	case "ProxyEnable":
		return s.Enable
	case "ProxyServer":
		return s.Server
	case "ProxyOverride":
		return s.Override
	case "AutoConfigURL":
		return s.AutoConfig
	default:
		return FieldState{}
	}
}

// Set backs up the current settings to backupPath (preserving the earliest
// external snapshot across port reloads) and applies server without
// overwriting third-party proxy modifications (P1-02).
func Set(server, bypass, backupPath string) error {
	return SetWithStore(defaultStore(), server, bypass, backupPath, "")
}

// SetWithReport applies system proxy settings and returns a structured report
// detailing any external modification conflicts (P1-02).
func SetWithReport(server, bypass, backupPath, owner string, force bool) (RestoreReport, error) {
	return SetWithStoreReport(defaultStore(), server, bypass, backupPath, owner, force)
}

// SetWithStore applies system proxy settings using store and records a durable
// v2 ownership receipt before mutating any OS field. Refuses to overwrite
// third-party modifications made while MimoX was managing the proxy (P1-02).
func SetWithStore(store Store, server, bypass, backupPath, owner string) error {
	rep, err := SetWithStoreReport(store, server, bypass, backupPath, owner, false)
	if err != nil {
		return err
	}
	if rep.Classification == ClassExternallyModified {
		return ErrExternalModified
	}
	if rep.Classification == ClassUnknown {
		return ErrOwnershipUnknown
	}
	return nil
}

// SetWithStoreReport compares the live OS snapshot against the existing receipt
// before updating, preserving third-party edits and returning conflict details
// unless force is explicitly set (P1-02).
func SetWithStoreReport(store Store, server, bypass, backupPath, owner string, force bool) (RestoreReport, error) {
	if bypass == "" {
		bypass = DefaultBypass
	}
	desired := SnapshotFromSettings(Settings{
		Enabled: true,
		Server:  server,
		Bypass:  bypass,
		PACURL:  "",
	})

	cur, err := store.ReadSnapshot()
	if err != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Error:          fmt.Errorf("read current system proxy: %w", err).Error(),
		}, fmt.Errorf("read current system proxy: %w", err)
	}

	var original Snapshot
	var prevApplied *Snapshot

	existingReceipt, hasReceipt, isLegacy, err := loadReceipt(backupPath)
	if err != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Current:        &cur,
			Error:          err.Error(),
		}, err
	}
	if hasReceipt {
		orig := existingReceipt.Original
		// P1-02: Before updating an active MimoX proxy receipt, verify the live
		// OS snapshot is still within MimoX's managed ownership! Never silently
		// clobber third-party proxy changes!
		class, conflicts := classifyState(cur, existingReceipt, isLegacy)
		if !force &&
			class != ClassMatchesApplied &&
			class != ClassProvableIntermediate &&
			class != ClassMatchesOriginal {
			status := "unknown"
			if class == ClassExternallyModified {
				status = "preserved_external"
			}
			errText := ErrOwnershipUnknown.Error()
			if class == ClassExternallyModified {
				errText = ErrExternalModified.Error()
			}
			return RestoreReport{
				Status:            status,
				Classification:    class,
				Restored:          false,
				PreservedExternal: class == ClassExternallyModified,
				Conflicts:         conflicts,
				Current:           &cur,
				Original:          &orig,
				Error:             errText,
			}, nil
		}
		// Preserve the earliest external original snapshot across port reloads.
		original = existingReceipt.Original
		if !isLegacy {
			p := existingReceipt.Desired
			if existingReceipt.LastConfirmed != nil {
				p = *existingReceipt.LastConfirmed
			}
			prevApplied = &p
		}
	} else {
		original = cur
	}

	origCopy := original
	rec := Receipt{
		FormatVersion:   ReceiptFormatVersion,
		Owner:           owner,
		Phase:           "applying",
		Original:        original,
		Desired:         desired,
		LastConfirmed:   prevApplied,
		PreviousApplied: prevApplied,
		UpdatedAt:       time.Now().UTC().Format(time.RFC3339Nano),
	}
	if err := saveReceipt(backupPath, rec); err != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Current:        &cur,
			Original:       &origCopy,
			Error:          err.Error(),
		}, fmt.Errorf("write sysproxy receipt: %w", err)
	}

	if err := applySnapshot(store, desired); err != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Current:        &cur,
			Original:       &origCopy,
			Error:          err.Error(),
		}, err
	}

	// Readback verification immediately after writing to record LastConfirmed.
	observed, readErr := store.ReadSnapshot()
	if readErr != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Original:       &origCopy,
			Error:          readErr.Error(),
		}, readErr
	}
	if !observed.Equal(desired) {
		conflicts := collectConflicts(observed, rec)
		return RestoreReport{
			Status:            "preserved_external",
			Classification:    ClassExternallyModified,
			PreservedExternal: true,
			Conflicts:         conflicts,
			Current:           &observed,
			Original:          &origCopy,
			Error:             "observed state diverged immediately after apply",
		}, nil
	}

	confirmed := observed
	rec.Phase = "applied"
	rec.LastConfirmed = &confirmed
	rec.UpdatedAt = time.Now().UTC().Format(time.RFC3339Nano)
	if err := saveReceipt(backupPath, rec); err != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Current:        &observed,
			Original:       &origCopy,
			Error:          err.Error(),
		}, fmt.Errorf("commit sysproxy receipt: %w", err)
	}
	return RestoreReport{
		Status:         "ok",
		Classification: ClassMatchesApplied,
		Current:        &observed,
		Original:       &origCopy,
	}, nil
}

// Inspect classifies the current OS proxy state against backupPath without
// mutating OS settings or removing the receipt.
func Inspect(backupPath string) (RestoreReport, error) {
	return InspectWithStore(defaultStore(), backupPath)
}

// InspectWithStore performs read-only ownership classification using store.
func InspectWithStore(store Store, backupPath string) (RestoreReport, error) {
	rec, ok, isLegacy, err := loadReceipt(backupPath)
	if err != nil {
		return RestoreReport{Status: "unknown", Classification: ClassUnknown, Error: err.Error()}, err
	}
	if !ok {
		return RestoreReport{Status: "noop", Classification: ClassNone}, nil
	}
	cur, err := store.ReadSnapshot()
	if err != nil {
		orig := rec.Original
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Original:       &orig,
			Error:          err.Error(),
		}, err
	}
	orig := rec.Original
	class, conflicts := classifyState(cur, rec, isLegacy)
	status := "unknown"
	switch class {
	case ClassMatchesOriginal:
		status = "already_original"
	case ClassMatchesApplied, ClassProvableIntermediate:
		status = "provable_owned"
	case ClassExternallyModified:
		status = "preserved_external"
	}
	return RestoreReport{
		Status:            status,
		Classification:    class,
		PreservedExternal: class == ClassExternallyModified,
		Conflicts:         conflicts,
		Current:           &cur,
		Original:          &orig,
	}, nil
}

// Restore reconciles and restores the backed-up settings when ownership is
// provable. External modifications are preserved rather than overwritten.
func Restore(backupPath string) error {
	rep, err := RestoreWithStore(defaultStore(), backupPath, false)
	if err != nil {
		return err
	}
	if rep.Classification == ClassExternallyModified {
		return ErrExternalModified
	}
	if rep.Classification == ClassUnknown {
		return ErrOwnershipUnknown
	}
	return nil
}

// RestoreWithReport reconciles and restores OS proxy settings, returning a
// structured report describing classification and any external conflicts.
func RestoreWithReport(backupPath string, force bool) (RestoreReport, error) {
	return RestoreWithStore(defaultStore(), backupPath, force)
}

// RestoreWithStore runs ownership-checked restore (or explicit force repair)
// against store.
func RestoreWithStore(store Store, backupPath string, force bool) (RestoreReport, error) {
	rec, ok, isLegacy, err := loadReceipt(backupPath)
	if err != nil {
		return RestoreReport{Status: "unknown", Classification: ClassUnknown, Error: err.Error()}, err
	}
	if !ok {
		return RestoreReport{Status: "noop", Classification: ClassNone}, nil
	}
	orig := rec.Original
	cur, err := store.ReadSnapshot()
	if err != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Original:       &orig,
			Error:          err.Error(),
		}, err
	}

	class, conflicts := classifyState(cur, rec, isLegacy)
	if class == ClassMatchesOriginal {
		_ = os.Remove(backupPath)
		return RestoreReport{
			Status:         "already_original",
			Classification: class,
			Restored:       true,
			Current:        &cur,
			Original:       &orig,
		}, nil
	}

	if !force && class != ClassMatchesApplied && class != ClassProvableIntermediate {
		status := "unknown"
		if class == ClassExternallyModified {
			status = "preserved_external"
		}
		return RestoreReport{
			Status:            status,
			Classification:    class,
			Restored:          false,
			PreservedExternal: class == ClassExternallyModified,
			Conflicts:         conflicts,
			Current:           &cur,
			Original:          &orig,
		}, nil
	}

	// Mark restoring phase before mutating OS fields so a crash mid-restore
	// remains provably intermediate on next startup.
	if !isLegacy {
		rec.Phase = "restoring"
		rec.UpdatedAt = time.Now().UTC().Format(time.RFC3339Nano)
		_ = saveReceipt(backupPath, rec)
	}

	if err := applySnapshot(store, rec.Original); err != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Current:        &cur,
			Original:       &orig,
			Error:          err.Error(),
		}, err
	}

	after, readErr := store.ReadSnapshot()
	if readErr != nil {
		return RestoreReport{
			Status:         "unknown",
			Classification: ClassUnknown,
			Original:       &orig,
			Error:          readErr.Error(),
		}, readErr
	}
	if !after.Equal(rec.Original) {
		return RestoreReport{
			Status:            "preserved_external",
			Classification:    ClassExternallyModified,
			Restored:          false,
			PreservedExternal: true,
			Current:           &after,
			Original:          &orig,
			Error:             "post-restore readback diverged from original snapshot",
		}, nil
	}

	if err := os.Remove(backupPath); err != nil && !errors.Is(err, os.ErrNotExist) {
		return RestoreReport{
			Status:         "restored",
			Classification: class,
			Restored:       true,
			Current:        &after,
			Original:       &orig,
			Error:          err.Error(),
		}, err
	}
	return RestoreReport{
		Status:         "restored",
		Classification: class,
		Restored:       true,
		Current:        &after,
		Original:       &orig,
	}, nil
}

// Get reads the current OS settings (legacy projection).
func Get() (Settings, error) {
	snap, err := defaultStore().ReadSnapshot()
	if err != nil {
		return Settings{}, err
	}
	return snap.ToSettings(), nil
}

// GetSnapshot reads the full 4-field OS snapshot.
func GetSnapshot() (Snapshot, error) {
	return defaultStore().ReadSnapshot()
}

func applySnapshot(store Store, s Snapshot) error {
	for _, field := range fieldOrder {
		if err := store.WriteField(field, snapshotField(s, field)); err != nil {
			return fmt.Errorf("write %s: %w", field, err)
		}
	}
	store.NotifyChanged()
	return nil
}

func isPrefixTransition(cur, from, to Snapshot) bool {
	// A crash during ordered 4-field writes [0..3] produces a state where
	// fields [0..k-1] match `to` and fields [k..3] match `from` for some 0 < k < 4.
	for k := 1; k < len(fieldOrder); k++ {
		ok := true
		for i, field := range fieldOrder {
			obs := snapshotField(cur, field)
			want := snapshotField(from, field)
			if i < k {
				want = snapshotField(to, field)
			}
			if !obs.Equal(want) {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

func classifyState(cur Snapshot, rec Receipt, isLegacy bool) (ReconcileClass, []FieldConflict) {
	if cur.HasTypeAnomaly() {
		return ClassUnknown, collectConflicts(cur, rec)
	}
	if cur.Equal(rec.Original) {
		return ClassMatchesOriginal, nil
	}
	if isLegacy {
		// Legacy v1 backups only stored Original, not Desired, so we cannot
		// distinguish our own applied values from an external tool's edits.
		return ClassUnknown, collectConflicts(cur, rec)
	}
	if cur.Equal(rec.Desired) {
		return ClassMatchesApplied, nil
	}
	if rec.LastConfirmed != nil && cur.Equal(*rec.LastConfirmed) {
		return ClassMatchesApplied, nil
	}
	// Interrupted during initial apply (Original -> Desired), reload
	// (PreviousApplied -> Desired), or restore (Desired -> Original).
	if isPrefixTransition(cur, rec.Original, rec.Desired) {
		return ClassProvableIntermediate, nil
	}
	if rec.LastConfirmed != nil {
		if isPrefixTransition(cur, *rec.LastConfirmed, rec.Desired) ||
			isPrefixTransition(cur, *rec.LastConfirmed, rec.Original) {
			return ClassProvableIntermediate, nil
		}
	}
	if rec.PreviousApplied != nil {
		if cur.Equal(*rec.PreviousApplied) ||
			isPrefixTransition(cur, *rec.PreviousApplied, rec.Desired) ||
			isPrefixTransition(cur, *rec.PreviousApplied, rec.Original) {
			return ClassProvableIntermediate, nil
		}
	}
	if rec.Phase == "restoring" && isPrefixTransition(cur, rec.Desired, rec.Original) {
		return ClassProvableIntermediate, nil
	}
	return ClassExternallyModified, collectConflicts(cur, rec)
}

func collectConflicts(cur Snapshot, rec Receipt) []FieldConflict {
	var out []FieldConflict
	for _, field := range fieldOrder {
		obs := snapshotField(cur, field)
		orig := snapshotField(rec.Original, field)
		exp := snapshotField(rec.Desired, field)
		if obs.Exists && obs.ValueType == "unknown" {
			out = append(out, FieldConflict{
				Field:    field,
				Original: orig,
				Expected: exp,
				Observed: obs,
				Reason:   "unexpected_value_type",
			})
			continue
		}
		if !obs.Equal(exp) && !obs.Equal(orig) {
			if rec.PreviousApplied != nil && obs.Equal(snapshotField(*rec.PreviousApplied, field)) {
				continue
			}
			out = append(out, FieldConflict{
				Field:    field,
				Original: orig,
				Expected: exp,
				Observed: obs,
				Reason:   "externally_modified",
			})
		}
	}
	if len(out) == 0 && !cur.Equal(rec.Desired) && !cur.Equal(rec.Original) {
		// Mixed fields from original and desired in an order our sequential
		// writer could never produce.
		for _, field := range fieldOrder {
			obs := snapshotField(cur, field)
			orig := snapshotField(rec.Original, field)
			exp := snapshotField(rec.Desired, field)
			if !obs.Equal(exp) {
				out = append(out, FieldConflict{
					Field:    field,
					Original: orig,
					Expected: exp,
					Observed: obs,
					Reason:   "unprovable_mixed_state",
				})
			}
		}
	}
	return out
}

func loadReceipt(path string) (Receipt, bool, bool, error) {
	buf, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return Receipt{}, false, false, nil
	}
	if err != nil {
		return Receipt{}, false, false, err
	}
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(buf, &raw); err != nil {
		return Receipt{}, false, false, fmt.Errorf("parse sysproxy receipt: %w", err)
	}
	if _, hasVer := raw["format_version"]; hasVer {
		var rec Receipt
		if err := json.Unmarshal(buf, &rec); err != nil {
			return Receipt{}, false, false, fmt.Errorf("parse v2 sysproxy receipt: %w", err)
		}
		if rec.FormatVersion != ReceiptFormatVersion {
			return Receipt{}, false, false, fmt.Errorf("unsupported sysproxy receipt version %d", rec.FormatVersion)
		}
		return rec, true, false, nil
	}
	// Legacy v1 backup: bare Settings JSON.
	var prev Settings
	if err := json.Unmarshal(buf, &prev); err != nil {
		return Receipt{}, false, false, fmt.Errorf("parse legacy sysproxy backup: %w", err)
	}
	return Receipt{
		FormatVersion: 1,
		Phase:         "legacy",
		Original:      SnapshotFromSettings(prev),
	}, true, true, nil
}

func saveReceipt(path string, rec Receipt) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	buf, err := json.Marshal(rec)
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
