package sysproxy

// R3 (docs/architecture/implementation.md): ownership of the user's system
// proxy from a persistent receipt. Every test runs on fakeStore; none
// touches the real registry.

import (
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

type fakeStore struct {
	vals    Snapshot
	writes  []string
	reads   int
	readErr error
	// failWrite fails the n-th write (1-based); 0 never.
	failWrite int
	// crashWrite panics at the n-th write: the process is killed there.
	crashWrite int
	// afterWrite runs after every successful write (another program racing).
	afterWrite func(f *fakeStore)
}

func newStore(s Snapshot) *fakeStore {
	vals := Snapshot{}
	for _, f := range Fields {
		vals[f] = s[f]
	}
	return &fakeStore{vals: vals}
}

func (f *fakeStore) readCalls() int { return f.reads }

func (f *fakeStore) Read() (Snapshot, error) {
	f.reads++
	if f.readErr != nil {
		return nil, f.readErr
	}
	out := Snapshot{}
	for k, v := range f.vals {
		out[k] = v
	}
	return out, nil
}

func (f *fakeStore) Write(name string, v Value) error {
	if f.crashWrite > 0 && len(f.writes)+1 == f.crashWrite {
		panic("process killed")
	}
	if f.failWrite > 0 && len(f.writes)+1 == f.failWrite {
		f.writes = append(f.writes, "FAIL "+name)
		return errors.New("injected write failure")
	}
	f.writes = append(f.writes, name)
	f.vals[name] = v
	if f.afterWrite != nil {
		f.afterWrite(f)
	}
	return nil
}

func (f *fakeStore) Notify() {}

func receiptPath(t *testing.T) string { return filepath.Join(t.TempDir(), "sysproxy.backup.json") }

func exists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}

func mustEqual(t *testing.T, got, want Snapshot) {
	t.Helper()
	for _, f := range Fields {
		if !got[f].Equal(want[f]) {
			t.Fatalf("%s = %+v, want %+v", f, got[f], want[f])
		}
	}
}

// A user with a PAC script, the proxy switch off, and no bypass value.
var pacUser = Snapshot{
	"ProxyEnable":   DWORD(0),
	"ProxyServer":   SZ("corp:8080"),
	"ProxyOverride": {},
	"AutoConfigURL": SZ("http://wpad.corp/proxy.pac"),
}

func TestSetRestoreKeepsPACAndAbsentValuesExactly(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	mustEqual(t, st.vals, Desired("127.0.0.1:7897", ""))
	r, _ := LoadReceipt(p)
	if r.Stage != StageApplied {
		t.Fatalf("stage %q", r.Stage)
	}
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeRestored {
		t.Fatalf("%+v %v", res, err)
	}
	mustEqual(t, st.vals, pacUser)
	if st.vals["ProxyOverride"].Present {
		t.Fatal("an absent value came back as present")
	}
	if exists(p) {
		t.Fatal("receipt kept after a confirmed restore")
	}
}

func TestOddTypesAndEmptyStringRoundTrip(t *testing.T) {
	odd := Snapshot{
		"ProxyEnable":   {Present: true, Type: TypeSZ, Data: SZ("1").Data}, // wrong type, kept as is
		"ProxyServer":   {Present: true, Type: TypeExpandSZ, Data: SZ("%HOST%:3128").Data},
		"ProxyOverride": SZ(""), // present, only a terminator: not the same as absent
		"AutoConfigURL": {},
	}
	st, p := newStore(odd), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	if _, err := Restore(st, p); err != nil {
		t.Fatal(err)
	}
	mustEqual(t, st.vals, odd)
}

func TestPortChangeKeepsEarliestOriginal(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	for _, port := range []string{"7897", "7898", "7899"} {
		if err := Set(st, "127.0.0.1:"+port, "", p); err != nil {
			t.Fatal(err)
		}
	}
	if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeRestored {
		t.Fatalf("%+v %v", res, err)
	}
	mustEqual(t, st.vals, pacUser)
}

// A user whose own proxy was already on: MimoX changes only the server
// and the bypass list.
var proxyUser = Snapshot{
	"ProxyEnable":   DWORD(1),
	"ProxyServer":   SZ("corp:8080"),
	"ProxyOverride": {},
	"AutoConfigURL": {},
}

