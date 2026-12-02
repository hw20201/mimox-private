package sysproxy

// M1 audit fixes (P1-03, P1-04, P2-01, P2-03). Fake registry only.

import (
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"testing"
)

func writeLegacy(t *testing.T, p string, old Settings) {
	t.Helper()
	buf, _ := json.Marshal(old)
	if err := os.WriteFile(p, buf, 0o600); err != nil {
		t.Fatal(err)
	}
}

// An older MimoX crashed with its proxy set. Its backup never recorded what
// it wrote, so even a loopback server cannot be proven to be MimoX's.
func TestLegacyBackupCannotProveOwnershipWritesNothing(t *testing.T) {
	st, p := newStore(Desired("127.0.0.1:7897", "")), receiptPath(t)
	writeLegacy(t, p, Settings{Enabled: false, Server: "corp:8080", PACURL: "http://wpad.corp/proxy.pac"})

	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeUnknownOwner || len(st.writes) != 0 || !exists(p) {
		t.Fatalf("%+v %v writes=%v kept=%v", res, err, st.writes, exists(p))
	}
	// The user chooses to restore the original recorded by the old backup.
	res, err = Repair(st, p, true)
	if err != nil || res.Outcome != OutcomeRestored || exists(p) {
		t.Fatalf("%+v %v", res, err)
	}
	if got := Decode(st.vals); got != (Settings{Server: "corp:8080", PACURL: "http://wpad.corp/proxy.pac"}) {
		t.Fatalf("%+v", got)
	}
}

func TestLegacyBackupWithForeignLoopbackProxyKeepsIt(t *testing.T) {
	// The second case is the one the old code got wrong: the other client
	// uses the same bypass list old MimoX wrote, so every value looked like
	// MimoX's and was overwritten.
	for name, bypass := range map[string]string{"own bypass list": "localhost;<local>", "same bypass as old MimoX": DefaultBypass} {
		t.Run(name, func(t *testing.T) { legacyForeignLoopback(t, bypass) })
	}
}

func legacyForeignLoopback(t *testing.T, bypass string) {
	// Given: an old MimoX backup, and another proxy client on 127.0.0.1:7897.
	clash := Snapshot{"ProxyEnable": DWORD(1), "ProxyServer": SZ("127.0.0.1:7897"), "ProxyOverride": SZ(bypass), "AutoConfigURL": {}}
	st, p := newStore(clash), receiptPath(t)
	writeLegacy(t, p, Settings{Enabled: false})

	// When: MimoX starts and restores the stale backup.
	res, err := Restore(st, p)

	// Then: nothing is written, the backup stays, ownership is unknown.
	if err != nil || res.Outcome != OutcomeUnknownOwner {
		t.Fatalf("%+v %v", res, err)
	}
	if len(st.writes) != 0 {
		t.Fatalf("overwrote the other client: %v", st.writes)
	}
	mustEqual(t, st.vals, clash)
	if !exists(p) {
		t.Fatal("unresolved backup deleted")
	}
	// Setting the proxy is refused until the user decides.
	if err := Set(st, "127.0.0.1:7898", "", p); !errors.Is(err, ErrOwnershipUnresolved) || len(st.writes) != 0 {
		t.Fatalf("set over an unresolved backup: %v writes=%v", err, st.writes)
	}
	// "Keep current" settles it without writing.
	if res, err := Repair(st, p, false); err != nil || res.Outcome != OutcomeKeptExternal || exists(p) || len(st.writes) != 0 {
		t.Fatalf("%+v %v", res, err)
	}
	mustEqual(t, st.vals, clash)
}

func TestLegacyBackupThatIsAlreadyOriginalIsDropped(t *testing.T) {
	st, p := newStore(Snapshot{"ProxyEnable": DWORD(0), "ProxyServer": {}, "ProxyOverride": {}, "AutoConfigURL": {}}), receiptPath(t)
	writeLegacy(t, p, Settings{})
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeOriginal || exists(p) || len(st.writes) != 0 {
		t.Fatalf("%+v %v", res, err)
	}
}

