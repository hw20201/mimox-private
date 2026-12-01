package svc

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"slices"
	"sync"
	"time"
)

// Request is one command on the pipe (one JSON line). The command set is a
// whitelist: hello, status, conns, start, rules, stop (TUN, M5); proxify,
// proxify_stop (process proxy without TUN, M6a).
type Request struct {
	Cmd   string      `json:"cmd"`
	Tun   *TunRequest `json:"tun,omitempty"`
	Rules []Rule      `json:"rules,omitempty"`
	// M4 / R7: optional session lease & ownership arbitration fields (backward
	// compatible with v5 clients that omit them).
	Owner        string `json:"owner,omitempty"`
	LeaseID      string `json:"lease_id,omitempty"`
	DeploymentID string `json:"deployment_id,omitempty"`
	Force        bool   `json:"force,omitempty"`
}

// Response is one JSON line back.
type Response struct {
	OK      bool   `json:"ok"`
	Error   string `json:"error,omitempty"`
	Running bool   `json:"running"`
	Rules   int    `json:"rules"`
	// Why the TUN stopped by itself, if it did (core gone).
	Stopped string `json:"stopped,omitempty"`
	Version string `json:"version,omitempty"`
	// Build is the app version this service binary was built from (set via ldflags).
	Build string `json:"build,omitempty"`
	// Process proxy (M6a): running, and its counters (§6.5.9).
	Proxify bool             `json:"proxify,omitempty"`
	Stats   map[string]int64 `json:"stats,omitempty"`
	// The TUN runs as the process proxy (TunRequest.Only).
	Only bool `json:"only,omitempty"`
	// Conns: the TUN's connections with their programs ("conns").
	Conns []Conn `json:"conns,omitempty"`
	// Engine of the running process proxy ("ndis").
	Engine string `json:"engine,omitempty"`
	// Ndis: the Windows Packet Filter driver answers (status; version 4).
	Ndis bool `json:"ndis,omitempty"`
	// M4 / R7: confirmed lease, owner, deployment, and negotiated capabilities.
	Owner        string   `json:"owner,omitempty"`
	LeaseID      string   `json:"lease_id,omitempty"`
	DeploymentID string   `json:"deployment_id,omitempty"`
	Capabilities []string `json:"capabilities,omitempty"`
}

// Proxifier runs the process proxy without TUN (M6a, core/proxifier on
// Windows). Same parameters as the TUN: the user core's socks listeners and
// the per-program rules.
type Proxifier interface {
	Start(r TunRequest) error
	SetRules(rules []Rule)
	Stop()
	Stats() map[string]int64
}

// ConnLister: a Proxifier that can list the flows it took over.
type ConnLister interface{ Conns() []Conn }

// Engine runs a config. The real one is core/engine with TUN allowed.
type Engine interface {
	Start(cfg []byte) error
	Reload(cfg []byte) error
	Stop()
}

// Version of the pipe protocol (6 adds hello capability negotiation, session
// leases, deployment binding, and cross-user conflict arbitration while staying
// backward-compatible with v5 clients).
const Version = "6"

// ServiceCapabilities advertised by v6+ services in hello/status responses.
var ServiceCapabilities = []string{"lease", "conflict_arbitration", "mode_exclusion"}

// BuildVersion is the MimoX release version this service binary was built with
// (injected via -ldflags "-X github.com/seweratian/mimox/core/svc.BuildVersion=…").
var BuildVersion = ""

// Handler holds the service state.
type Handler struct {
	Engine Engine
	// Proxy is nil where the process proxy is not available.
	Proxy Proxifier
	// Dial checks that the user core still listens (watchdog). Tests
	// replace it.
	Dial func(port int) error
	// Snapshot lists running processes for rules with Children (nil: not
	// available, those rules match only the program itself).
	Snapshot func() ([]Proc, error)
	// ChildEvery: how often the process list is read (default 700 ms).
	ChildEvery time.Duration
	// Conns lists the TUN's connections (nil: none to show).
	Conns func() []Conn
	// NdisReady says whether the Windows Packet Filter driver is installed
	// and answers (nil: never).
	NdisReady func() bool

	kids         *childWatcher
	mu           sync.Mutex
	req          *TunRequest
	preq         *TunRequest // running process proxy
	owner        string
	leaseID      string
	deploymentID string
	stopped      string
	stopDog      chan struct{}
}

func defaultDial(port int) error {
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 2*time.Second)
	if err == nil {
		c.Close()
	}
	return err
}