func TestAnotherClientTookOverIsKept(t *testing.T) {
	// A complete takeover: every value MimoX changed now holds the other
	// client's value, so nothing of MimoX's (and nothing only the receipt
	// remembers) is left. With pacUser a server-only takeover is a
	// conflict instead (TestExternalProxyTakeoverPreservesOriginalPAC).
	st, p := newStore(proxyUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	// Another proxy client points the system at itself with its own list.
	st.vals["ProxyServer"] = SZ("127.0.0.1:7890")
	st.vals["ProxyOverride"] = SZ("localhost;127.*")
	other := st.Read
	want, _ := other()
	st.writes = nil

	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeKeptExternal {
		t.Fatalf("%+v %v", res, err)
	}
	if len(st.writes) != 0 {
		t.Fatalf("wrote %v over another program's settings", st.writes)
	}
	mustEqual(t, st.vals, want)
	if exists(p) {
		t.Fatal("receipt kept although MimoX no longer holds the proxy")
	}
}

func TestMixedValuesAreAConflictNothingWritten(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	// The user edited the bypass list while MimoX's server is still set.
	st.vals["ProxyOverride"] = SZ("*.corp;<local>")
	st.writes = nil

	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeConflict {
		t.Fatalf("%+v %v", res, err)
	}
	if len(st.writes) != 0 {
		t.Fatalf("wrote %v during a conflict", st.writes)
	}
	if !reflect.DeepEqual(res.External, []string{"ProxyOverride"}) || !reflect.DeepEqual(res.Ours, []string{"ProxyEnable", "ProxyServer", "AutoConfigURL"}) {
		t.Fatalf("ownership %+v", res.Ownership)
	}
	if !exists(p) {
		t.Fatal("receipt dropped on a conflict: the repair would have no evidence")
	}

	// Explicit repair, keep: nothing written, receipt gone.
	res, err = Repair(st, p, false)
	if err != nil || res.Outcome != OutcomeKeptExternal || len(st.writes) != 0 || exists(p) {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
}

func TestRepairToOriginal(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	st.vals["ProxyOverride"] = SZ("*.corp;<local>")
	res, err := Repair(st, p, true)
	if err != nil || res.Outcome != OutcomeRestored {
		t.Fatalf("%+v %v", res, err)
	}
	mustEqual(t, st.vals, pacUser)
	if exists(p) {
		t.Fatal("receipt kept")
	}
}

// setUntilKilled runs Set and kills it (no deferred cleanup of Set runs)
// on the n-th registry write: the process ends between two writes.
func setUntilKilled(st *fakeStore, p string, n int) {
	st.crashWrite = n
	func() {
		defer func() { _ = recover() }()
		_ = Set(st, "127.0.0.1:7897", "", p)
	}()
	st.crashWrite = 0
}

// Killed between two writes: the receipt stays pending, which proves
// nothing (another program may have written a value equal to MimoX's).
// Nothing is restored unasked; the user's repair restores in reverse order.
func TestCrashBetweenWritesIsUnresolvedUntilRepaired(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	setUntilKilled(st, p, 3) // ProxyEnable, ProxyServer written; killed at ProxyOverride
	r, _ := LoadReceipt(p)
	if r == nil || r.Stage != StagePending {
		t.Fatalf("receipt %+v", r)
	}
	st.writes = nil
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 || !exists(p) {
		t.Fatalf("%+v %v writes=%v kept=%v", res, err, st.writes, exists(p))
	}
	if !reflect.DeepEqual(res.Unknown, []string{"ProxyEnable", "ProxyServer"}) || len(res.Ours) != 0 {
		t.Fatalf("ownership %+v", res.Ownership)
	}
	res, err = Repair(st, p, true)
	if err != nil || res.Outcome != OutcomeRestored || exists(p) {
		t.Fatalf("%+v %v", res, err)
	}
	if !reflect.DeepEqual(st.writes, []string{"ProxyServer", "ProxyEnable"}) {
		t.Fatalf("writes %v: reverse order", st.writes)
	}
	mustEqual(t, st.vals, pacUser)
}

// A write that fails (instead of a kill) is taken back by Set itself.
func TestWriteFailureDuringSetIsTakenBack(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	st.failWrite = 3
	if err := Set(st, "127.0.0.1:7897", "", p); err == nil {
		t.Fatal("injected failure not reported")
	}
	mustEqual(t, st.vals, pacUser)
	if exists(p) {
		t.Fatal("receipt kept although everything was taken back")
	}
}

func TestCrashBeforeFirstWrite(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	setUntilKilled(st, p, 1)
	st.writes = nil
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeOriginal || len(st.writes) != 0 || exists(p) {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
}

func TestRaceDuringRestoreIsNotReportedAsRestored(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	// Another program writes its bypass list right after MimoX's first write.
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyOverride"] = SZ("other")
	}
	res, err := Restore(st, p)
	if err == nil && res.Outcome == OutcomeRestored {
		t.Fatal("claimed restored although a value changed underneath")
	}
	if !exists(p) {
		t.Fatal("receipt dropped without a confirmed restore")
	}
}

func TestReadDeniedWritesNothingAndKeepsReceipt(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	st.readErr, st.writes = errors.New("access denied"), nil
	if _, err := Restore(st, p); err == nil {
		t.Fatal("no error")
	}
	if len(st.writes) != 0 || !exists(p) {
		t.Fatalf("writes %v, receipt %v", st.writes, exists(p))
	}
}

func TestNoReceiptNeedsNoRegistry(t *testing.T) {
	st := newStore(pacUser)
	st.readErr = errors.New("access denied")
	res, err := Restore(st, receiptPath(t))
	if err != nil || res.Outcome != OutcomeNothing {
		t.Fatalf("%+v %v", res, err)
	}
}

func TestSetAfterExternalChangeAdoptsItAsOriginal(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	// The user removes the PAC script entry's replacement... and sets their own bypass.
	st.vals["ProxyOverride"] = SZ("*.corp;<local>")
	if err := Set(st, "127.0.0.1:7898", "", p); err != nil {
		t.Fatal(err)
	}
	if _, err := Restore(st, p); err != nil {
		t.Fatal(err)
	}
	want := Snapshot{}
	for k, v := range pacUser {
		want[k] = v
	}
	want["ProxyOverride"] = SZ("*.corp;<local>")
	mustEqual(t, st.vals, want)
}

// The audit case: the user had a PAC script; another client then moves
// only ProxyServer. ProxyEnable, ProxyOverride and the removed
// AutoConfigURL still hold MimoX's values, and the PAC URL exists only in
// the receipt: restoring nothing and keeping the receipt is the only safe
// automatic answer.
func TestExternalProxyTakeoverPreservesOriginalPAC(t *testing.T) {
	takeover := func(t *testing.T) (*fakeStore, string, Snapshot) {
		st, p := newStore(pacUser), receiptPath(t)
		if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
			t.Fatal(err)
		}
		st.vals["ProxyServer"] = SZ("127.0.0.1:7890")
		now, _ := st.Read()
		st.writes = nil
		return st, p, now
	}

	st, p, now := takeover(t)
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeConflict {
		t.Fatalf("%+v %v", res, err)
	}
	if !reflect.DeepEqual(res.External, []string{"ProxyServer"}) ||
		!reflect.DeepEqual(res.Ours, []string{"ProxyEnable", "ProxyOverride", "AutoConfigURL"}) {
		t.Fatalf("ownership %+v", res.Ownership)
	}
	if len(st.writes) != 0 {
		t.Fatalf("wrote %v", st.writes)
	}
	mustEqual(t, st.vals, now)
	if !exists(p) {
		t.Fatal("receipt removed: the original PAC URL would be lost")
	}
	r, _ := LoadReceipt(p)
	if !r.Original["AutoConfigURL"].Equal(pacUser["AutoConfigURL"]) {
		t.Fatal("receipt no longer holds the PAC URL")
	}
	// Restore again (next start): still a conflict, still nothing written.
	if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeConflict || len(st.writes) != 0 || !exists(p) {
		t.Fatalf("second restore %+v %v writes=%v", res, err, st.writes)
	}

	t.Run("repair original brings the PAC back", func(t *testing.T) {
		st, p, _ := takeover(t)
		res, err := Repair(st, p, true)
		if err != nil || res.Outcome != OutcomeRestored || exists(p) {
			t.Fatalf("%+v %v", res, err)
		}
		mustEqual(t, st.vals, pacUser)
	})
	t.Run("repair keep leaves the other client's settings", func(t *testing.T) {
		st, p, now := takeover(t)
		res, err := Repair(st, p, false)
		if err != nil || res.Outcome != OutcomeKeptExternal || exists(p) || len(st.writes) != 0 {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		mustEqual(t, st.vals, now)
	})
}
