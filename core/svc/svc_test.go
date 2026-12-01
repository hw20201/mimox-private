package svc

import (
	"encoding/json"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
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

	// AUD-05: Same Owner with DIFFERENT LeaseID MUST be refused while unexpired!
	if r := h.Handle(Request{Cmd: "start", Tun: &req, Owner: "S-1-5-21-USER-A", LeaseID: "lease-A2", DeploymentID: "dep-A2"}); r.OK || !strings.Contains(r.Error, "stale lease") {
		t.Fatalf("same-owner different-lease takeover must be refused: %+v", r)
	}
	// Explicit Force takeover by newer session lease-A2 succeeds
	r2 := h.Handle(Request{Cmd: "start", Tun: &req, Owner: "S-1-5-21-USER-A", LeaseID: "lease-A2", DeploymentID: "dep-A2", Force: true})
	if !r2.OK || r2.LeaseID != "lease-A2" || r2.DeploymentID != "dep-A2" {
		t.Fatalf("explicit force takeover failed: %+v", r2)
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

// P1-05: Watchdog rejects open TCP ports whose authenticated identity,
// deployment ID, config hash, or core health fails, and accepts valid cores.
func TestP1_05_WatchdogAuthenticatedHealthAndIdentity(t *testing.T) {
	// Start a mock loopback core TCP listener (always accepts TCP!).
	tcpLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer tcpLn.Close()
	go func() {
		for {
			c, err := tcpLn.Accept()
			if err != nil {
				return
			}
			c.Close()
		}
	}()
	tcpPort := tcpLn.Addr().(*net.TCPAddr).Port

	var mu sync.Mutex
	payload := CoreHealthPayload{
		OK:           true,
		App:          "mimox-core",
		Running:      true,
		InstanceID:   "inst-live-1",
		DeploymentID: "dep-live-1",
		LeaseID:      "lease-1",
		ConfigHash:   "sha256-aaa",
	}
	wantSecret := "top-secret-token"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+wantSecret {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		mu.Lock()
		p := payload
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(p)
	}))
	defer srv.Close()
	healthAddr := strings.TrimPrefix(srv.URL, "http://")

	waitStop := func(t *testing.T, h *Handler, expectSubstr string) {
		t.Helper()
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			st := h.Handle(Request{Cmd: "status"})
			if !st.Running {
				if !strings.Contains(st.Stopped, expectSubstr) {
					t.Fatalf("expected stopped reason containing %q, got %q", expectSubstr, st.Stopped)
				}
				return
			}
			time.Sleep(25 * time.Millisecond)
		}
		t.Fatalf("watchdog failed to stop TUN (expected %q)", expectSubstr)
	}

	makeHandler := func() *Handler {
		return &Handler{
			Engine:           &fakeEngine{},
			Dial:             func(int) error { return nil }, // TCP port stays open!
			WatchdogInterval: 30 * time.Millisecond,
		}
	}

	// 1. Valid authenticated core passes verification and stays running.
	hOK := makeHandler()
	req := okReq()
	req.CorePort = tcpPort
	startReq := Request{
		Cmd:            "start",
		Tun:            &req,
		Owner:          "user-A",
		LeaseID:        "lease-1",
		DeploymentID:   "dep-live-1",
		HealthAddr:     healthAddr,
		HealthSecret:   wantSecret,
		CoreInstanceID: "inst-live-1",
		ConfigHash:     "sha256-aaa",
	}
	if r := hOK.Handle(startReq); !r.OK || !r.Running {
		t.Fatalf("valid start failed: %+v", r)
	}
	time.Sleep(200 * time.Millisecond)
	if st := hOK.Handle(Request{Cmd: "status"}); !st.Running {
		t.Fatalf("healthy authenticated core was unexpectedly stopped: %+v", st)
	}

	// 2. TCP port stays open, but core reports unhealthy (ok: false) -> MUST stop!
	mu.Lock()
	payload.OK = false
	payload.Error = "mihomo listener dead"
	mu.Unlock()
	waitStop(t, hOK, "core unhealthy")

	// Reset healthy payload
	mu.Lock()
	payload.OK = true
	payload.Error = ""
	mu.Unlock()

	// 3. Wrong Bearer secret -> authentication failure -> MUST stop!
	hAuth := makeHandler()
	badSecretReq := startReq
	badSecretReq.HealthSecret = "wrong-secret"
	hAuth.Handle(badSecretReq)
	waitStop(t, hAuth, "authentication failed")

	// 4. Impostor / old instance ID -> MUST stop!
	hInst := makeHandler()
	wrongInstReq := startReq
	wrongInstReq.CoreInstanceID = "inst-expected-new"
	hInst.Handle(wrongInstReq)
	waitStop(t, hInst, "core instance mismatch")

	// 5. Deployment ID mismatch -> MUST stop!
	hDep := makeHandler()
	wrongDepReq := startReq
	wrongDepReq.DeploymentID = "dep-other"
	hDep.Handle(wrongDepReq)
	waitStop(t, hDep, "core deployment mismatch")

	// 6. Config hash mismatch -> MUST stop!
	hHash := makeHandler()
	wrongHashReq := startReq
	wrongHashReq.ConfigHash = "sha256-different"
	hHash.Handle(wrongHashReq)
	waitStop(t, hHash, "core config digest mismatch")

	// 7. Raw TCP port with no SOCKS5 auth (impostor non-MimoX service) fails verifySocks5Auth!
	if err := verifySocks5Auth(tcpPort, req.User, req.Pass); err == nil {
		t.Fatal("verifySocks5Auth must reject raw TCP impostor that cannot authenticate SOCKS5")
	}
}