func TestReceiptSchemaFailsClosed(t *testing.T) {
	good := func() map[string]any {
		r := &Receipt{V: 1, Stage: StageApplied, Original: pacUser, Desired: Desired("127.0.0.1:7897", "")}
		buf, _ := json.Marshal(r)
		var m map[string]any
		_ = json.Unmarshal(buf, &m)
		return m
	}
	edit := func(f func(m map[string]any)) func() []byte {
		return func() []byte {
			m := good()
			f(m)
			b, _ := json.Marshal(m)
			return b
		}
	}
	section := func(m map[string]any, k string) map[string]any { return m[k].(map[string]any) }
	cases := map[string]func() []byte{
		"truncated":          func() []byte { return []byte(`{"v":1,"stage":"app`) },
		"not an object":      func() []byte { return []byte(`[1,2]`) },
		"future version":     func() []byte { return []byte(`{"v":2}`) },
		"version as string":  func() []byte { return []byte(`{"v":"1"}`) },
		"version zero":       func() []byte { return []byte(`{"v":0,"stage":"applied"}`) },
		"any json":           func() []byte { return []byte(`{"foo":1}`) },
		"empty object":       func() []byte { return []byte(`{}`) },
		"legacy wrong type":  func() []byte { return []byte(`{"enabled":"yes","server":"","bypass":"","pac_url":""}`) },
		"legacy extra key":   func() []byte { return []byte(`{"enabled":true,"server":"","bypass":"","pac_url":"","x":1}`) },
		"legacy missing key": func() []byte { return []byte(`{"enabled":true,"server":"","bypass":"","pacurl":""}`) },
		"bad stage":          edit(func(m map[string]any) { m["stage"] = "done" }),
		"unknown field":      edit(func(m map[string]any) { m["extra"] = true }),
		"missing value":      edit(func(m map[string]any) { delete(section(m, "original"), "ProxyServer") }),
		"extra value":        edit(func(m map[string]any) { section(m, "desired")["ProxyBypass"] = map[string]any{"present": false} }),
		"missing desired":    edit(func(m map[string]any) { delete(m, "desired") }),
		"short dword": edit(func(m map[string]any) {
			section(m, "desired")["ProxyEnable"] = map[string]any{"present": true, "type": 4, "data": "AQ=="}
		}),
		"absent with data": edit(func(m map[string]any) {
			section(m, "desired")["AutoConfigURL"] = map[string]any{"present": false, "data": "AQ=="}
		}),
		"unknown registry type": edit(func(m map[string]any) {
			section(m, "original")["ProxyServer"] = map[string]any{"present": true, "type": 99, "data": "AA=="}
		}),
		"value not an object": edit(func(m map[string]any) { section(m, "original")["ProxyServer"] = "127.0.0.1:1" }),
	}
	for name, body := range cases {
		t.Run(name, func(t *testing.T) {
			st, p := newStore(Desired("127.0.0.1:7897", "")), receiptPath(t)
			raw := body()
			if err := os.WriteFile(p, raw, 0o600); err != nil {
				t.Fatal(err)
			}
			ops := map[string]func() error{
				"restore": func() error { _, err := Restore(st, p); return err },
				"repair":  func() error { _, err := Repair(st, p, true); return err },
				"status":  func() error { _, err := Status(st, p); return err },
				"set":     func() error { return Set(st, "127.0.0.1:7898", "", p) },
			}
			for op, run := range ops {
				if err := run(); !errors.Is(err, ErrInvalidReceipt) {
					t.Fatalf("%s: err %v, want ErrInvalidReceipt", op, err)
				}
			}
			if len(st.writes) != 0 {
				t.Fatalf("wrote %v", st.writes)
			}
			if got, _ := os.ReadFile(p); string(got) != string(raw) {
				t.Fatal("invalid receipt changed or removed")
			}
		})
	}
}

func TestRaceDuringSetPreservesForeignChange(t *testing.T) {
	// Given: the user's settings, and another program that writes its
	// server right after MimoX's first write.
	st, p := newStore(pacUser), receiptPath(t)
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyServer"] = SZ("127.0.0.1:7890")
	}

	// When: MimoX sets its proxy.
	err := Set(st, "127.0.0.1:7897", "", p)

	// Then: it stops, the foreign server is not overwritten, and its own
	// ProxyEnable write is taken back.
	if !errors.Is(err, ErrExternalChange) {
		t.Fatalf("err %v", err)
	}
	if !reflect.DeepEqual(st.writes, []string{"ProxyEnable", "ProxyEnable"}) {
		t.Fatalf("writes %v", st.writes)
	}
	if !st.vals["ProxyServer"].Equal(SZ("127.0.0.1:7890")) {
		t.Fatal("foreign server overwritten")
	}
	if !st.vals["ProxyEnable"].Equal(pacUser["ProxyEnable"]) {
		t.Fatal("MimoX's ProxyEnable left behind")
	}
	if exists(p) {
		t.Fatal("receipt kept although nothing of MimoX's is left")
	}
	// A later restore has nothing to do and writes nothing.
	st.writes = nil
	if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeNothing || len(st.writes) != 0 {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
}

