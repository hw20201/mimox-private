package engine

import (
	"fmt"
	"os"
	"testing"

	"github.com/metacubex/mihomo/adapter/outboundgroup"
	"github.com/metacubex/mihomo/tunnel"
)

func nowOf(t *testing.T, group string) string {
	t.Helper()
	p, ok := tunnel.Proxies()[group]
	if !ok {
		t.Fatalf("no group %s", group)
	}
	s, ok := p.Adapter().(*outboundgroup.Selector)
	if !ok {
		t.Fatalf("%s is not a select group", group)
	}
	return s.Now()
}

// The saved choice is in place when the engine starts: the first connection
// does not go through the group's first member (SPEC §3.6).
func TestSelectionsAppliedBeforeStart(t *testing.T) {
	home, err := os.MkdirTemp("", "mimox-select-")
	if err != nil {
		t.Fatal(err)
	}
	cfg := func(choice string) []byte {
		return []byte(fmt.Sprintf(`mixed-port: %d
mode: rule
log-level: warning
profile: {store-selected: true}
proxies:
  - {name: first, type: direct}
  - {name: second, type: direct}
proxy-groups:
  - {name: G, type: select, proxies: [first, second]}
rules:
  - MATCH,G
%s: {G: %s}
`, freePort(t), SelectKey, choice))
	}
	if err := Start(Options{HomeDir: home, ControllerAddr: fmt.Sprintf("127.0.0.1:%d", freePort(t)), Secret: "s"}, cfg("second")); err != nil {
		t.Fatal(err)
	}
	defer Stop()
	if got := nowOf(t, "G"); got != "second" {
		t.Fatalf("after start G = %q, want second", got)
	}
	// A reload carries the choice too (the groups are rebuilt).
	if err := Reload(cfg("first")); err != nil {
		t.Fatal(err)
	}
	if got := nowOf(t, "G"); got != "first" {
		t.Fatalf("after reload G = %q, want first", got)
	}
	// An unknown member keeps the default instead of failing.
	if err := Reload(cfg("gone")); err != nil {
		t.Fatal(err)
	}
	if got := nowOf(t, "G"); got != "first" {
		t.Fatalf("unknown member: G = %q, want the default first", got)
	}
	if err := Validate(home, []byte("x-mimox-select: [1, 2]\n")); err == nil {
		t.Fatal("a malformed choice map must not validate")
	}
}