// checkLease enforces R7 ownership & lease arbitration:
// - Another logged-in user (different Owner) cannot silently steal or stop an active capture.
// - A stale lease (non-empty LeaseID != active lease) cannot stop or mutate a newer session's capture.
func (h *Handler) checkLease(r Request, allowRenewSameOwner bool) error {
	active := h.req != nil || h.preq != nil
	if !active || r.Force {
		return nil
	}
	if h.owner != "" && r.Owner != "" && r.Owner != h.owner {
		return fmt.Errorf("capture conflict: owned by another user session (%s)", h.owner)
	}
	if h.owner != "" && r.Owner == "" && !allowRenewSameOwner {
		return errors.New("capture conflict: active capture is owned by a leased session")
	}
	if h.leaseID != "" && r.LeaseID != "" && r.LeaseID != h.leaseID {
		if allowRenewSameOwner && h.owner != "" && r.Owner == h.owner {
			return nil
		}
		return fmt.Errorf("stale lease: active capture belongs to lease %s", h.leaseID)
	}
	return nil
}

// Handle runs one command.
func (h *Handler) Handle(r Request) Response {
	h.mu.Lock()
	defer h.mu.Unlock()
	resp := func(err error) Response {
		out := Response{
			OK:           err == nil,
			Running:      h.req != nil,
			Stopped:      h.stopped,
			Version:      Version,
			Build:        BuildVersion,
			Proxify:      h.preq != nil,
			Owner:        h.owner,
			LeaseID:      h.leaseID,
			DeploymentID: h.deploymentID,
		}
		if h.req != nil {
			out.Rules = len(h.req.Rules)
			out.Only = h.req.Only
		}
		if h.preq != nil {
			out.Rules = len(h.preq.Rules)
			out.Stats = h.Proxy.Stats()
			out.Engine = h.preq.Engine
			if out.Engine == "" {
				out.Engine = "ndis"
			}
		}
		if r.Cmd == "status" || r.Cmd == "hello" {
			out.Capabilities = slices.Clone(ServiceCapabilities)
			if h.NdisReady != nil {
				out.Ndis = h.NdisReady()
			}
		}
		if err != nil {
			out.Error = err.Error()
		}
		return out
	}
	switch r.Cmd {
	case "hello", "status":
		return resp(nil)
	case "conns":
		out := resp(nil)
		if h.req != nil && h.Conns != nil {
			out.Conns = h.Conns()
		}
		// The process proxy's flows, with their programs (review 0.7.5 #10).
		if c, ok := h.Proxy.(ConnLister); ok && h.preq != nil {
			out.Conns = c.Conns()
		}
		return out
	case "start":
		if r.Tun == nil {
			return resp(errors.New("start: no tun"))
		}
		if err := h.checkLease(r, true); err != nil {
			return resp(err)
		}
		if h.preq != nil {
			return resp(errors.New("start: the process proxy is running (stop it first)"))
		}
		cfg, err := BuildTunConfig(*r.Tun)
		if err != nil {
			return resp(err)
		}
		if h.req != nil {
			err = h.Engine.Reload(cfg)
		} else {
			err = h.Engine.Start(cfg)
		}
		if err != nil {
			return resp(err)
		}
		t := *r.Tun
		h.req = &t
		h.owner = r.Owner
		h.leaseID = r.LeaseID
		h.deploymentID = r.DeploymentID
		h.stopped = ""
		h.watch(t.CorePort)
		h.watchChildren()
		return resp(nil)
	case "rules":
		if h.req == nil {
			return resp(errors.New("rules: tun is not running"))
		}
		if err := h.checkLease(r, false); err != nil {
			return resp(err)
		}
		next := *h.req
		next.Rules = r.Rules
		cfg, err := BuildTunConfig(next)
		if err != nil {
			return resp(err)
		}
		if err := h.Engine.Reload(cfg); err != nil {
			return resp(err)
		}
		h.req = &next
		h.watchChildren()
		return resp(nil)
	case "stop":
		if err := h.checkLease(r, false); err != nil {
			return resp(err)
		}
		h.stopLocked("")
		return resp(nil)
	case "proxify":
		if h.Proxy == nil {
			return resp(errors.New("proxify: not available here"))
		}
		if err := h.checkLease(r, true); err != nil {
			return resp(err)
		}
		if h.req != nil {
			return resp(errors.New("proxify: the TUN is running (the process proxy is for when it is off)"))
		}
		if r.Tun == nil {
			return resp(errors.New("proxify: no parameters"))
		}
		if err := r.Tun.Validate(); err != nil {
			return resp(err)
		}
		t := *r.Tun
		same := h.preq != nil && h.preq.CorePort == t.CorePort && h.preq.User == t.User && h.preq.Pass == t.Pass && h.preq.Engine == t.Engine
		switch {
		case same:
			h.Proxy.SetRules(t.Rules)
		default:
			if h.preq != nil {
				h.stopLocked("")
			}
			if err := h.Proxy.Start(t); err != nil {
				return resp(err)
			}
		}
		h.preq = &t
		h.owner = r.Owner
		h.leaseID = r.LeaseID
		h.deploymentID = r.DeploymentID
		h.stopped = ""
		h.watch(t.CorePort)
		h.watchChildren()
		return resp(nil)
	case "proxify_stop":
		if err := h.checkLease(r, false); err != nil {
			return resp(err)
		}
		h.stopLocked("")
		return resp(nil)
	}
	return resp(fmt.Errorf("unknown command %q", r.Cmd))
}

