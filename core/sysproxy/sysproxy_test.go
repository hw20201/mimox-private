package sysproxy

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"
)

type fakeStore struct {
	snap       Snapshot
	readErr    error
	failOn     string // fail WriteField when writing this field
	failErr    error
	writeCount int
	notified   int
}

func (f *fakeStore) ReadSnapshot() (Snapshot, error) {
	if f.readErr != nil {
		return Snapshot{}, f.readErr
	}
	return f.snap, nil
}

func (f *fakeStore) WriteField(field string, state FieldState) error {
	if f.failOn == field {
		return f.failErr
	}
	f.writeCount++
	switch field {
	case "ProxyEnable":
		f.snap.Enable = state
	case "ProxyServer":
		f.snap.Server = state
	case "ProxyOverride":
		f.snap.Override = state
	case "AutoConfigURL":
		f.snap.AutoConfig = state
	}
	return nil
}

func (f *fakeStore) NotifyChanged() { f.notified++ }

func TestR3_PreservesPACOriginalAcrossPortReloadAndRestores(t *testing.T) {
	dir := t.TempDir()
	backup := filepath.Join(dir, "sysproxy.backup.json")

	orig := Snapshot{
		Enable:     FieldState{Exists: true, ValueType: "dword", DwordVal: 0},
		Server:     FieldState{Exists: false},
		Override:   FieldState{Exists: true, ValueType: "sz", StringVal: "*.corp.local"},
		AutoConfig: FieldState{Exists: true, ValueType: "sz", StringVal: "http://pac.corp.local/proxy.pac"},
	}
	st := &fakeStore{snap: orig}

	// First apply on port 7890
	if err := SetWithStore(st, "127.0.0.1:7890", "", backup, "user-A"); err != nil {
		t.Fatalf("first SetWithStore failed: %v", err)
	}
	if st.snap.AutoConfig.Exists {
		t.Fatalf("expected AutoConfigURL cleared while MimoX active")
	}
	if st.snap.Server.StringVal != "127.0.0.1:7890" {
		t.Fatalf("unexpected server: %+v", st.snap.Server)
	}

	// Port reload to 7891 MUST preserve the earliest external original PAC snapshot
	if err := SetWithStore(st, "127.0.0.1:7891", "", backup, "user-A"); err != nil {
		t.Fatalf("reload SetWithStore failed: %v", err)
	}
	if st.snap.Server.StringVal != "127.0.0.1:7891" {
		t.Fatalf("expected reloaded server 7891, got %+v", st.snap.Server)
	}

	// Restore brings back original PAC and deletes receipt
	rep, err := RestoreWithStore(st, backup, false)
	if err != nil {
		t.Fatalf("RestoreWithStore failed: %v", err)
	}
	if !rep.Restored || rep.Classification != ClassMatchesApplied || rep.Status != "restored" {
		t.Fatalf("unexpected restore report: %+v", rep)
	}
	if !st.snap.Equal(orig) {
		t.Fatalf("expected original PAC snapshot restored, got %+v", st.snap)
	}
	if _, err := os.Stat(backup); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("expected receipt removed after restore")
	}
}

func TestR3_PartialWriteCrashProvableIntermediateRecoversOriginal(t *testing.T) {
	dir := t.TempDir()
	backup := filepath.Join(dir, "sysproxy.backup.json")

	orig := Snapshot{
		Enable:     FieldState{Exists: true, ValueType: "dword", DwordVal: 0},
		AutoConfig: FieldState{Exists: true, ValueType: "sz", StringVal: "https://corp.example/pac.js"},
	}
	// Simulate crash after writing ProxyEnable and ProxyServer, before ProxyOverride & AutoConfigURL
	st := &fakeStore{
		snap:    orig,
		failOn:  "ProxyOverride",
		failErr: errors.New("simulated crash mid-write"),
	}
	if err := SetWithStore(st, "127.0.0.1:7890", "", backup, "user-A"); err == nil {
		t.Fatalf("expected simulated mid-write failure")
	}

	// Process restarts: clear fault and inspect/reconcile
	st.failOn = ""
	inspect, err := InspectWithStore(st, backup)
	if err != nil {
		t.Fatalf("InspectWithStore failed: %v", err)
	}
	if inspect.Classification != ClassProvableIntermediate {
		t.Fatalf("expected provable_intermediate, got %s", inspect.Classification)
	}

	rep, err := RestoreWithStore(st, backup, false)
	if err != nil {
		t.Fatalf("RestoreWithStore failed: %v", err)
	}
	if !rep.Restored || rep.Classification != ClassProvableIntermediate {
		t.Fatalf("unexpected restore report: %+v", rep)
	}
	if !st.snap.Equal(orig) {
		t.Fatalf("expected original PAC restored after partial write crash, got %+v", st.snap)
	}
}

