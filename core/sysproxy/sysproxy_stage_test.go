package sysproxy

// Fourth M1 audit: only a completed takeover (applied, or restoring one)
// is evidence of ownership. A pending or unresolved receipt is never
// restored from unasked, also when the disk refuses every receipt write
// and taking MimoX's values back fails. Fake registry only.

import (
	"bytes"
	"errors"
	"os"
	"reflect"
	"strings"
	"testing"
)

// failReceiptWrites makes every receipt write fail once fail() returns
// true; restored after the test.
func failReceiptWrites(t *testing.T, fail func() bool) {
	t.Helper()
	t.Cleanup(func() { writeReceipt = writeAtomic })
	writeReceipt = func(path string, data []byte) error {
		if fail() {
			return errors.New("injected: disk full")
		}
		return writeAtomic(path, data)
	}
}

// restart is a new process on the same machine: the registry as it is,
// nothing of the old process in memory, the receipt as it is on disk.
func restart(t *testing.T, st *fakeStore) *fakeStore {
	t.Helper()
	writeReceipt, removeReceipt = writeAtomic, os.Remove
	return newStore(st.vals)
}

func readFile(t *testing.T, p string) []byte {
	t.Helper()
	b, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestRaceDuringSetWhenReceiptAndRegistryRollbackBothFail(t *testing.T) {
	const target = "127.0.0.1:7890"
	// Given: the PAC user (corp:8080, switch off).
	st, p := newStore(pacUser), receiptPath(t)
	diskFull := false
	failReceiptWrites(t, func() bool { return diskFull })
	// MimoX writes ProxyEnable; right after, another proxy client writes
	// ProxyServer = 127.0.0.1:7890 (equal to MimoX's), the disk becomes
	// full, and putting ProxyEnable back fails.
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyServer"] = SZ(target)
		diskFull = true
		f.failWrite = 2
	}

	err := Set(st, target, "", p)

	// Then Set fails and says why, every cause kept.
	for _, want := range []error{ErrExternalChange, ErrOwnershipUnresolved} {
		if !errors.Is(err, want) {
			t.Fatalf("err %v: want %v", err, want)
		}
	}
	for _, part := range []string{"update the receipt: injected", "take back MimoX's values", "update the receipt again: injected"} {
		if err == nil || !strings.Contains(err.Error(), part) {
			t.Fatalf("err %v: missing %q", err, part)
		}
	}
	if !reflect.DeepEqual(st.writes, []string{"ProxyEnable", "FAIL ProxyEnable"}) {
		t.Fatalf("writes %v", st.writes)
	}
	// On disk: the stale pending receipt (Original corp:8080, Desired 7890).
	stale := readFile(t, p)
	r, err := LoadReceipt(p)
	if err != nil || r == nil || r.Stage != StagePending || !r.Original["ProxyServer"].Equal(SZ("corp:8080")) {
		t.Fatalf("receipt on disk %+v %v", r, err)
	}
	after := Snapshot{"ProxyEnable": DWORD(1), "ProxyServer": SZ(target),
		"ProxyOverride": pacUser["ProxyOverride"], "AutoConfigURL": pacUser["AutoConfigURL"]}
	mustEqual(t, st.vals, after)

	// When: MimoX starts again and gives back a stale system proxy.
	st = restart(t, st)
	res, err := Restore(st, p)

	// Then: unresolved, nothing written, the receipt kept as it was.
	if err != nil || res.Outcome != OutcomeUnresolved {
		t.Fatalf("%+v %v", res, err)
	}
	if len(st.writes) != 0 {
		t.Fatalf("restore wrote %v over the other program's settings", st.writes)
	}
	if !reflect.DeepEqual(res.Unknown, []string{"ProxyEnable", "ProxyServer"}) || len(res.Ours) != 0 || len(res.External) != 0 {
		t.Fatalf("ownership %+v", res.Ownership)
	}
	if res.Reason == "" {
		t.Fatal("no reason for the unresolved receipt")
	}
	mustEqual(t, st.vals, after)
	if !bytes.Equal(readFile(t, p), stale) {
		t.Fatal("receipt changed by restore")
	}
	// Turning the proxy on again is refused until the user decides.
	if err := Set(st, "127.0.0.1:7897", "", p); !errors.Is(err, ErrOwnershipUnresolved) || len(st.writes) != 0 {
		t.Fatalf("set over an unresolved receipt: %v writes=%v", err, st.writes)
	}
	// The observation reports the owner as unknown, not MimoX's.
	if o, err := Observe(st, p); err != nil || o.Applied || o.Stage != StagePending || len(o.Ownership.Ours) != 0 || len(o.Ownership.Unknown) != 2 {
		t.Fatalf("%+v %v", o, err)
	}

	// The user's explicit repair is the way out.
	t.Run("keep current", func(t *testing.T) {
		st, p2 := newStore(st.vals), receiptPath(t)
		if err := os.WriteFile(p2, stale, 0o600); err != nil {
			t.Fatal(err)
		}
		res, err := Repair(st, p2, false)
		if err != nil || res.Outcome != OutcomeKeptExternal || len(st.writes) != 0 || exists(p2) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		mustEqual(t, st.vals, after)
	})
	t.Run("restore original (the user accepts overwriting)", func(t *testing.T) {
		st, p2 := newStore(st.vals), receiptPath(t)
		if err := os.WriteFile(p2, stale, 0o600); err != nil {
			t.Fatal(err)
		}
		res, err := Repair(st, p2, true)
		if err != nil || res.Outcome != OutcomeRestored || exists(p2) {
			t.Fatalf("%+v %v", res, err)
		}
		mustEqual(t, st.vals, pacUser)
	})
}

