package svc

import (
	"errors"
	"net"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/hub/executor"
)

func okReq() TunRequest {
	return TunRequest{
		CorePort: 7891, User: "u-abcdefgh", Pass: "p-0123456789abcdef",
		Rules: []Rule{
			{Kind: "name", Pattern: "Game.exe", Action: "listener", Port: 40001},
			{Kind: "path-wildcard", Pattern: `C:\Games\*\launcher.exe`, Action: "listener", Port: 40001},
			{Kind: "name", Pattern: "updater.exe", Action: "direct"},
			{Kind: "name-wildcard", Pattern: "spy*.exe", Action: "reject"},
			{Kind: "path", Pattern: `C:\Tools\curl.exe`, Action: "core"},
		},
	}
}

func TestBuildTunConfig(t *testing.T) {
	b, err := BuildTunConfig(okReq())
	if err != nil {
		t.Fatal(err)
	}
	var cfg struct {
		Tun     map[string]any   `yaml:"tun"`
		Proxies []map[string]any `yaml:"proxies"`
		Rules   []string         `yaml:"rules"`
	}
	if err := yaml.Unmarshal(b, &cfg); err != nil {
		t.Fatal(err)
	}
	if cfg.Tun["enable"] != true || cfg.Tun["auto-route"] != true {
		t.Fatalf("tun %v", cfg.Tun)
	}
	// One proxy for the core, one per distinct listener port.
	if len(cfg.Proxies) != 2 || cfg.Proxies[0]["name"] != "core" || cfg.Proxies[1]["name"] != "core-40001" {
		t.Fatalf("proxies %v", cfg.Proxies)
	}
	for _, p := range cfg.Proxies {
		if p["server"] != "127.0.0.1" {
			t.Fatalf("proxy not on loopback: %v", p)
		}
	}
	want := []string{
		"PROCESS-NAME,mimox-core.exe,DIRECT", "PROCESS-NAME,xray.exe,DIRECT", "PROCESS-NAME,mimox.exe,DIRECT", "PROCESS-NAME,mimox-svc.exe,DIRECT",
		"PROCESS-NAME,Game.exe,core-40001",
		`PROCESS-PATH-WILDCARD,C:\Games\*\launcher.exe,core-40001`,
		"PROCESS-NAME,updater.exe,DIRECT",
		"PROCESS-NAME-WILDCARD,spy*.exe,REJECT",
		`PROCESS-PATH,C:\Tools\curl.exe,core`,
		"MATCH,core",
	}
	if strings.Join(cfg.Rules, "\n") != strings.Join(want, "\n") {
		t.Fatalf("rules\n%s\nwant\n%s", strings.Join(cfg.Rules, "\n"), strings.Join(want, "\n"))
	}
	// mihomo accepts it (parse only: no TUN is opened).
	if _, err := executor.ParseWithBytes(b); err != nil {
		t.Fatalf("mihomo rejects the TUN config: %v", err)
	}
}

func TestValidateRejects(t *testing.T) {
	bad := []func(*TunRequest){
		func(r *TunRequest) { r.CorePort = 0 },
		func(r *TunRequest) { r.User = "short" },
		func(r *TunRequest) { r.Pass = "has space here" },
		func(r *TunRequest) { r.Stack = "kernel" },
		func(r *TunRequest) { r.MTU = 100 },
		func(r *TunRequest) {
			r.Rules = []Rule{{Kind: "name", Pattern: "a.exe,DIRECT\nMATCH", Action: "direct"}}
		},
		func(r *TunRequest) { r.Rules = []Rule{{Kind: "name", Pattern: "a.exe,REJECT", Action: "direct"}} },
		func(r *TunRequest) { r.Rules = []Rule{{Kind: "geoip", Pattern: "cn", Action: "direct"}} },
		func(r *TunRequest) { r.Rules = []Rule{{Kind: "name", Pattern: "a.exe", Action: "listener"}} },
		func(r *TunRequest) { r.Rules = []Rule{{Kind: "name", Pattern: "a.exe", Action: "proxy"}} },
		func(r *TunRequest) { r.Rules = []Rule{{Kind: "name", Pattern: "  ", Action: "direct"}} },
	}
	for i, f := range bad {
		r := okReq()
		f(&r)
		if _, err := BuildTunConfig(r); err == nil {
			t.Errorf("case %d accepted", i)
		}
	}
}

type fakeEngine struct {
	mu                    sync.Mutex
	starts, reloads, stop int
	fail                  error
	last                  string
}