func (h *Handler) stopLocked(why string) {
	h.kids.Stop()
	h.kids = nil
	if h.stopDog != nil {
		close(h.stopDog)
		h.stopDog = nil
	}
	if h.req != nil {
		h.Engine.Stop()
	}
	if h.preq != nil {
		h.Proxy.Stop()
	}
	h.req = nil
	h.preq = nil
	h.owner = ""
	h.leaseID = ""
	h.deploymentID = ""
	h.stopped = why
}

// watchChildren follows the programs that rules with Children start
// (SPEC §6.5.4): when they change, the TUN config is rebuilt with their
// paths after the rule (a reload keeps the TUN and its connections).
func (h *Handler) watchChildren() {
	h.kids.Stop()
	h.kids = nil
	req, proxify := h.req, false
	if req == nil && h.preq != nil {
		// The process proxy: the children become path rules of their own.
		req, proxify = h.preq, true
	}
	if req == nil || h.Snapshot == nil || !slices.ContainsFunc(req.Rules, func(r Rule) bool { return r.Children }) {
		return
	}
	every := h.ChildEvery
	if every <= 0 {
		every = 700 * time.Millisecond
	}
	h.kids = startChildWatcher(h.Snapshot, slices.Clone(req.Rules), every, func(kids map[int][]string) {
		h.mu.Lock()
		defer h.mu.Unlock()
		if proxify {
			if h.preq != req {
				return
			}
			h.Proxy.SetRules(WithKids(req.Rules, kids))
			return
		}
		if h.req != req {
			return // stopped or replaced meanwhile
		}
		next := *req
		next.Rules = slices.Clone(req.Rules)
		for i := range next.Rules {
			next.Rules[i].Kids = kids[i]
		}
		if cfg, err := BuildTunConfig(next); err == nil {
			h.Engine.Reload(cfg)
		}
	})
}

// WithKids lists the rules with each one's child programs right after it,
// as path rules going the same way (the process proxy has no config to
// reload).
func WithKids(rules []Rule, kids map[int][]string) []Rule {
	out := make([]Rule, 0, len(rules))
	for i, r := range rules {
		out = append(out, r)
		for _, k := range kids[i] {
			out = append(out, Rule{Kind: "path", Pattern: k, Action: r.Action, Port: r.Port})
		}
	}
	return out
}

// watch stops the TUN when the user core has not answered for a while:
// without the core every program would lose the network, so the machine
// falls back to its normal routing instead (fail open; SPEC §6.5.5 table).
func (h *Handler) watch(port int) {
	if h.stopDog != nil {
		close(h.stopDog)
	}
	done := make(chan struct{})
	h.stopDog = done
	dial := h.Dial
	if dial == nil {
		dial = defaultDial
	}
	go func() {
		misses := 0
		t := time.NewTicker(2 * time.Second)
		defer t.Stop()
		for {
			select {
			case <-done:
				return
			case <-t.C:
			}
			if dial(port) == nil {
				misses = 0
				continue
			}
			misses++
			if misses >= 4 {
				h.mu.Lock()
				if h.stopDog == done {
					h.stopLocked(fmt.Sprintf("core on 127.0.0.1:%d stopped answering", port))
				}
				h.mu.Unlock()
				return
			}
		}
	}()
}

// Serve answers one command per connection on l until l is closed.
func (h *Handler) Serve(l net.Listener) error {
	for {
		c, err := l.Accept()
		if err != nil {
			return err
		}
		go h.serveConn(c)
	}
}

func (h *Handler) serveConn(c net.Conn) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(30 * time.Second))
	line, err := bufio.NewReader(io.LimitReader(c, (1<<20)+1)).ReadBytes('\n')
	if err != nil && len(line) == 0 {
		return
	}
	var r Request
	var resp Response
	if len(line) > 1<<20 {
		resp = Response{Error: "request too large"}
	} else if err := json.Unmarshal(line, &r); err != nil {
		resp = Response{Error: "bad request: " + err.Error()}
	} else {
		resp = h.Handle(r)
	}
	b, _ := json.Marshal(resp)
	c.Write(append(b, '\n'))
}

// Call sends one command over conn and reads the reply (the client side).
func Call(conn net.Conn, r Request) (Response, error) {
	defer conn.Close()
	conn.SetDeadline(time.Now().Add(30 * time.Second))
	b, _ := json.Marshal(r)
	if _, err := conn.Write(append(b, '\n')); err != nil {
		return Response{}, err
	}
	line, err := bufio.NewReader(conn).ReadBytes('\n')
	if err != nil && len(line) == 0 {
		return Response{}, err
	}
	var out Response
	if err := json.Unmarshal(line, &out); err != nil {
		return Response{}, err
	}
	return out, nil
}