func TestRestorePendingReceiptFailsClosed(t *testing.T) {
	const target = "127.0.0.1:7897"

	t.Run("killed before any registry write", func(t *testing.T) {
		st, p := newStore(pacUser), receiptPath(t)
		setUntilKilled(st, p, 1)
		if r, _ := LoadReceipt(p); r == nil || r.Stage != StagePending {
			t.Fatalf("receipt %+v", r)
		}
		// Another program then sets its proxy, equal to MimoX's.
		st.vals["ProxyEnable"], st.vals["ProxyServer"] = DWORD(1), SZ(target)
		st = restart(t, st)
		res, err := Restore(st, p)
		if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 || !exists(p) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		// Nobody changed anything: every value is the original, nothing
		// to write and nothing to protect; the receipt goes.
		st2, p2 := newStore(pacUser), receiptPath(t)
		setUntilKilled(st2, p2, 1)
		st2 = restart(t, st2)
		if res, err := Restore(st2, p2); err != nil || res.Outcome != OutcomeOriginal || len(st2.writes) != 0 || exists(p2) {
			t.Fatalf("%+v %v writes=%v", res, err, st2.writes)
		}
	})

	t.Run("killed after some writes", func(t *testing.T) {
		st, p := newStore(pacUser), receiptPath(t)
		setUntilKilled(st, p, 3) // ProxyEnable and ProxyServer written
		st = restart(t, st)
		res, err := Restore(st, p)
		if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 || !exists(p) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
	})

	t.Run("all written, the applied receipt not persisted", func(t *testing.T) {
		st, p := newStore(pacUser), receiptPath(t)
		saves := 0
		failReceiptWrites(t, func() bool { saves++; return saves > 1 })
		err := Set(st, target, "", p)
		if err == nil || !strings.Contains(err.Error(), "record the takeover") {
			t.Fatalf("err %v", err)
		}
		mustEqual(t, st.vals, Desired(target, ""))
		st = restart(t, st)
		if r, _ := LoadReceipt(p); r == nil || r.Stage != StagePending {
			t.Fatalf("receipt %+v", r)
		}
		res, err := Restore(st, p)
		if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 || !exists(p) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		if o, err := Observe(st, p); err != nil || o.Applied || len(o.Ownership.Ours) != 0 {
			t.Fatalf("observed as MimoX's: %+v %v", o, err)
		}
		mustEqual(t, st.vals, Desired(target, ""))
	})
}