func (e *fakeEngine) Start([]byte) error { e.mu.Lock(); defer e.mu.Unlock(); e.starts++; return e.fail }
func (e *fakeEngine) Reload(b []byte) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.reloads++
	e.last = string(b)
	return e.fail
}
func (e *fakeEngine) Stop() { e.mu.Lock(); defer e.mu.Unlock(); e.stop++ }

func TestHandlerCommands(t *testing.T) {
	e := &fakeEngine{}
	h := &Handler{Engine: e, Dial: func(int) error { return nil }}
	if r := h.Handle(Request{Cmd: "status"}); !r.OK || r.Running {
		t.Fatalf("status %+v", r)
	}
	if r := h.Handle(Request{Cmd: "rules"}); r.OK {
		t.Fatal("rules before start must fail")
	}
	req := okReq()
	if r := h.Handle(Request{Cmd: "start", Tun: &req}); !r.OK || !r.Running || r.Rules != 5 {
		t.Fatalf("start %+v", r)
	}
	// A second start reloads instead of starting twice.
	if r := h.Handle(Request{Cmd: "start", Tun: &req}); !r.OK || e.starts != 1 || e.reloads != 1 {
		t.Fatalf("restart %+v %+v", r, e)
	}
	if r := h.Handle(Request{Cmd: "rules", Rules: req.Rules[:1]}); !r.OK || r.Rules != 1 {
		t.Fatalf("rules %+v", r)
	}
	if r := h.Handle(Request{Cmd: "rules", Rules: []Rule{{Kind: "name", Pattern: "x,y", Action: "direct"}}}); r.OK || r.Rules != 1 {
		t.Fatalf("bad rules must keep the old ones: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "rm -rf"}); r.OK {
		t.Fatal("unknown command accepted")
	}
	if r := h.Handle(Request{Cmd: "stop"}); !r.OK || r.Running || e.stop != 1 {
		t.Fatalf("stop %+v", r)
	}
	e.fail = errors.New("no wintun")
	if r := h.Handle(Request{Cmd: "start", Tun: &req}); r.OK || r.Running {
		t.Fatalf("failed start reported as running: %+v", r)
	}
}

// Without the user core the TUN would cut every program off: the watchdog
// stops it (fail open).
func TestWatchdogStopsWhenCoreGone(t *testing.T) {
	e := &fakeEngine{}
	var mu sync.Mutex
	alive := true
	h := &Handler{Engine: e, Dial: func(int) error {
		mu.Lock()
		defer mu.Unlock()
		if alive {
			return nil
		}
		return errors.New("refused")
	}}
	req := okReq()
	h.Handle(Request{Cmd: "start", Tun: &req})
	mu.Lock()
	alive = false
	mu.Unlock()
	deadline := time.Now().Add(15 * time.Second)
	for time.Now().Before(deadline) {
		if r := h.Handle(Request{Cmd: "status"}); !r.Running {
			if !strings.Contains(r.Stopped, "7891") {
				t.Fatalf("stopped without a reason: %+v", r)
			}
			return
		}
		time.Sleep(200 * time.Millisecond)
	}
	t.Fatal("TUN still running with the core gone")
}

// The line protocol end to end over a real connection.
func TestServeAndCall(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	h := &Handler{Engine: &fakeEngine{}, Dial: func(int) error { return nil }}
	go h.Serve(l)
	c, _ := net.Dial("tcp", l.Addr().String())
	r, err := Call(c, Request{Cmd: "status"})
	if err != nil || !r.OK || r.Version != Version {
		t.Fatalf("%+v %v", r, err)
	}
	c, _ = net.Dial("tcp", l.Addr().String())
	c.Write([]byte("not json\n"))
	buf := make([]byte, 256)
	n, _ := c.Read(buf)
	if !strings.Contains(string(buf[:n]), "bad request") {
		t.Fatalf("got %q", buf[:n])
	}
}

type fakeProxy struct {
	starts, stops, sets int
	rules               []Rule
}

func (p *fakeProxy) Start(r TunRequest) error { p.starts++; p.rules = r.Rules; return nil }
func (p *fakeProxy) SetRules(r []Rule)        { p.sets++; p.rules = r }
func (p *fakeProxy) Stop()                    { p.stops++ }
func (p *fakeProxy) Stats() map[string]int64  { return map[string]int64{"misses": 0} }

// The process proxy (M6a) and the TUN never run together; rules update in
// place; a new account or port restarts it.
func TestHandlerProxify(t *testing.T) {
	px := &fakeProxy{}
	h := &Handler{Engine: &fakeEngine{}, Proxy: px, Dial: func(int) error { return nil }}
	req := okReq()
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req}); !r.OK || !r.Proxify || r.Stats == nil || px.starts != 1 {
		t.Fatalf("proxify %+v", r)
	}
	if r := h.Handle(Request{Cmd: "start", Tun: &req}); r.OK {
		t.Fatal("TUN started while the process proxy runs")
	}
	req2 := req
	req2.Rules = req.Rules[:1]
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req2}); !r.OK || px.sets != 1 || px.starts != 1 || r.Rules != 1 {
		t.Fatalf("rules update %+v %+v", r, px)
	}
	req3 := req2
	req3.Pass = "another-0123456789"
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req3}); !r.OK || px.stops != 1 || px.starts != 2 {
		t.Fatalf("restart %+v %+v", r, px)
	}
	bad := req
	bad.Rules = []Rule{{Kind: "name", Pattern: "a,b", Action: "direct"}}
	if r := h.Handle(Request{Cmd: "proxify", Tun: &bad}); r.OK {
		t.Fatal("bad rules accepted")
	}
	if r := h.Handle(Request{Cmd: "proxify_stop"}); !r.OK || r.Proxify || px.stops != 2 {
		t.Fatalf("stop %+v", r)
	}
	if r := h.Handle(Request{Cmd: "start", Tun: &req}); !r.OK {
		t.Fatal("TUN after the process proxy stopped")
	}
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req}); r.OK {
		t.Fatal("process proxy started while the TUN runs")
	}
	if r := (&Handler{Engine: &fakeEngine{}}).Handle(Request{Cmd: "proxify", Tun: &req}); r.OK {
		t.Fatal("proxify without a Proxifier")
	}
}