func TestR3_ExternalModificationIsPreservedAndReportedWithExplicitRepair(t *testing.T) {
	dir := t.TempDir()
	backup := filepath.Join(dir, "sysproxy.backup.json")

	orig := Snapshot{
		Enable:     FieldState{Exists: true, ValueType: "dword", DwordVal: 0},
		AutoConfig: FieldState{Exists: true, ValueType: "sz", StringVal: "http://orig.pac"},
	}
	st := &fakeStore{snap: orig}
	if err := SetWithStore(st, "127.0.0.1:7890", "", backup, "user-A"); err != nil {
		t.Fatalf("SetWithStore failed: %v", err)
	}

	// Another program modifies ProxyServer & AutoConfigURL while MimoX is running
	external := Snapshot{
		Enable:     FieldState{Exists: true, ValueType: "dword", DwordVal: 1},
		Server:     FieldState{Exists: true, ValueType: "sz", StringVal: "10.99.0.1:8888"},
		Override:   st.snap.Override,
		AutoConfig: FieldState{Exists: true, ValueType: "sz", StringVal: "http://other-vpn.local/pac"},
	}
	st.snap = external

	writesBefore := st.writeCount
	rep, err := RestoreWithStore(st, backup, false)
	if err != nil {
		t.Fatalf("RestoreWithStore should return structured report without hard error, got: %v", err)
	}
	if rep.Restored || !rep.PreservedExternal || rep.Classification != ClassExternallyModified || rep.Status != "preserved_external" {
		t.Fatalf("expected preserved_external report, got: %+v", rep)
	}
	if len(rep.Conflicts) < 2 {
		t.Fatalf("expected field conflicts for ProxyServer & AutoConfigURL, got: %+v", rep.Conflicts)
	}
	if st.writeCount != writesBefore {
		t.Fatalf("external modification must not be overwritten during automatic restore")
	}
	if !st.snap.Equal(external) {
		t.Fatalf("OS state should remain external values")
	}
	// Receipt stays so user can explicitly choose repair
	if _, err := os.Stat(backup); err != nil {
		t.Fatalf("expected receipt retained for explicit repair: %v", err)
	}

	// Explicit user repair forces restore of original
	repaired, err := RestoreWithStore(st, backup, true)
	if err != nil {
		t.Fatalf("Force restore failed: %v", err)
	}
	if !repaired.Restored || !st.snap.Equal(orig) {
		t.Fatalf("expected original restored on explicit repair, got %+v / %+v", repaired, st.snap)
	}
}

func TestR3_LegacyBackupAndTypeAnomalyAndReadDeniedAreClassifiedUnknown(t *testing.T) {
	dir := t.TempDir()
	backup := filepath.Join(dir, "legacy.json")

	// Legacy v1 backup (Settings only, no desired state)
	buf, _ := json.Marshal(Settings{Enabled: false, PACURL: "http://old.pac"})
	if err := os.WriteFile(backup, buf, 0o600); err != nil {
		t.Fatal(err)
	}
	st := &fakeStore{snap: SnapshotFromSettings(Settings{Enabled: true, Server: "127.0.0.1:7890", Bypass: DefaultBypass})}
	rep, err := RestoreWithStore(st, backup, false)
	if err != nil {
		t.Fatalf("unexpected err: %v", err)
	}
	if rep.Restored || rep.Classification != ClassUnknown {
		t.Fatalf("legacy backup with different current state must be classified unknown, got %+v", rep)
	}

	// Type anomaly (e.g., REG_BINARY or REG_SZ under ProxyEnable)
	v2backup := filepath.Join(dir, "v2.json")
	st2 := &fakeStore{snap: SnapshotFromSettings(Settings{Enabled: false})}
	if err := SetWithStore(st2, "127.0.0.1:7890", "", v2backup, "u"); err != nil {
		t.Fatal(err)
	}
	st2.snap.Enable = FieldState{Exists: true, ValueType: "unknown"}
	rep2, err := RestoreWithStore(st2, v2backup, false)
	if err != nil {
		t.Fatalf("unexpected err: %v", err)
	}
	if rep2.Restored || rep2.Classification != ClassUnknown {
		t.Fatalf("type anomaly must be classified unknown, got %+v", rep2)
	}

	// Read permission denied
	st2.readErr = errors.New("access denied")
	rep3, err := RestoreWithStore(st2, v2backup, false)
	if err == nil || rep3.Classification != ClassUnknown || rep3.Restored {
		t.Fatalf("read denied must return error & unknown, got %+v / %v", rep3, err)
	}
}