func TestRaceDuringSetWhenTakingBackFailsKeepsEvidence(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyServer"] = SZ("127.0.0.1:7890")
		f.failWrite = 2 // taking back ProxyEnable fails
	}
	if err := Set(st, "127.0.0.1:7897", "", p); !errors.Is(err, ErrExternalChange) {
		t.Fatalf("err %v", err)
	}
	r, err := LoadReceipt(p)
	if err != nil || r == nil {
		t.Fatalf("receipt %v %v", r, err)
	}
	if !r.Original["ProxyServer"].Equal(SZ("127.0.0.1:7890")) {
		t.Fatal("the foreign value was not recorded as the original")
	}
	if r.Stage != StageUnresolved {
		t.Fatalf("stage %q", r.Stage)
	}
	// Later restore: unresolved, nothing written. The user's repair puts
	// back ProxyEnable only: the server is now the original.
	st.failWrite, st.writes = 0, nil
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 || !exists(p) {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
	res, err = Repair(st, p, true)
	if err != nil || res.Outcome != OutcomeRestored || !reflect.DeepEqual(st.writes, []string{"ProxyEnable"}) {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
	if !st.vals["ProxyServer"].Equal(SZ("127.0.0.1:7890")) {
		t.Fatal("foreign server overwritten by repair")
	}
}

func TestRawBytesRoundTrip(t *testing.T) {
	raw := func(typ uint32, b ...byte) Value { return Value{Present: true, Type: typ, Data: b} }
	odd := Snapshot{
		"ProxyEnable":   raw(TypeSZ, '1', 0),                           // wrong type for the switch
		"ProxyServer":   raw(TypeSZ, 'a', 0, ':', 0, '1', 0),           // no terminator
		"ProxyOverride": raw(TypeSZ, 'x', 0, 0, 0, 0, 0, 'y', 0, 0, 0), // several NULs, text after one
		"AutoConfigURL": raw(TypeSZ),                                   // present, zero bytes
	}
	st, p := newStore(odd), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	if _, err := Restore(st, p); err != nil {
		t.Fatal(err)
	}
	mustEqual(t, st.vals, odd)
	if got := Decode(odd).Bypass; got != "x" {
		t.Fatalf("decoding stops at the first NUL, got %q", got)
	}
}

// Second M1 audit, P2-02: what the OS shows is observed apart from what
// MimoX owns, and observing writes nothing.
func TestObserveSeparatesOSStateFromOwnership(t *testing.T) {
	clash := Snapshot{"ProxyEnable": DWORD(1), "ProxyServer": SZ("127.0.0.1:7890"), "ProxyOverride": SZ("localhost"), "AutoConfigURL": {}}
	none := Snapshot{"ProxyEnable": DWORD(0), "ProxyServer": {}, "ProxyOverride": {}, "AutoConfigURL": {}}

	t.Run("no proxy, no receipt", func(t *testing.T) {
		st, p := newStore(none), receiptPath(t)
		o, err := Observe(st, p)
		if err != nil || o.Settings.Enabled || o.Settings.PACURL != "" || o.Receipt || o.Ownership != nil || len(st.writes) != 0 {
			t.Fatalf("%+v %v writes=%v", o, err, st.writes)
		}
	})
	t.Run("another client's proxy, no receipt", func(t *testing.T) {
		st, p := newStore(clash), receiptPath(t)
		o, err := Observe(st, p)
		if err != nil || !o.Settings.Enabled || o.Settings.Server != "127.0.0.1:7890" || o.Receipt || o.Ownership != nil {
			t.Fatalf("%+v %v", o, err)
		}
		if len(st.writes) != 0 || exists(p) {
			t.Fatal("observing wrote something")
		}
	})
	t.Run("MimoX's proxy", func(t *testing.T) {
		st, p := newStore(none), receiptPath(t)
		if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
			t.Fatal(err)
		}
		st.writes = nil
		o, err := Observe(st, p)
		if err != nil || !o.Receipt || o.Ownership == nil || len(o.Ownership.Ours) == 0 || len(o.Ownership.External) != 0 {
			t.Fatalf("%+v %v", o, err)
		}
		if o.Settings.Server != "127.0.0.1:7897" || !o.Applied || len(st.writes) != 0 {
			t.Fatalf("%+v writes=%v", o, st.writes)
		}
	})
	t.Run("MimoX's values equal the original", func(t *testing.T) {
		st, p := newStore(Desired("127.0.0.1:7897", "")), receiptPath(t)
		if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
			t.Fatal(err)
		}
		o, err := Observe(st, p)
		if err != nil || len(o.Ownership.Ours) != 0 || !o.Applied {
			t.Fatalf("%+v %v: nobody's by field, but exactly what MimoX applied", o, err)
		}
	})
	t.Run("another client changed MimoX's proxy", func(t *testing.T) {
		st, p := newStore(none), receiptPath(t)
		if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
			t.Fatal(err)
		}
		st.vals["ProxyServer"] = SZ("127.0.0.1:7890")
		st.writes = nil
		o, err := Observe(st, p)
		if err != nil || !reflect.DeepEqual(o.Ownership.External, []string{"ProxyServer"}) || o.Applied || len(st.writes) != 0 {
			t.Fatalf("%+v %v", o, err)
		}
		if !exists(p) {
			t.Fatal("observing removed the receipt")
		}
	})
	t.Run("read denied is an error, not off", func(t *testing.T) {
		st, p := newStore(clash), receiptPath(t)
		st.readErr = errors.New("access denied")
		if _, err := Observe(st, p); err == nil {
			t.Fatal("no error")
		}
	})
	t.Run("invalid receipt still shows the settings", func(t *testing.T) {
		st, p := newStore(clash), receiptPath(t)
		_ = os.WriteFile(p, []byte(`{"v":2}`), 0o600)
		o, err := Observe(st, p)
		if err != nil || !o.Receipt || o.Ownership != nil || o.ReceiptError == "" || !o.Settings.Enabled {
			t.Fatalf("%+v %v", o, err)
		}
		if got, _ := os.ReadFile(p); string(got) != `{"v":2}` {
			t.Fatal("receipt changed")
		}
	})
}