// The process proxy on the TUN: programs without a rule go DIRECT.
func TestBuildTunConfigOnly(t *testing.T) {
	r := TunRequest{CorePort: 40000, User: "user12345", Pass: "pass12345", Only: true,
		Rules: []Rule{{Kind: "path-wildcard", Pattern: `C:\Games\X\*`, Action: "core"}}}
	b, err := BuildTunConfig(r)
	if err != nil {
		t.Fatal(err)
	}
	var cfg struct {
		Rules []string `yaml:"rules"`
	}
	if err := yaml.Unmarshal(b, &cfg); err != nil {
		t.Fatal(err)
	}
	if n := len(cfg.Rules); cfg.Rules[n-1] != "MATCH,DIRECT" || cfg.Rules[n-2] != `PROCESS-PATH-WILDCARD,C:\Games\X\*,core` {
		t.Fatalf("rules %v", cfg.Rules)
	}
	if _, err := executor.ParseWithBytes(b); err != nil {
		t.Fatal(err)
	}
}

// Process proxy engine (protocol 4): "" and "ndis" are the same engine
// (the field changing restarts it), others are refused, status says whether the NDIS driver answers.
func TestHandlerProxifyEngine(t *testing.T) {
	px := &fakeProxy{}
	ndis := false
	h := &Handler{Engine: &fakeEngine{}, Proxy: px, Dial: func(int) error { return nil }, NdisReady: func() bool { return ndis }}
	req := okReq()
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req}); !r.OK || r.Engine != "ndis" {
		t.Fatalf("default engine %+v", r)
	}
	req2 := req
	req2.Engine = "ndis"
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req2}); !r.OK || r.Engine != "ndis" || px.starts != 2 || px.stops != 1 {
		t.Fatalf("explicit engine %+v %+v", r, px)
	}
	bad := req
	bad.Engine = "windivert" // removed in 0.6.8
	if r := h.Handle(Request{Cmd: "proxify", Tun: &bad}); r.OK {
		t.Fatal("unknown engine accepted")
	}
	if r := h.Handle(Request{Cmd: "status"}); r.Ndis || r.Version != Version {
		t.Fatalf("status %+v", r)
	}
	ndis = true
	if r := h.Handle(Request{Cmd: "status"}); !r.Ndis {
		t.Fatal("ndis not reported")
	}
	h.Handle(Request{Cmd: "proxify_stop"})
}

type connProxy struct{ fakeProxy }

func (connProxy) Conns() []Conn {
	return []Conn{{Process: "game.exe", Target: "core-7001", Network: "udp"}}
}

// While the process proxy runs, "conns" lists its flows (review 0.7.5 #10).
func TestConnsFromProcessProxy(t *testing.T) {
	px := &connProxy{}
	h := &Handler{Engine: &fakeEngine{}, Proxy: px, Dial: func(int) error { return nil }}
	if r := h.Handle(Request{Cmd: "conns"}); len(r.Conns) != 0 {
		t.Fatalf("conns while stopped: %+v", r.Conns)
	}
	req := okReq()
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req}); !r.OK {
		t.Fatal(r.Error)
	}
	defer h.Handle(Request{Cmd: "proxify_stop"})
	if r := h.Handle(Request{Cmd: "conns"}); len(r.Conns) != 1 || r.Conns[0].Process != "game.exe" {
		t.Fatalf("conns: %+v", r.Conns)
	}
}