// P1-05: Expired deployment lease immediately stops capture; timely renew keeps it alive.
func TestP1_05_WatchdogLeaseExpiryAndRenew(t *testing.T) {
	var clkMu sync.Mutex
	curTime := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	now := func() time.Time {
		clkMu.Lock()
		defer clkMu.Unlock()
		return curTime
	}
	advance := func(d time.Duration) {
		clkMu.Lock()
		curTime = curTime.Add(d)
		clkMu.Unlock()
	}

	h := &Handler{
		Engine:           &fakeEngine{},
		HealthCheck:      func(WatchdogTarget) error { return nil },
		WatchdogInterval: 25 * time.Millisecond,
		Now:              now,
	}
	req := okReq()
	r := h.Handle(Request{
		Cmd:            "start",
		Tun:            &req,
		Owner:          "user-A",
		LeaseID:        "lease-1",
		DeploymentID:   "dep-1",
		CoreInstanceID: "inst-1",
		LeaseTTLSec:    10,
	})
	if !r.OK || !r.Running {
		t.Fatalf("start failed: %+v", r)
	}

	// Renew at +8s extends lease to +18s
	advance(8 * time.Second)
	rn := h.Handle(Request{
		Cmd:            "renew",
		Owner:          "user-A",
		LeaseID:        "lease-1",
		DeploymentID:   "dep-1",
		CoreInstanceID: "inst-1",
		LeaseTTLSec:    10,
	})
	if !rn.OK || !rn.Running {
		t.Fatalf("renew failed: %+v", rn)
	}

	// Still alive at +15s (3s before renewed expiry)
	advance(7 * time.Second)
	time.Sleep(80 * time.Millisecond)
	if st := h.Handle(Request{Cmd: "status"}); !st.Running {
		t.Fatalf("lease should still be valid after renew: %+v", st)
	}

	// Advance past renewed expiry (+20s > +18s): watchdog MUST stop immediately!
	advance(5 * time.Second)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if st := h.Handle(Request{Cmd: "status"}); !st.Running {
			if !strings.Contains(st.Stopped, "lease expired") {
				t.Fatalf("expected lease expired stop reason, got %q", st.Stopped)
			}
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("TUN still running after deployment lease expired")
}

// AUD-05: Strict lease ownership separates Owner, LeaseID, Generation, and DeploymentID.
func TestAUD_05_StrictLeaseOwnership(t *testing.T) {
	var clkMu sync.Mutex
	curTime := time.Date(2026, 12, 1, 15, 0, 0, 0, time.UTC)
	now := func() time.Time {
		clkMu.Lock()
		defer clkMu.Unlock()
		return curTime
	}
	advance := func(d time.Duration) {
		clkMu.Lock()
		curTime = curTime.Add(d)
		clkMu.Unlock()
	}

	h := &Handler{
		Engine:           &fakeEngine{},
		Proxy:            &fakeProxy{},
		HealthCheck:      func(WatchdogTarget) error { return nil },
		WatchdogInterval: time.Hour, // manual clock test for lease arbitration
		Now:              now,
	}
	req := okReq()

	// Session 1 starts with Owner=userA, LeaseID=sess-1, Generation=2, TTL=30s
	r1 := h.Handle(Request{
		Cmd:          "start",
		Tun:          &req,
		Owner:        "userA",
		LeaseID:      "sess-1",
		DeploymentID: "dep-1",
		Generation:   2,
		LeaseTTLSec:  30,
	})
	if !r1.OK || !r1.Running || r1.Generation != 2 {
		t.Fatalf("session 1 start failed: %+v", r1)
	}

	// 1. Same Owner, different LeaseID -> REJECTED on start, proxify, renew, stop!
	for _, cmd := range []string{"start", "renew", "stop"} {
		r := h.Handle(Request{Cmd: cmd, Tun: &req, Owner: "userA", LeaseID: "sess-2", DeploymentID: "dep-2", Generation: 3})
		if r.OK {
			t.Fatalf("same owner different lease (%s) MUST be rejected: %+v", cmd, r)
		}
	}

	// 2. Different Owner, same LeaseID -> REJECTED!
	if r := h.Handle(Request{Cmd: "renew", Owner: "userB", LeaseID: "sess-1", Generation: 2}); r.OK {
		t.Fatalf("different owner same lease MUST be rejected: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "stop", Owner: "userB", LeaseID: "sess-1", Generation: 2}); r.OK || !r.Running {
		t.Fatalf("different owner same lease stop MUST be rejected: %+v", r)
	}

	// 3. Empty LeaseID -> REJECTED on start, renew, stop!
	for _, cmd := range []string{"start", "renew", "stop"} {
		r := h.Handle(Request{Cmd: cmd, Tun: &req, Owner: "userA", LeaseID: "", Generation: 3})
		if r.OK {
			t.Fatalf("empty lease_id (%s) MUST be rejected: %+v", cmd, r)
		}
	}

	// 4. Empty Owner -> REJECTED on start, renew, stop!
	for _, cmd := range []string{"start", "renew", "stop"} {
		r := h.Handle(Request{Cmd: cmd, Tun: &req, Owner: "", LeaseID: "sess-1", Generation: 3})
		if r.OK {
			t.Fatalf("empty owner (%s) MUST be rejected: %+v", cmd, r)
		}
	}

	// 5. Stale Generation (gen 1 < active gen 2) -> REJECTED even with matching Owner & LeaseID!
	if r := h.Handle(Request{Cmd: "renew", Owner: "userA", LeaseID: "sess-1", Generation: 1, LeaseTTLSec: 30}); r.OK {
		t.Fatalf("stale generation renew MUST be rejected: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "stop", Owner: "userA", LeaseID: "sess-1", Generation: 1}); r.OK || !r.Running {
		t.Fatalf("stale generation stop MUST be rejected: %+v", r)
	}

	// 6. Unexpired lease normal renew with matching Owner + LeaseID + Generation=2 succeeds
	advance(10 * time.Second)
	if r := h.Handle(Request{Cmd: "renew", Owner: "userA", LeaseID: "sess-1", DeploymentID: "dep-1", Generation: 2, LeaseTTLSec: 30}); !r.OK {
		t.Fatalf("valid renew failed: %+v", r)
	}

	// 7. Expire lease (+35s > 30s): old session renew fails, stale gen takeover fails, newer gen takeover succeeds!
	advance(35 * time.Second)
	if r := h.Handle(Request{Cmd: "renew", Owner: "userA", LeaseID: "sess-1", Generation: 2, LeaseTTLSec: 30}); r.OK {
		t.Fatalf("renew on already-expired lease MUST fail: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "start", Tun: &req, Owner: "userA", LeaseID: "sess-2", DeploymentID: "dep-2", Generation: 2, LeaseTTLSec: 30}); r.OK {
		t.Fatalf("expired takeover with non-increasing generation MUST fail: %+v", r)
	}
	r2 := h.Handle(Request{Cmd: "start", Tun: &req, Owner: "userA", LeaseID: "sess-2", DeploymentID: "dep-2", Generation: 3, LeaseTTLSec: 30})
	if !r2.OK || !r2.Running || r2.LeaseID != "sess-2" || r2.Generation != 3 {
		t.Fatalf("expired lease takeover with newer generation failed: %+v", r2)
	}

	// 8. Old session (sess-1) tries to stop or renew new session (sess-2) -> REJECTED!
	if r := h.Handle(Request{Cmd: "stop", Owner: "userA", LeaseID: "sess-1", Generation: 3}); r.OK || !r.Running {
		t.Fatalf("old session MUST NOT stop new session: %+v", r)
	}
	if r := h.Handle(Request{Cmd: "renew", Owner: "userA", LeaseID: "sess-1", Generation: 3, LeaseTTLSec: 30}); r.OK {
		t.Fatalf("old session MUST NOT renew new session: %+v", r)
	}

	// 9. Concurrent start race between two sessions -> strictly one acquires cleanly!
	hRace := &Handler{
		Engine:           &fakeEngine{},
		HealthCheck:      func(WatchdogTarget) error { return nil },
		WatchdogInterval: time.Hour,
		Now:              now,
	}
	var wg sync.WaitGroup
	var okCount int32
	results := make([]Response, 2)
	for i, lid := range []string{"race-1", "race-2"} {
		wg.Add(1)
		go func(idx int, lease string) {
			defer wg.Done()
			rCopy := okReq()
			res := hRace.Handle(Request{
				Cmd:          "start",
				Tun:          &rCopy,
				Owner:        "userA",
				LeaseID:      lease,
				DeploymentID: "dep-" + lease,
				Generation:   idx + 1,
				LeaseTTLSec:  30,
			})
			results[idx] = res
			if res.OK {
				clkMu.Lock()
				okCount++
				clkMu.Unlock()
			}
		}(i, lid)
	}
	wg.Wait()
	if okCount != 1 {
		t.Fatalf("expected strictly 1 concurrent session to win, got %d (%+v)", okCount, results)
	}
	h.Handle(Request{Cmd: "stop", Owner: "userA", LeaseID: "sess-2", Generation: 3})
	for _, res := range results {
		if res.OK {
			hRace.Handle(Request{Cmd: "stop", Owner: res.Owner, LeaseID: res.LeaseID, Generation: res.Generation})
		}
	}
}

// AUD-06: Watchdog authenticated health check MUST NOT silently downgrade;
// covers v6 validation, endpoint closure, core restart, identity/config/deployment
// mismatch, SOCKS5-open-but-health-wrong, and explicit v5 vs v6 negotiation.
func TestAUD_06_WatchdogNoSilentDowngradeAndProtocolNegotiation(t *testing.T) {
	// Mock SOCKS5 server that ALWAYS authenticates cleanly — proving SOCKS5
	// reachability alone can NEVER keep a v6 capture alive when health fails!
	socksLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer socksLn.Close()
	go func() {
		for {
			c, err := socksLn.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				var buf [64]byte
				_, _ = conn.Read(buf[:])
				_, _ = conn.Write([]byte{0x05, 0x02})
				_, _ = conn.Read(buf[:])
				_, _ = conn.Write([]byte{0x01, 0x00})
			}(c)
		}
	}()
	socksPort := socksLn.Addr().(*net.TCPAddr).Port

	var mu sync.Mutex
	payload := CoreHealthPayload{
		OK:           true,
		App:          "mimox-core",
		Running:      true,
		InstanceID:   "inst-v6-1",
		DeploymentID: "dep-v6-1",
		LeaseID:      "lease-v6-1",
		ConfigHash:   "sha256-v6",
	}
	secret := "v6-secret-token"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+secret {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		mu.Lock()
		p := payload
		mu.Unlock()
		_ = json.NewEncoder(w).Encode(p)
	}))
	healthAddr := strings.TrimPrefix(srv.URL, "http://")

	baseReq := okReq()
	baseReq.CorePort = socksPort
	validV6 := Request{
		Cmd:             "start",
		ProtocolVersion: 6,
		Tun:             &baseReq,
		Owner:           "user-v6",
		LeaseID:         "lease-v6-1",
		DeploymentID:    "dep-v6-1",
		Generation:      1,
		HealthAddr:      healthAddr,
		HealthSecret:    secret,
		CoreInstanceID:  "inst-v6-1",
		ConfigHash:      "sha256-v6",
		LeaseTTLSec:     60,
	}

	// 1. v6 protocol missing ANY required auth health field MUST be rejected (no silent downgrade!).
	hNeg := &Handler{Engine: &fakeEngine{}, WatchdogInterval: 25 * time.Millisecond}
	for name, mutate := range map[string]func(*Request){
		"missing_health_addr":   func(r *Request) { r.HealthAddr = "" },
		"missing_health_secret": func(r *Request) { r.HealthSecret = "" },
		"missing_instance_id":   func(r *Request) { r.CoreInstanceID = "" },
		"missing_deployment_id": func(r *Request) { r.DeploymentID = "" },
		"missing_config_hash":   func(r *Request) { r.ConfigHash = "" },
	} {
		bad := validV6
		mutate(&bad)
		if res := hNeg.Handle(bad); res.OK {
			t.Fatalf("v6 %s MUST be rejected without silent downgrade: %+v", name, res)
		}
	}

	// 2. Explicit v5 legacy protocol reports AuthMode="legacy_v5_socks5" vs v6 "authenticated_health".
	hV5 := &Handler{Engine: &fakeEngine{}, WatchdogInterval: time.Hour}
	rV5 := hV5.Handle(Request{Cmd: "start", ProtocolVersion: 5, Tun: &baseReq})
	if !rV5.OK || rV5.AuthMode != "legacy_v5_socks5" {
		t.Fatalf("v5 negotiation should report legacy_v5_socks5: %+v", rV5)
	}
	hV5.Handle(Request{Cmd: "stop"})

	// 3. v6 authenticated start reports AuthMode="authenticated_health" and passes while healthy.
	hV6 := &Handler{Engine: &fakeEngine{}, WatchdogInterval: 25 * time.Millisecond}
	rV6 := hV6.Handle(validV6)
	if !rV6.OK || rV6.AuthMode != "authenticated_health" {
		t.Fatalf("v6 start failed or wrong auth mode: %+v", rV6)
	}
	time.Sleep(120 * time.Millisecond)
	if st := hV6.Handle(Request{Cmd: "status"}); !st.Running {
		t.Fatalf("healthy v6 core unexpectedly stopped: %+v", st)
	}

	waitStopped := func(t *testing.T, h *Handler, substr string) {
		t.Helper()
		deadline := time.Now().Add(3 * time.Second)
		for time.Now().Before(deadline) {
			st := h.Handle(Request{Cmd: "status"})
			if !st.Running {
				if !strings.Contains(st.Stopped, substr) {
					t.Fatalf("expected stopped containing %q, got %q", substr, st.Stopped)
				}
				return
			}
			time.Sleep(20 * time.Millisecond)
		}
		t.Fatalf("watchdog failed to stop TUN (expected %q)", substr)
	}

	// 4. Core restarts (InstanceID changes) while SOCKS5 stays open -> MUST stop!
	mu.Lock()
	payload.InstanceID = "inst-v6-restarted-2"
	mu.Unlock()
	waitStopped(t, hV6, "core instance mismatch")

	// 5. LeaseID mismatch on /health while SOCKS5 stays open -> MUST stop!
	mu.Lock()
	payload.InstanceID = "inst-v6-1"
	payload.LeaseID = "lease-other"
	mu.Unlock()
	hLease := &Handler{Engine: &fakeEngine{}, WatchdogInterval: 25 * time.Millisecond}
	hLease.Handle(validV6)
	waitStopped(t, hLease, "session lease mismatch")

	// 6. Health endpoint unexpectedly closes while SOCKS5 stays open -> MUST stop (never downgrade to SOCKS5)!
	mu.Lock()
	payload.LeaseID = "lease-v6-1"
	mu.Unlock()
	hClose := &Handler{Engine: &fakeEngine{}, WatchdogInterval: 25 * time.Millisecond}
	if r := hClose.Handle(validV6); !r.OK {
		t.Fatalf("start failed: %+v", r)
	}
	srv.Close()
	waitStopped(t, hClose, "core health unreachable")
}

// Scenario B (Third Stage): Windows Core crash -> Watchdog detects crash, cleans up
// TUN & process filter rules, and NEVER kills or interferes with another session's instance.
func TestScenarioB_WindowsCoreCrashWatchdogCleanup(t *testing.T) {
	healthA := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer sec-A" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		_ = json.NewEncoder(w).Encode(CoreHealthPayload{
			OK:           true,
			App:          "mimox-core",
			Running:      true,
			InstanceID:   "inst-A",
			DeploymentID: "dep-A",
			LeaseID:      "lease-A",
			ConfigHash:   "hash-A",
		})
	}))
	healthB := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer sec-B" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		_ = json.NewEncoder(w).Encode(CoreHealthPayload{
			OK:           true,
			App:          "mimox-core",
			Running:      true,
			InstanceID:   "inst-B",
			DeploymentID: "dep-B",
			LeaseID:      "lease-B",
			ConfigHash:   "hash-B",
		})
	}))
	defer healthB.Close()

	engA := &fakeEngine{}
	engB := &fakeEngine{}
	hA := &Handler{Engine: engA, Dial: func(int) error { return nil }, WatchdogInterval: 25 * time.Millisecond}
	hB := &Handler{Engine: engB, Dial: func(int) error { return nil }, WatchdogInterval: 25 * time.Millisecond}

	reqA := okReq()
	reqB := okReq()
	resA := hA.Handle(Request{
		Cmd:             "start",
		ProtocolVersion: 6,
		Tun:             &reqA,
		Owner:           "userA",
		LeaseID:         "lease-A",
		DeploymentID:    "dep-A",
		Generation:      1,
		HealthAddr:      strings.TrimPrefix(healthA.URL, "http://"),
		HealthSecret:    "sec-A",
		CoreInstanceID:  "inst-A",
		ConfigHash:      "hash-A",
		LeaseTTLSec:     60,
	})
	resB := hB.Handle(Request{
		Cmd:             "start",
		ProtocolVersion: 6,
		Tun:             &reqB,
		Owner:           "userB",
		LeaseID:         "lease-B",
		DeploymentID:    "dep-B",
		Generation:      1,
		HealthAddr:      strings.TrimPrefix(healthB.URL, "http://"),
		HealthSecret:    "sec-B",
		CoreInstanceID:  "inst-B",
		ConfigHash:      "hash-B",
		LeaseTTLSec:     60,
	})
	if !resA.OK || !resA.Running || resA.RulesHash == "" || !resB.OK || !resB.Running {
		t.Fatalf("start failed: A=%+v B=%+v", resA, resB)
	}

	// Simulate Core A abnormal crash (health endpoint vanishes).
	healthA.Close()

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		stA := hA.Handle(Request{Cmd: "status"})
		if !stA.Running {
			// Core A's TUN, rules, and lease MUST be cleaned up.
			if stA.Rules != 0 || stA.RulesHash != "" || stA.LeaseID != "" || engA.stop != 1 {
				t.Fatalf("Core A cleanup incomplete: status=%+v engA=%+v", stA, engA)
			}
			// Core B MUST remain completely untouched and running!
			stB := hB.Handle(Request{Cmd: "status"})
			if !stB.Running || stB.LeaseID != "lease-B" || engB.stop != 0 {
				t.Fatalf("Core B was unexpectedly affected by Core A crash: status=%+v engB=%+v", stB, engB)
			}
			hB.Handle(Request{Cmd: "stop", Owner: "userB", LeaseID: "lease-B", Generation: 1})
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatal("Watchdog failed to clean up TUN after Core A crashed")
}