// Third M1 audit, P1-01: "restore the original" re-reads each field before
// writing it, so a change made while repairing is kept, reported as a
// conflict, and the receipt stays for another repair.
func TestRaceDuringRepairOriginalPreservesNewExternalChange(t *testing.T) {
	// Given a PAC user, MimoX's proxy, and Clash moving ProxyServer.
	st, p := newStore(pacUser), receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	st.vals["ProxyServer"] = SZ("127.0.0.1:7890")
	if res, _ := Restore(st, p); res.Outcome != OutcomeConflict {
		t.Fatalf("setup: %+v", res)
	}

	// When the user repairs to the original and, right after MimoX's first
	// write, ProxyServer is changed again.
	st.writes = nil
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyServer"] = SZ("127.0.0.1:7891")
	}
	res, err := Repair(st, p, true)

	// Then the new value is not overwritten and nothing claims a restore.
	if err != nil || res.Outcome != OutcomeConflict {
		t.Fatalf("%+v %v", res, err)
	}
	if !reflect.DeepEqual(res.External, []string{"ProxyServer"}) {
		t.Fatalf("ownership %+v", res.Ownership)
	}
	for _, w := range st.writes {
		if w == "ProxyServer" {
			t.Fatalf("ProxyServer written although it changed while repairing: %v", st.writes)
		}
	}
	if !st.vals["ProxyServer"].Equal(SZ("127.0.0.1:7891")) {
		t.Fatal("the change made while repairing was overwritten")
	}
	// The other fields are back to the original.
	for _, f := range []string{"ProxyEnable", "ProxyOverride", "AutoConfigURL"} {
		if !st.vals[f].Equal(pacUser[f]) {
			t.Fatalf("%s = %+v, want the original", f, st.vals[f])
		}
	}
	if !exists(p) {
		t.Fatal("receipt removed although the repair is not complete")
	}
	r, _ := LoadReceipt(p)
	if !r.Original["AutoConfigURL"].Equal(pacUser["AutoConfigURL"]) || !r.Original["ProxyServer"].Equal(pacUser["ProxyServer"]) {
		t.Fatal("the receipt lost the original")
	}

	// When the user repairs again with nothing racing, the original comes back.
	st.writes = nil
	res, err = Repair(st, p, true)
	if err != nil || res.Outcome != OutcomeRestored {
		t.Fatalf("second repair %+v %v", res, err)
	}
	if !reflect.DeepEqual(st.writes, []string{"ProxyServer"}) {
		t.Fatalf("writes %v", st.writes)
	}
	mustEqual(t, st.vals, pacUser)
	if exists(p) {
		t.Fatal("receipt kept after a confirmed repair")
	}
}