func TestStatusReportsBuildVersion(t *testing.T) {
	prev := BuildVersion
	BuildVersion = "0.7.8"
	t.Cleanup(func() { BuildVersion = prev })
	h := &Handler{Engine: &fakeEngine{}}
	r := h.Handle(Request{Cmd: "status"})
	if !r.OK || r.Version != Version || r.Build != "0.7.8" {
		t.Fatalf("unexpected status response: %+v", r)
	}
}

// R7: Multi-user conflict arbitration, stale lease rejection, and hello capabilities.
func TestR7_LeaseOwnershipAndCrossUserConflictArbitration(t *testing.T) {
	e := &fakeEngine{}
	px := &fakeProxy{}
	h := &Handler{Engine: e, Proxy: px, Dial: func(int) error { return nil }}

	// Hello reports v6 capabilities
	hello := h.Handle(Request{Cmd: "hello"})
	if !hello.OK || hello.Version != "6" || len(hello.Capabilities) == 0 {
		t.Fatalf("hello failed: %+v", hello)
	}

	req := okReq()
	// User A acquires TUN with lease-A1 and dep-A1
	r1 := h.Handle(Request{Cmd: "start", Tun: &req, Owner: "S-1-5-21-USER-A", LeaseID: "lease-A1", DeploymentID: "dep-A1"})
	if !r1.OK || !r1.Running || r1.Owner != "S-1-5-21-USER-A" || r1.LeaseID != "lease-A1" || r1.DeploymentID != "dep-A1" {
		t.Fatalf("user A start failed: %+v", r1)
	}

	// User B attempts to steal capture with TUN or proxify or stop -> MUST be refused!
	if r := h.Handle(Request{Cmd: "start", Tun: &req, Owner: "S-1-5-21-USER-B", LeaseID: "lease-B1"}); r.OK || !strings.Contains(r.Error, "another user") {
		t.Fatalf("user B start should be rejected: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "proxify", Tun: &req, Owner: "S-1-5-21-USER-B", LeaseID: "lease-B1"}); r.OK || !strings.Contains(r.Error, "another user") {
		t.Fatalf("user B proxify should be rejected: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "stop", Owner: "S-1-5-21-USER-B", LeaseID: "lease-B1"}); r.OK || !r.Running {
		t.Fatalf("user B stop must not stop user A capture: %+v", r)
	}

	// User A renews with a newer lease-A2 (same owner allowed on start)
	r2 := h.Handle(Request{Cmd: "start", Tun: &req, Owner: "S-1-5-21-USER-A", LeaseID: "lease-A2", DeploymentID: "dep-A2"})
	if !r2.OK || r2.LeaseID != "lease-A2" || r2.DeploymentID != "dep-A2" {
		t.Fatalf("same-owner lease renewal failed: %+v", r2)
	}

	// Stale lease-A1 tries to stop or update rules -> MUST be rejected!
	if r := h.Handle(Request{Cmd: "stop", Owner: "S-1-5-21-USER-A", LeaseID: "lease-A1"}); r.OK || !r.Running || !strings.Contains(r.Error, "stale lease") {
		t.Fatalf("stale lease stop must be rejected: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "rules", Rules: req.Rules, Owner: "S-1-5-21-USER-A", LeaseID: "lease-A1"}); r.OK || !strings.Contains(r.Error, "stale lease") {
		t.Fatalf("stale lease rules update must be rejected: %+v", r)
	}

	// Active lease-A2 cleanly stops and releases ownership
	rStop := h.Handle(Request{Cmd: "stop", Owner: "S-1-5-21-USER-A", LeaseID: "lease-A2"})
	if !rStop.OK || rStop.Running || rStop.Owner != "" || rStop.LeaseID != "" {
		t.Fatalf("active lease stop failed: %+v", rStop)
	}

	// After User A releases, User B can now acquire cleanly
	rB := h.Handle(Request{Cmd: "proxify", Tun: &req, Owner: "S-1-5-21-USER-B", LeaseID: "lease-B2", DeploymentID: "dep-B2"})
	if !rB.OK || !rB.Proxify || rB.Owner != "S-1-5-21-USER-B" || rB.LeaseID != "lease-B2" {
		t.Fatalf("user B acquire after release failed: %+v", rB)
	}
	h.Handle(Request{Cmd: "proxify_stop", Owner: "S-1-5-21-USER-B", LeaseID: "lease-B2"})
}
