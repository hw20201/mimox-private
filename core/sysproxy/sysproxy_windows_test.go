//go:build windows

package sysproxy

// The real Windows registry adapter, on a throwaway key under
// HKCU\Software that the test creates and deletes. It never opens Internet
// Settings and never notifies WinINet: the machine's system proxy is not
// touched.

import (
	"fmt"
	"os"
	"testing"
	"time"

	"golang.org/x/sys/windows/registry"
)

func scratchKey(t *testing.T) RegistryStore {
	t.Helper()
	path := fmt.Sprintf(`Software\MimoX-sysproxy-test-%d-%d`, os.Getpid(), time.Now().UnixNano())
	k, _, err := registry.CreateKey(registry.CURRENT_USER, path, registry.ALL_ACCESS)
	if err != nil {
		t.Fatal(err)
	}
	k.Close()
	t.Cleanup(func() {
		if err := registry.DeleteKey(registry.CURRENT_USER, path); err != nil {
			t.Errorf("delete %s: %v", path, err)
		}
	})
	return RegistryStore{Path: path, NotifyWinINet: false}
}

func TestRegistryStoreKeepsRawBytes(t *testing.T) {
	st := scratchKey(t)
	raw := func(typ uint32, b ...byte) Value { return Value{Present: true, Type: typ, Data: b} }
	want := Snapshot{
		"ProxyEnable":   raw(TypeSZ, '1', 0),                           // wrong type
		"ProxyServer":   raw(TypeExpandSZ, 'a', 0, ':', 0, '1', 0),     // no terminator
		"ProxyOverride": raw(TypeSZ, 'x', 0, 0, 0, 0, 0, 'y', 0, 0, 0), // several NULs
		"AutoConfigURL": raw(TypeSZ),                                   // zero bytes
	}
	for _, f := range Fields {
		if err := st.Write(f, want[f]); err != nil {
			t.Fatalf("write %s: %v", f, err)
		}
	}
	got, err := st.Read()
	if err != nil {
		t.Fatal(err)
	}
	mustEqual(t, got, want)

	// Absent values read as absent and deleting a missing value is fine.
	for _, f := range Fields {
		if err := st.Write(f, Value{}); err != nil {
			t.Fatal(err)
		}
		if err := st.Write(f, Value{}); err != nil {
			t.Fatalf("second delete of %s: %v", f, err)
		}
	}
	got, _ = st.Read()
	for _, f := range Fields {
		if got[f].Present {
			t.Fatalf("%s still present", f)
		}
	}
}

func TestRegistryStoreSetRestoreCycle(t *testing.T) {
	st := scratchKey(t)
	for _, f := range Fields {
		if err := st.Write(f, pacUser[f]); err != nil {
			t.Fatal(err)
		}
	}
	p := receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	got, _ := st.Read()
	mustEqual(t, got, Desired("127.0.0.1:7897", ""))
	if s := Decode(got); !s.Enabled || s.Server != "127.0.0.1:7897" || s.PACURL != "" {
		t.Fatalf("%+v", s)
	}
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeRestored {
		t.Fatalf("%+v %v", res, err)
	}
	got, _ = st.Read()
	mustEqual(t, got, pacUser)
	if exists(p) {
		t.Fatal("receipt kept")
	}
}

func TestRegistryStoreExternalChangeKept(t *testing.T) {
	st := scratchKey(t)
	for _, f := range Fields {
		_ = st.Write(f, pacUser[f])
	}
	p := receiptPath(t)
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	// Another client takes over in the real registry.
	if err := st.Write("ProxyServer", SZ("127.0.0.1:7890")); err != nil {
		t.Fatal(err)
	}
	res, err := Restore(st, p)
	if err != nil || res.Outcome != OutcomeKeptExternal {
		t.Fatalf("%+v %v", res, err)
	}
	got, _ := st.Read()
	if !got["ProxyServer"].Equal(SZ("127.0.0.1:7890")) {
		t.Fatal("foreign server overwritten")
	}
}

// RegSetValueExW stores a string without a terminator together with the
// terminator when the bytes right after the slice are zero. Write must
// store exactly the slice.
func TestRegistryStoreWritesNoHiddenTerminator(t *testing.T) {
	st := scratchKey(t)
	backing := []byte{'a', 0, 'b', 0, 0, 0, 0, 0}
	for _, typ := range []uint32{TypeSZ, TypeExpandSZ} {
		v := Value{Present: true, Type: typ, Data: backing[:4]}
		if err := st.Write("ProxyServer", v); err != nil {
			t.Fatal(err)
		}
		got, err := st.Read()
		if err != nil {
			t.Fatal(err)
		}
		if !got["ProxyServer"].Equal(v) {
			t.Fatalf("type %d: stored %v, want %v", typ, got["ProxyServer"].Data, v.Data)
		}
	}
}