// A field changed while repairing an old-format backup is not attributable
// either: unknown owner, receipt kept.
func TestRaceDuringLegacyRepairKeepsBackup(t *testing.T) {
	st, p := newStore(Desired("127.0.0.1:7897", "")), receiptPath(t)
	writeLegacy(t, p, Settings{Enabled: false, Server: "corp:8080", PACURL: "http://wpad.corp/proxy.pac"})
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyServer"] = SZ("127.0.0.1:7891")
	}
	res, err := Repair(st, p, true)
	if err != nil || res.Outcome != OutcomeUnknownOwner || !exists(p) {
		t.Fatalf("%+v %v kept=%v", res, err, exists(p))
	}
	if !st.vals["ProxyServer"].Equal(SZ("127.0.0.1:7891")) {
		t.Fatal("overwritten")
	}
}

// Third M1 audit, P2-01: another program writes, before MimoX gets to that
// field, exactly the value MimoX was about to write. It is still that
// program's value: Set stops, records it as the original, takes back its
// own writes, and a later restore never puts the old value over it.
func TestRaceDuringSetPreservesForeignChangeEqualToDesired(t *testing.T) {
	const target = "127.0.0.1:7890"
	race := func(st *fakeStore) {
		st.afterWrite = func(f *fakeStore) { // right after MimoX's first write (ProxyEnable)
			f.afterWrite = nil
			f.vals["ProxyServer"] = SZ(target)
		}
	}

	// Given the user's corp:8080 (with PAC) and the race
	st, p := newStore(pacUser), receiptPath(t)
	race(st)

	// When MimoX sets 127.0.0.1:7890
	err := Set(st, target, "", p)

	// Then it notices the change although it equals its own value
	if !errors.Is(err, ErrExternalChange) {
		t.Fatalf("err %v", err)
	}
	if !reflect.DeepEqual(st.writes, []string{"ProxyEnable", "ProxyEnable"}) {
		t.Fatalf("writes %v: only ProxyEnable written and taken back", st.writes)
	}
	if !st.vals["ProxyServer"].Equal(SZ(target)) {
		t.Fatal("the other program's server was changed")
	}
	want := Snapshot{}
	for k, v := range pacUser {
		want[k] = v
	}
	want["ProxyServer"] = SZ(target)
	mustEqual(t, st.vals, want)
	// Nothing of MimoX's is left, so no receipt (never marked applied).
	if exists(p) {
		r, _ := LoadReceipt(p)
		t.Fatalf("receipt kept: %+v", r)
	}
	st.writes = nil
	if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeNothing || len(st.writes) != 0 {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
	mustEqual(t, st.vals, want)

	t.Run("taking back fails: the receipt records the foreign value as the original", func(t *testing.T) {
		st, p := newStore(pacUser), receiptPath(t)
		st.afterWrite = func(f *fakeStore) {
			f.afterWrite = nil
			f.vals["ProxyServer"] = SZ(target)
			f.failWrite = 2 // putting ProxyEnable back fails
		}
		if err := Set(st, target, "", p); !errors.Is(err, ErrExternalChange) {
			t.Fatalf("err %v", err)
		}
		r, err := LoadReceipt(p)
		if err != nil || r == nil {
			t.Fatalf("receipt %v %v", r, err)
		}
		if r.Stage != StageUnresolved {
			t.Fatalf("stage %q", r.Stage)
		}
		if !r.Original["ProxyServer"].Equal(SZ(target)) {
			t.Fatalf("original ProxyServer %+v: the observed foreign value must be recorded", r.Original["ProxyServer"])
		}
		for _, f := range []string{"ProxyOverride", "AutoConfigURL"} {
			if !r.Original[f].Equal(pacUser[f]) {
				t.Fatalf("original %s lost", f)
			}
		}
		// As evidence: only ProxyEnable is MimoX's, ProxyServer nobody's.
		// The receipt is untrusted, so automatically nothing is MimoX's.
		cur, _ := st.Read()
		if own := classify(cur, r, false); !reflect.DeepEqual(own.Ours, []string{"ProxyEnable"}) || len(own.External) != 0 {
			t.Fatalf("ownership %+v", own)
		}
		if own := Classify(cur, r); len(own.Ours) != 0 || !reflect.DeepEqual(own.Unknown, []string{"ProxyEnable"}) {
			t.Fatalf("untrusted ownership %+v", own)
		}
		// A later restore writes nothing; the user's repair puts back only
		// ProxyEnable, never corp:8080.
		st.failWrite, st.writes = 0, nil
		res, err := Restore(st, p)
		if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		res, err = Repair(st, p, true)
		if err != nil || res.Outcome != OutcomeRestored || !reflect.DeepEqual(st.writes, []string{"ProxyEnable"}) {
			t.Fatalf("%+v %v writes=%v", res, err, st.writes)
		}
		if !st.vals["ProxyServer"].Equal(SZ(target)) {
			t.Fatal("repair wrote the old server over the other program's")
		}
		if exists(p) {
			t.Fatal("receipt kept after a confirmed restore")
		}
	})
}

// The receipt cannot be updated when Set stops on a foreign value equal to
// MimoX's: MimoX still takes back its own writes, and with nothing of its
// own left the stale receipt (which would count that value as MimoX's) is
// removed, so no restore can write the old value over it.
func TestRaceDuringSetWhenReceiptUpdateFailsTakesBackAndDropsStaleReceipt(t *testing.T) {
	const target = "127.0.0.1:7890"
	st, p := newStore(pacUser), receiptPath(t)
	failing := false
	t.Cleanup(func() { writeReceipt = writeAtomic })
	writeReceipt = func(path string, data []byte) error {
		if failing {
			return errors.New("injected: disk full")
		}
		return writeAtomic(path, data)
	}
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyServer"] = SZ(target)
		failing = true
	}

	err := Set(st, target, "", p)

	if !errors.Is(err, ErrExternalChange) {
		t.Fatalf("err %v", err)
	}
	if !reflect.DeepEqual(st.writes, []string{"ProxyEnable", "ProxyEnable"}) {
		t.Fatalf("writes %v", st.writes)
	}
	if exists(p) {
		t.Fatal("stale receipt kept: it would count the foreign server as MimoX's")
	}
	failing = false
	st.writes = nil
	if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeNothing || len(st.writes) != 0 {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
	if !st.vals["ProxyServer"].Equal(SZ(target)) {
		t.Fatal("foreign server overwritten")
	}
}

// Same, but MimoX's ProxyEnable cannot be taken back either: its value
// stays, so the receipt is saved again (unresolved) with the foreign value
// as the original; restore writes nothing, the user's repair ProxyEnable
// only.
func TestRaceDuringSetWhenReceiptUpdateFailsOnceKeepsEvidence(t *testing.T) {
	const target = "127.0.0.1:7890"
	st, p := newStore(pacUser), receiptPath(t)
	failures := 0
	t.Cleanup(func() { writeReceipt = writeAtomic })
	writeReceipt = func(path string, data []byte) error {
		if failures > 0 {
			failures--
			return errors.New("injected: disk full")
		}
		return writeAtomic(path, data)
	}
	st.afterWrite = func(f *fakeStore) {
		f.afterWrite = nil
		f.vals["ProxyServer"] = SZ(target)
		f.failWrite = 2 // taking back ProxyEnable fails
		failures = 1    // the first receipt update fails
	}

	if err := Set(st, target, "", p); !errors.Is(err, ErrExternalChange) {
		t.Fatalf("err %v", err)
	}
	r, err := LoadReceipt(p)
	if err != nil || r == nil || !r.Original["ProxyServer"].Equal(SZ(target)) {
		t.Fatalf("receipt %+v %v", r, err)
	}
	if r.Stage != StageUnresolved {
		t.Fatalf("stage %q", r.Stage)
	}
	st.failWrite, st.writes = 0, nil
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeUnresolved || len(st.writes) != 0 {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
	res, err = Repair(st, p, true)
	if err != nil || res.Outcome != OutcomeRestored || !reflect.DeepEqual(st.writes, []string{"ProxyEnable"}) {
		t.Fatalf("%+v %v writes=%v", res, err, st.writes)
	}
	if !st.vals["ProxyServer"].Equal(SZ(target)) {
		t.Fatal("foreign server overwritten")
	}
}