// F4-05: Strict v6 first-start lease requirements, non-empty watchdog LeaseID
// enforcement, stale generation renew rejection, and expired lease status fencing.
func TestF4_05_StrictV6LeaseAndWatchdog(t *testing.T) {
	var payloadMu sync.Mutex
	payload := CoreHealthPayload{
		OK:           true,
		App:          "mimox-core",
		Running:      true,
		InstanceID:   "inst-f405",
		DeploymentID: "dep-f405",
		LeaseID:      "lease-f405",
		ConfigHash:   "hash-f405",
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer sec-f405" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		payloadMu.Lock()
		p := payload
		payloadMu.Unlock()
		_ = json.NewEncoder(w).Encode(p)
	}))
	defer srv.Close()
	healthAddr := strings.TrimPrefix(srv.URL, "http://")

	var clkMu sync.Mutex
	curTime := time.Date(2026, 12, 2, 10, 0, 0, 0, time.UTC)
	now := func() time.Time {
		clkMu.Lock()
		defer clkMu.Unlock()
		return curTime
	}
	advance := func(d time.Duration) {
		clkMu.Lock()
		curTime = curTime.Add(d)
		clkMu.Unlock()
	}

	req := okReq()
	valid := Request{
		Cmd:             "start",
		ProtocolVersion: 6,
		Tun:             &req,
		Owner:           "user-f405",
		LeaseID:         "lease-f405",
		DeploymentID:    "dep-f405",
		Generation:      3,
		HealthAddr:      healthAddr,
		HealthSecret:    "sec-f405",
		CoreInstanceID:  "inst-f405",
		ConfigHash:      "hash-f405",
		LeaseTTLSec:     60,
	}

	// F4-05-B, C, D + TTL bounds: first v6 start missing ANY lease field MUST fail!
	hNeg := &Handler{Engine: &fakeEngine{}, WatchdogInterval: time.Hour, Now: now}
	for name, mutate := range map[string]func(*Request){
		"missing_owner":      func(r *Request) { r.Owner = "" },
		"missing_lease_id":   func(r *Request) { r.LeaseID = "" },
		"missing_generation": func(r *Request) { r.Generation = 0 },
		"zero_lease_ttl":     func(r *Request) { r.LeaseTTLSec = 0 },
		"too_small_ttl":      func(r *Request) { r.LeaseTTLSec = 2 },
		"too_large_ttl":      func(r *Request) { r.LeaseTTLSec = 999 },
	} {
		bad := valid
		mutate(&bad)
		if res := hNeg.Handle(bad); res.OK || res.Running {
			t.Fatalf("F4-05 v6 first start %s MUST be rejected: %+v", name, res)
		}
	}

	// F4-05-E: Target LeaseID non-empty, health payload LeaseID EMPTY -> Watchdog MUST reject!
	payloadMu.Lock()
	payload.LeaseID = ""
	payloadMu.Unlock()
	if err := VerifyCoreHealth(WatchdogTarget{
		HealthAddr:           healthAddr,
		HealthSecret:         "sec-f405",
		ExpectedInstanceID:   "inst-f405",
		ExpectedDeploymentID: "dep-f405",
		ExpectedConfigHash:   "hash-f405",
		LeaseID:              "lease-f405",
		RequireAuthHealth:    true,
	}); err == nil || !strings.Contains(err.Error(), "session lease mismatch") {
		t.Fatalf("F4-05-E: empty payload LeaseID MUST be rejected by VerifyCoreHealth, got err=%v", err)
	}
	payloadMu.Lock()
	payload.LeaseID = "lease-f405"
	payloadMu.Unlock()

	// Valid v6 start succeeds
	h := &Handler{Engine: &fakeEngine{}, WatchdogInterval: time.Hour, Now: now}
	if res := h.Handle(valid); !res.OK || !res.Running || res.Generation != 3 {
		t.Fatalf("valid v6 start failed: %+v", res)
	}

	// F4-05-F: Stale generation renew MUST be rejected!
	if res := h.Handle(Request{
		Cmd:            "renew",
		Owner:          "user-f405",
		LeaseID:        "lease-f405",
		DeploymentID:   "dep-f405",
		CoreInstanceID: "inst-f405",
		Generation:     2,
		LeaseTTLSec:    60,
	}); res.OK || !strings.Contains(res.Error, "stale generation") {
		t.Fatalf("F4-05-F: stale generation renew MUST be rejected: %+v", res)
	}

	// Empty deployment_id or out-of-range TTL on v6 renew MUST be rejected!
	if res := h.Handle(Request{
		Cmd:            "renew",
		Owner:          "user-f405",
		LeaseID:        "lease-f405",
		DeploymentID:   "",
		CoreInstanceID: "inst-f405",
		Generation:     3,
		LeaseTTLSec:    60,
	}); res.OK {
		t.Fatalf("v6 renew with empty deployment_id MUST be rejected: %+v", res)
	}

	// F4-05-G: Once lease expires, status MUST NOT keep reporting Active/Running!
	advance(65 * time.Second)
	st := h.Handle(Request{Cmd: "status"})
	if st.Running || !strings.Contains(st.Stopped, "lease expired") {
		t.Fatalf("F4-05-G: expired lease status MUST stop and report lease expired: %+v", st)
	}
}