func TestRestoreAppliedReceiptStillWorks(t *testing.T) {
	// Raw shapes MimoX must give back byte for byte: an expandable bypass
	// list without a terminator, a PAC URL with two terminators, no server.
	orig := Snapshot{
		"ProxyEnable":   DWORD(0),
		"ProxyServer":   {},
		"ProxyOverride": {Present: true, Type: TypeExpandSZ, Data: []byte{'<', 0, 'l', 0, '>', 0}},
		"AutoConfigURL": {Present: true, Type: TypeSZ, Data: append(SZ("http://wpad/p.pac").Data, 0, 0)},
	}
	st, p := newStore(orig), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	r, err := LoadReceipt(p)
	if err != nil || r == nil || r.Stage != StageApplied {
		t.Fatalf("receipt %+v %v", r, err)
	}
	if o, err := Observe(st, p); err != nil || !o.Applied || len(o.Ownership.Ours) != 4 {
		t.Fatalf("%+v %v", o, err)
	}
	st = restart(t, st)
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeRestored || exists(p) {
		t.Fatalf("%+v %v", res, err)
	}
	if !reflect.DeepEqual(st.writes, []string{"AutoConfigURL", "ProxyOverride", "ProxyServer", "ProxyEnable"}) {
		t.Fatalf("writes %v", st.writes)
	}
	mustEqual(t, st.vals, orig) // presence, type and bytes
}

// writeUnresolved puts an unresolved receipt on disk: MimoX set target
// over the PAC user and stopped with all of its values in place.
func writeUnresolved(t *testing.T, target string) (*fakeStore, string) {
	t.Helper()
	p := receiptPath(t)
	r := &Receipt{Stage: StageUnresolved, Original: pacUser, Desired: Desired(target, ""), Reason: "injected"}
	if err := saveReceipt(p, r); err != nil {
		t.Fatal(err)
	}
	return newStore(Desired(target, "")), p
}

func TestRepairUnresolvedReceipt(t *testing.T) {
	const target = "127.0.0.1:7897"

	t.Run("restore is refused; restore original on request", func(t *testing.T) {
		st, p := writeUnresolved(t, target)
		if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeUnresolved || res.Reason != "injected" || len(st.writes) != 0 {
			t.Fatalf("%+v %v", res, err)
		}
		res, err := Repair(st, p, true)
		if err != nil || res.Outcome != OutcomeRestored || exists(p) {
			t.Fatalf("%+v %v", res, err)
		}
		mustEqual(t, st.vals, pacUser)
	})

	t.Run("keep current", func(t *testing.T) {
		st, p := writeUnresolved(t, target)
		res, err := Repair(st, p, false)
		if err != nil || res.Outcome != OutcomeKeptExternal || len(st.writes) != 0 || exists(p) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		mustEqual(t, st.vals, Desired(target, ""))
	})

	t.Run("another program writes while repairing", func(t *testing.T) {
		st, p := writeUnresolved(t, target)
		st.afterWrite = func(f *fakeStore) { // after the first write (AutoConfigURL)
			f.afterWrite = nil
			f.vals["ProxyServer"] = SZ("10.0.0.1:3128")
		}
		res, err := Repair(st, p, true)
		if err != nil || res.Outcome != OutcomeUnresolved || !exists(p) {
			t.Fatalf("%+v %v: reported done although a value changed underneath", res, err)
		}
		for _, w := range st.writes {
			if w == "ProxyServer" {
				t.Fatalf("writes %v: the new server was overwritten", st.writes)
			}
		}
		if !st.vals["ProxyServer"].Equal(SZ("10.0.0.1:3128")) {
			t.Fatal("new external server lost")
		}
		if r, _ := LoadReceipt(p); r == nil || r.Stage != StageUnresolved {
			t.Fatalf("receipt %+v", r)
		}
		// Asked again, the user's choice completes.
		if res, err := Repair(st, p, true); err != nil || res.Outcome != OutcomeRestored || exists(p) {
			t.Fatalf("%+v %v", res, err)
		}
		mustEqual(t, st.vals, pacUser)
	})

	t.Run("registry write fails", func(t *testing.T) {
		st, p := writeUnresolved(t, target)
		before := readFile(t, p)
		st.failWrite = 2
		res, err := Repair(st, p, true)
		if err == nil || res.Outcome == OutcomeRestored {
			t.Fatalf("%+v %v", res, err)
		}
		if !bytes.Equal(readFile(t, p), before) {
			t.Fatal("receipt changed or lost")
		}
		st.failWrite = 0
		if res, err := Repair(st, p, true); err != nil || res.Outcome != OutcomeRestored || exists(p) {
			t.Fatalf("retry %+v %v", res, err)
		}
		mustEqual(t, st.vals, pacUser)
	})

	t.Run("receipt cannot be removed", func(t *testing.T) {
		st, p := writeUnresolved(t, target)
		t.Cleanup(func() { removeReceipt = os.Remove })
		removeReceipt = func(string) error { return errors.New("injected: file in use") }
		res, err := Repair(st, p, true)
		if err == nil || res.Outcome != "" {
			t.Fatalf("%+v %v: success reported without removing the receipt", res, err)
		}
		mustEqual(t, st.vals, pacUser)
		if r, _ := LoadReceipt(p); r == nil || r.Stage != StageUnresolved {
			t.Fatalf("receipt %+v", r)
		}
		// Later: every value is the original, so the receipt is dropped
		// without writing.
		removeReceipt = os.Remove
		st.writes = nil
		if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeOriginal || len(st.writes) != 0 || exists(p) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
	})
}

