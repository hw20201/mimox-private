package svc

import (
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestMatches(t *testing.T) {
	cases := []struct {
		kind, pat, path string
		want            bool
	}{
		{"name", "Game.exe", `C:\G\game.exe`, true},
		{"name", "Game.exe", `C:\G\game2.exe`, false},
		{"path", `C:\G\Game.exe`, `c:\g\game.exe`, true},
		{"name-wildcard", "spy*.exe", `C:\x\SpyTool.exe`, true},
		{"path-wildcard", `D:\Games\*`, `D:\Games\Foo\Bin\foo.exe`, true},
		{"path-wildcard", `D:\Games\*`, `D:\Other\foo.exe`, false},
		{"path-wildcard", `D:\Games\*\Game?.exe`, `D:\Games\a\b\Game1.exe`, true},
	}
	for _, c := range cases {
		if got := matches(c.kind, c.pat, c.path); got != c.want {
			t.Errorf("matches(%s, %s, %s) = %v", c.kind, c.pat, c.path, got)
		}
	}
}

func TestChildTracker(t *testing.T) {
	rules := []Rule{
		{Kind: "name", Pattern: "Launcher.exe", Action: "core", Children: true},
		{Kind: "name", Pattern: "Plain.exe", Action: "direct"},
	}
	var tr childTracker
	procs := []Proc{
		{PID: 10, PPID: 1, Created: 100, Path: `C:\L\Launcher.exe`},
		{PID: 11, PPID: 10, Created: 110, Path: `E:\Game\game.exe`},
		{PID: 12, PPID: 11, Created: 120, Path: `E:\Game\crash.exe`},
		{PID: 20, PPID: 1, Created: 100, Path: `C:\P\Plain.exe`},
		{PID: 21, PPID: 20, Created: 130, Path: `C:\P\helper.exe`}, // Plain has no Children
		{PID: 30, PPID: 10, Created: 50, Path: `C:\old\reused.exe`}, // parent PID reused later
	}
	got := tr.update(rules, procs)
	if strings.Join(got[0], "|") != `E:\Game\crash.exe|E:\Game\game.exe` || len(got) != 1 {
		t.Fatalf("kids = %v", got)
	}
	// The launcher exits: the game stays linked while it runs.
	got = tr.update(rules, procs[1:])
	if len(got[0]) != 2 {
		t.Fatalf("after launcher exit: %v", got)
	}
	// The game exits too.
	got = tr.update(rules, procs[3:])
	if len(got) != 0 {
		t.Fatalf("after game exit: %v", got)
	}
}

func TestBuildTunConfigKids(t *testing.T) {
	r := TunRequest{CorePort: 7000, User: "useruser", Pass: "passpass", Rules: []Rule{
		{Kind: "name", Pattern: "Launcher.exe", Action: "listener", Port: 7001, Children: true, Kids: []string{`E:\Game\game.exe`, "bad,path"}},
	}}
	b, err := BuildTunConfig(r)
	if err != nil {
		t.Fatal(err)
	}
	s := string(b)
	if !strings.Contains(s, `PROCESS-PATH,E:\Game\game.exe,core-7001`) || strings.Contains(s, "bad,path") {
		t.Fatalf("config:\n%s", s)
	}
}

func TestHandlerChildren(t *testing.T) {
	e := &fakeEngine{}
	var game atomic.Bool
	snap := func() ([]Proc, error) {
		ps := []Proc{{PID: 10, PPID: 1, Created: 1, Path: `C:\L\Launcher.exe`}}
		if game.Load() {
			ps = append(ps, Proc{PID: 11, PPID: 10, Created: 2, Path: `E:\Game\game.exe`})
		}
		return ps, nil
	}
	h := &Handler{Engine: e, Dial: func(int) error { return nil }, Snapshot: snap, ChildEvery: 10 * time.Millisecond}
	req := TunRequest{CorePort: 7000, User: "useruser", Pass: "passpass", Only: true, Rules: []Rule{
		{Kind: "name", Pattern: "Launcher.exe", Action: "core", Children: true},
	}}
	if r := h.Handle(Request{Cmd: "start", Tun: &req}); !r.OK {
		t.Fatal(r.Error)
	}
	defer h.Handle(Request{Cmd: "stop"})
	game.Store(true)
	deadline := time.Now().Add(3 * time.Second)
	for {
		e.mu.Lock()
		got := e.last
		e.mu.Unlock()
		if strings.Contains(got, `PROCESS-PATH,E:\Game\game.exe,core`) {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("no reload with the child; last config: %s", got)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// The process proxy gets a rule's children as path rules right after it.
func TestHandlerChildrenProxify(t *testing.T) {
	var mu sync.Mutex
	px := &lockedProxy{mu: &mu}
	var game atomic.Bool
	snap := func() ([]Proc, error) {
		ps := []Proc{{PID: 10, PPID: 1, Created: 1, Path: `C:\L\Launcher.exe`}}
		if game.Load() {
			ps = append(ps, Proc{PID: 11, PPID: 10, Created: 2, Path: `E:\Game\game.exe`})
		}
		return ps, nil
	}
	h := &Handler{Engine: &fakeEngine{}, Proxy: px, Dial: func(int) error { return nil }, Snapshot: snap, ChildEvery: 10 * time.Millisecond}
	req := TunRequest{CorePort: 7000, User: "useruser", Pass: "passpass", Rules: []Rule{
		{Kind: "name", Pattern: "Launcher.exe", Action: "listener", Port: 7001, Children: true},
		{Kind: "name", Pattern: "Other.exe", Action: "direct"},
	}}
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req}); !r.OK {
		t.Fatal(r.Error)
	}
	defer h.Handle(Request{Cmd: "proxify_stop"})
	game.Store(true)
	deadline := time.Now().Add(3 * time.Second)
	for {
		mu.Lock()
		rs := slices.Clone(px.rules)
		mu.Unlock()
		if len(rs) == 3 {
			if rs[1].Kind != "path" || rs[1].Pattern != `E:\Game\game.exe` || rs[1].Action != "listener" || rs[1].Port != 7001 || rs[2].Pattern != "Other.exe" {
				t.Fatalf("rules %+v", rs)
			}
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("no child rule; rules %+v", rs)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

type lockedProxy struct {
	mu    *sync.Mutex
	rules []Rule
}

func (p *lockedProxy) Start(r TunRequest) error { p.mu.Lock(); p.rules = r.Rules; p.mu.Unlock(); return nil }
func (p *lockedProxy) SetRules(r []Rule)        { p.mu.Lock(); p.rules = r; p.mu.Unlock() }
func (p *lockedProxy) Stop()                    {}
func (p *lockedProxy) Stats() map[string]int64  { return nil }