func TestP1_02_UpdateDoesNotOverwriteThirdPartyModification(t *testing.T) {
	dir := t.TempDir()
	backup := filepath.Join(dir, "sysproxy.backup.json")

	orig := Snapshot{
		Enable:     FieldState{Exists: true, ValueType: "dword", DwordVal: 0},
		AutoConfig: FieldState{Exists: true, ValueType: "sz", StringVal: "http://corp.local/orig.pac"},
	}
	st := &fakeStore{snap: orig}

	// Step 1: MimoX takes over system proxy on port 7890
	rep1, err := SetWithStoreReport(st, "127.0.0.1:7890", "", backup, "session-1", false)
	if err != nil || rep1.Status != "ok" || rep1.Classification != ClassMatchesApplied {
		t.Fatalf("initial takeover failed: rep=%+v err=%v", rep1, err)
	}

	// Verify receipt recorded Original, Desired, and LastConfirmed
	rec, ok, isLegacy, err := loadReceipt(backup)
	if err != nil || !ok || isLegacy {
		t.Fatalf("loadReceipt failed: ok=%v legacy=%v err=%v", ok, isLegacy, err)
	}
	if !rec.Original.Equal(orig) || rec.LastConfirmed == nil || !rec.LastConfirmed.Equal(rec.Desired) {
		t.Fatalf("receipt missing original/last_confirmed snapshots: %+v", rec)
	}

	// Step 2: Third-party tool modifies system proxy while MimoX is active
	thirdParty := Snapshot{
		Enable:     FieldState{Exists: true, ValueType: "dword", DwordVal: 1},
		Server:     FieldState{Exists: true, ValueType: "sz", StringVal: "192.168.10.2:8080"},
		Override:   FieldState{Exists: true, ValueType: "sz", StringVal: "localhost"},
		AutoConfig: FieldState{Exists: true, ValueType: "sz", StringVal: "http://other.local/pac"},
	}
	st.snap = thirdParty
	writesBefore := st.writeCount

	// Step 3: MimoX attempts to update port to 7891 — MUST NOT overwrite third-party config!
	updateRep, err := SetWithStoreReport(st, "127.0.0.1:7891", "", backup, "session-1", false)
	if err != nil {
		t.Fatalf("SetWithStoreReport should return structured conflict report, got err=%v", err)
	}
	if !updateRep.PreservedExternal || updateRep.Classification != ClassExternallyModified || updateRep.Status != "preserved_external" {
		t.Fatalf("expected preserved_external conflict on update, got: %+v", updateRep)
	}
	if len(updateRep.Conflicts) == 0 {
		t.Fatalf("expected diagnostic field conflicts on update, got none")
	}
	if st.writeCount != writesBefore {
		t.Fatalf("MimoX wrote %d OS fields despite external modification", st.writeCount-writesBefore)
	}
	if !st.snap.Equal(thirdParty) {
		t.Fatalf("third-party proxy config was overwritten: %+v", st.snap)
	}

	// SetWithStore convenience wrapper must return ErrExternalModified
	if err := SetWithStore(st, "127.0.0.1:7891", "", backup, "session-1"); !errors.Is(err, ErrExternalModified) {
		t.Fatalf("expected ErrExternalModified from SetWithStore, got: %v", err)
	}

	// Step 4: MimoX exits and calls Restore — MUST STILL preserve third-party config!
	restoreRep, err := RestoreWithStore(st, backup, false)
	if err != nil {
		t.Fatalf("unexpected err on restore: %v", err)
	}
	if restoreRep.Restored || !restoreRep.PreservedExternal || restoreRep.Classification != ClassExternallyModified {
		t.Fatalf("expected preserved_external on exit restore, got: %+v", restoreRep)
	}
	if !st.snap.Equal(thirdParty) {
		t.Fatalf("third-party proxy config was overwritten on exit: %+v", st.snap)
	}

	// Step 5: Original pre-takeover snapshot is still preserved if user explicitly forces repair
	forced, err := RestoreWithStore(st, backup, true)
	if err != nil || !forced.Restored || !st.snap.Equal(orig) {
		t.Fatalf("forced repair failed to restore earliest original: rep=%+v err=%v snap=%+v", forced, err, st.snap)
	}
}