func TestUnresolvedReceiptPersistenceFailure(t *testing.T) {
	const target = "127.0.0.1:7890"

	t.Run("the first receipt cannot be written: nothing is touched", func(t *testing.T) {
		st, p := newStore(pacUser), receiptPath(t)
		failReceiptWrites(t, func() bool { return true })
		if err := Set(st, target, "", p); err == nil || len(st.writes) != 0 || exists(p) {
			t.Fatalf("%v writes=%v", err, st.writes)
		}
	})

	t.Run("every later receipt write fails: the disk keeps the pending receipt", func(t *testing.T) {
		st, p := newStore(pacUser), receiptPath(t)
		saves := 0
		failReceiptWrites(t, func() bool { saves++; return saves > 1 })
		var pending []byte
		st.afterWrite = func(f *fakeStore) {
			f.afterWrite = nil
			pending = readFile(t, p)
			f.vals["ProxyServer"] = SZ(target)
			f.failWrite = 2
		}
		if err := Set(st, target, "", p); !errors.Is(err, ErrOwnershipUnresolved) {
			t.Fatalf("err %v", err)
		}
		if saves < 3 {
			t.Fatalf("%d receipt writes: the update was not retried", saves)
		}
		// What Set knew in memory (the foreign server, unresolved) never
		// reached the disk, and nothing pretends it did.
		if !bytes.Equal(readFile(t, p), pending) {
			t.Fatal("receipt on disk changed although every write failed")
		}
		// Still failing after the restart: restore and observe need no
		// receipt write and act on the disk only.
		st = newStore(st.vals)
		res, err := Restore(st, p)
		if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		if o, err := Observe(st, p); err != nil || o.Applied || o.Stage != StagePending {
			t.Fatalf("%+v %v", o, err)
		}
		if res, err := Repair(st, p, false); err != nil || res.Outcome != OutcomeKeptExternal || len(st.writes) != 0 || exists(p) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
	})

	t.Run("restoring an applied receipt that cannot be updated writes nothing", func(t *testing.T) {
		st, p := newStore(pacUser), receiptPath(t)
		if err := Set(st, target, "", p); err != nil {
			t.Fatal(err)
		}
		failReceiptWrites(t, func() bool { return true })
		st.writes = nil
		if _, err := Restore(st, p); err == nil || len(st.writes) != 0 {
			t.Fatalf("%v writes=%v", err, st.writes)
		}
		if r, _ := LoadReceipt(p); r == nil || r.Stage != StageApplied {
			t.Fatalf("receipt %+v", r)
		}
	})
}
