package svc

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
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
	Generation   int    `json:"generation,omitempty"`
	Force        bool   `json:"force,omitempty"`
	// P1-05 / AUD-06: authenticated watchdog identity, config digest, lease TTL, and protocol version.
	ProtocolVersion int    `json:"protocol_version,omitempty"`
	HealthAddr      string `json:"health_addr,omitempty"`
	HealthSecret    string `json:"health_secret,omitempty"`
	CoreInstanceID  string `json:"core_instance_id,omitempty"`
	ConfigHash      string `json:"config_hash,omitempty"`
	LeaseTTLSec     int    `json:"lease_ttl_sec,omitempty"`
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
	// AUD-01 / AUD-05: strict recovery evidence (rules digest, TUN stack/IPv6, core identity, generation).
	RulesHash      string `json:"rules_hash,omitempty"`
	Stack          string `json:"stack,omitempty"`
	IPv6           bool   `json:"ipv6,omitempty"`
	CoreInstanceID string `json:"core_instance_id,omitempty"`
	ConfigHash     string `json:"config_hash,omitempty"`
	Generation     int    `json:"generation,omitempty"`
	// AUD-06: explicit watchdog verification mode ("authenticated_health" | "legacy_v5_socks5").
	AuthMode string `json:"auth_mode,omitempty"`
}

// HashRules computes a deterministic SHA-256 hex digest of configured process
// filter rules (excluding dynamic runtime child paths) so Dart startup
// reconciliation can verify exact rule content, not just rule count (AUD-01).
func HashRules(rules []Rule) string {
	if len(rules) == 0 {
		return ""
	}
	type canonicalRule struct {
		Kind     string `json:"kind"`
		Pattern  string `json:"pattern"`
		Action   string `json:"action"`
		Port     int    `json:"port,omitempty"`
		Children bool   `json:"children,omitempty"`
	}
	canonical := make([]canonicalRule, len(rules))
	for i, r := range rules {
		canonical[i] = canonicalRule{
			Kind:     r.Kind,
			Pattern:  r.Pattern,
			Action:   r.Action,
			Port:     r.Port,
			Children: r.Children,
		}
	}
	b, _ := json.Marshal(canonical)
	sum := sha256.Sum256(b)
	return hex.EncodeToString(sum[:])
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
var ServiceCapabilities = []string{"lease", "conflict_arbitration", "mode_exclusion", "authenticated_watchdog", "lease_expiry"}

// WatchdogTarget captures the authenticated identity and deployment lease
// verified on every watchdog probe (P1-05).
type WatchdogTarget struct {
	CorePort             int
	SocksUser            string
	SocksPass            string
	HealthAddr           string
	HealthSecret         string
	ExpectedInstanceID   string
	ExpectedDeploymentID string
	ExpectedConfigHash   string
	LeaseID              string
	LeaseExpiresAt       time.Time
	RequireAuthHealth    bool
}

// CoreHealthPayload is the authenticated JSON response expected from the core's
// loopback `/health` endpoint (P1-05 / AUD-06).
type CoreHealthPayload struct {
	OK           bool   `json:"ok"`
	App          string `json:"app"`
	Running      bool   `json:"running"`
	InstanceID   string `json:"instance_id"`
	DeploymentID string `json:"deployment_id"`
	LeaseID      string `json:"lease_id,omitempty"`
	ConfigHash   string `json:"config_hash"`
	PID          int    `json:"pid,omitempty"`
	Error        string `json:"error,omitempty"`
}

// ErrLeaseExpired indicates the deployment lease was not renewed before expiry.
var ErrLeaseExpired = errors.New("deployment lease expired")

// BuildVersion is the MimoX release version this service binary was built with
// (injected via -ldflags "-X github.com/seweratian/mimox/core/svc.BuildVersion=…").
var BuildVersion = ""

// Handler holds the service state.
type Handler struct {
	Engine Engine
	// Proxy is nil where the process proxy is not available.
	Proxy Proxifier
	// Dial checks that the user core still listens (legacy fallback watchdog).
	// Tests may replace it.
	Dial func(port int) error
	// HealthCheck verifies authenticated core identity, deployment ID, config
	// digest, and health status (P1-05). Defaults to defaultWatchdogProbe.
	HealthCheck func(target WatchdogTarget) error
	// WatchdogInterval overrides the default 2s watchdog tick (for tests).
	WatchdogInterval time.Duration
	// Now overrides time.Now (for deterministic lease-expiry tests).
	Now func() time.Time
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

	kids           *childWatcher
	mu             sync.Mutex
	req            *TunRequest
	preq           *TunRequest // running process proxy
	owner          string
	leaseID        string
	deploymentID   string
	generation     int
	healthAddr        string
	healthSecret      string
	coreInstanceID    string
	configHash        string
	requireAuthHealth bool
	leaseExpiresAt    time.Time
	stopped        string
	stopDog        chan struct{}
}

func (h *Handler) now() time.Time {
	if h.Now != nil {
		return h.Now()
	}
	return time.Now()
}

func isLoopbackAddr(addr string) bool {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return false
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

// verifySocks5Auth performs a real RFC 1928 / RFC 1929 SOCKS5 username/password
// handshake against 127.0.0.1:<port> so an unrelated TCP service on that port
// cannot impersonate the user's MimoX core (P1-05).
func verifySocks5Auth(port int, user, pass string) error {
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 2*time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(2 * time.Second))
	if user == "" || pass == "" {
		return nil
	}
	// Offer username/password authentication (0x02).
	if _, err := c.Write([]byte{0x05, 0x01, 0x02}); err != nil {
		return fmt.Errorf("socks5 greeting write: %w", err)
	}
	var methodResp [2]byte
	if _, err := io.ReadFull(c, methodResp[:]); err != nil {
		return fmt.Errorf("socks5 greeting read: %w", err)
	}
	if methodResp[0] != 0x05 || methodResp[1] != 0x02 {
		return fmt.Errorf("socks5 auth method rejected: %x", methodResp)
	}
	if len(user) > 255 || len(pass) > 255 {
		return errors.New("socks5 credentials too long")
	}
	authReq := make([]byte, 0, 3+len(user)+len(pass))
	authReq = append(authReq, 0x01, byte(len(user)))
	authReq = append(authReq, user...)
	authReq = append(authReq, byte(len(pass)))
	authReq = append(authReq, pass...)
	if _, err := c.Write(authReq); err != nil {
		return fmt.Errorf("socks5 auth write: %w", err)
	}
	var authResp [2]byte
	if _, err := io.ReadFull(c, authResp[:]); err != nil {
		return fmt.Errorf("socks5 auth read: %w", err)
	}
	if authResp[0] != 0x01 || authResp[1] != 0x00 {
		return errors.New("socks5 authentication failed: wrong core instance")
	}
	return nil
}

// VerifyCoreHealth performs authenticated HTTP health & identity verification
// against the user core's loopback `/health` endpoint (P1-05 / AUD-06).
func VerifyCoreHealth(target WatchdogTarget) error {
	if target.HealthAddr == "" {
		return errors.New("authenticated health_addr is missing")
	}
	if target.HealthSecret == "" {
		return errors.New("authenticated health_secret is missing")
	}
	if !isLoopbackAddr(target.HealthAddr) {
		return fmt.Errorf("health_addr %q is not loopback", target.HealthAddr)
	}
	client := &http.Client{Timeout: 2 * time.Second}
	req, err := http.NewRequest(http.MethodGet, "http://"+target.HealthAddr+"/health", nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+target.HealthSecret)
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("core health unreachable: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		return fmt.Errorf("core health authentication failed (HTTP %d)", resp.StatusCode)
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("core health unhealthy (HTTP %d)", resp.StatusCode)
	}
	var payload CoreHealthPayload
	if err := json.NewDecoder(io.LimitReader(resp.Body, 16*1024)).Decode(&payload); err != nil {
		return fmt.Errorf("invalid core health payload: %w", err)
	}
	if payload.App != "mimox-core" {
		return fmt.Errorf("unexpected service on health endpoint: %q", payload.App)
	}
	if !payload.OK || !payload.Running {
		if payload.Error != "" {
			return fmt.Errorf("core unhealthy: %s", payload.Error)
		}
		return errors.New("core reported unhealthy or not running")
	}
	if target.ExpectedInstanceID != "" && payload.InstanceID != target.ExpectedInstanceID {
		return fmt.Errorf("core instance mismatch: expected %s, got %s", target.ExpectedInstanceID, payload.InstanceID)
	}
	if target.ExpectedDeploymentID != "" && payload.DeploymentID != target.ExpectedDeploymentID {
		return fmt.Errorf("core deployment mismatch: expected %s, got %s", target.ExpectedDeploymentID, payload.DeploymentID)
	}
	if target.ExpectedConfigHash != "" && payload.ConfigHash != target.ExpectedConfigHash {
		return fmt.Errorf("core config digest mismatch: expected %s, got %s", target.ExpectedConfigHash, payload.ConfigHash)
	}
	if target.LeaseID != "" && payload.LeaseID != target.LeaseID {
		return fmt.Errorf("core session lease mismatch: expected %s, got %q", target.LeaseID, payload.LeaseID)
	}
	return nil
}

const (
	// MinLeaseTTLSec and MaxLeaseTTLSec bound v6 deployment lease lifetimes (F4-05).
	MinLeaseTTLSec = 5
	MaxLeaseTTLSec = 300
)

// validateAuthHealthRequirement enforces AUD-06 & F4-05: v6 protocol deployments
// MUST provide complete authenticated health AND lease identity parameters on
// first start (never silently downgrading to SOCKS5-only or unleased capture).
func validateAuthHealthRequirement(cmd string, r Request) (bool, error) {
	if r.ProtocolVersion >= 6 {
		if r.HealthAddr == "" || !isLoopbackAddr(r.HealthAddr) {
			return false, fmt.Errorf("%s: v6 protocol requires loopback health_addr (no silent downgrade)", cmd)
		}
		if r.HealthSecret == "" {
			return false, fmt.Errorf("%s: v6 protocol requires health_secret (no silent downgrade)", cmd)
		}
		if r.CoreInstanceID == "" {
			return false, fmt.Errorf("%s: v6 protocol requires core_instance_id", cmd)
		}
		if r.DeploymentID == "" {
			return false, fmt.Errorf("%s: v6 protocol requires deployment_id", cmd)
		}
		if r.ConfigHash == "" {
			return false, fmt.Errorf("%s: v6 protocol requires config_hash", cmd)
		}
		if r.Owner == "" {
			return false, fmt.Errorf("%s: v6 protocol requires owner", cmd)
		}
		if r.LeaseID == "" {
			return false, fmt.Errorf("%s: v6 protocol requires lease_id", cmd)
		}
		if r.Generation <= 0 {
			return false, fmt.Errorf("%s: v6 protocol requires generation > 0", cmd)
		}
		if r.LeaseTTLSec < MinLeaseTTLSec || r.LeaseTTLSec > MaxLeaseTTLSec {
			return false, fmt.Errorf("%s: v6 protocol requires lease_ttl_sec in [%d, %d] (got %d)", cmd, MinLeaseTTLSec, MaxLeaseTTLSec, r.LeaseTTLSec)
		}
		return true, nil
	}
	if r.HealthAddr != "" {
		if !isLoopbackAddr(r.HealthAddr) {
			return false, fmt.Errorf("%s: health_addr %q must be loopback", cmd, r.HealthAddr)
		}
		if r.HealthSecret == "" {
			return false, fmt.Errorf("%s: health_secret is required when health_addr is set", cmd)
		}
		return true, nil
	}
	return false, nil
}

func defaultDial(port int) error {
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 2*time.Second)
	if err == nil {
		c.Close()
	}
	return err
}

// checkLease enforces AUD-05 strict session lease ownership & generation fencing:
// - Owner (user/security principal) and LeaseID (specific session) are strictly distinct.
// - Empty Owner or empty LeaseID cannot mutate, renew, or stop an active leased capture.
// - A new LeaseID (even with the SAME Owner) CANNOT take over an unexpired lease without
//   explicit Force (or after lease expiry with a strictly newer Generation).
// - All state mutations against a generation-tracked lease must carry a non-stale Generation.
func (h *Handler) checkLease(r Request, isTakeover bool) error {
	active := h.req != nil || h.preq != nil
	if !active {
		return nil
	}
	leased := h.owner != "" || h.leaseID != "" || h.generation > 0
	if !leased {
		return nil
	}
	leaseExpired := !h.leaseExpiresAt.IsZero() && h.now().After(h.leaseExpiresAt)

	// Explicit Force takeover or expired-lease takeover (only on start/proxify).
	if isTakeover && (r.Force || leaseExpired) {
		if h.owner != "" && r.Owner == "" {
			return errors.New("capture conflict: empty owner cannot take over leased capture")
		}
		if h.leaseID != "" && r.LeaseID == "" {
			return errors.New("capture conflict: empty lease_id cannot take over leased capture")
		}
		if !r.Force && h.generation > 0 && r.Generation <= h.generation {
			return fmt.Errorf("stale generation: expired lease takeover requires generation > %d (got %d)", h.generation, r.Generation)
		}
		if r.Force && h.generation > 0 && r.Generation > 0 && r.Generation < h.generation {
			return fmt.Errorf("stale generation: force takeover generation %d < active %d", r.Generation, h.generation)
		}
		return nil
	}

	// Non-takeover commands (renew, rules, stop, proxify_stop) and unexpired start/proxify
	// MUST prove exact Owner + LeaseID + non-stale Generation!
	if h.owner != "" {
		if r.Owner == "" {
			return errors.New("capture conflict: empty owner cannot operate on leased session")
		}
		if r.Owner != h.owner {
			return fmt.Errorf("capture conflict: owned by another user session (%s)", h.owner)
		}
	}
	if h.leaseID != "" {
		if r.LeaseID == "" {
			return errors.New("capture conflict: empty lease_id cannot operate on leased session")
		}
		if r.LeaseID != h.leaseID {
			return fmt.Errorf("stale lease: active capture belongs to session lease %s (same owner does not imply same session)", h.leaseID)
		}
	}
	if h.generation > 0 {
		if r.Generation <= 0 {
			return fmt.Errorf("stale generation: generation is required for active lease (current %d)", h.generation)
		}
		if r.Generation < h.generation {
			return fmt.Errorf("stale generation: %d < active %d", r.Generation, h.generation)
		}
	}
	if leaseExpired && !isTakeover && r.Cmd == "renew" {
		return fmt.Errorf("%w: cannot renew already-expired lease %s", ErrLeaseExpired, h.leaseID)
	}
	return nil
}

// Handle runs one command.
func (h *Handler) Handle(r Request) Response {
	h.mu.Lock()
	defer h.mu.Unlock()
	resp := func(err error) Response {
		out := Response{
			OK:             err == nil,
			Running:        h.req != nil,
			Stopped:        h.stopped,
			Version:        Version,
			Build:          BuildVersion,
			Proxify:        h.preq != nil,
			Owner:          h.owner,
			LeaseID:        h.leaseID,
			DeploymentID:   h.deploymentID,
			CoreInstanceID: h.coreInstanceID,
			ConfigHash:     h.configHash,
			Generation:     h.generation,
		}
		if h.req != nil {
			out.Rules = len(h.req.Rules)
			out.RulesHash = HashRules(h.req.Rules)
			out.Only = h.req.Only
			out.Stack = h.req.Stack
			if out.Stack == "" {
				out.Stack = "mixed"
			}
			out.IPv6 = h.req.IPv6
		}
		if h.preq != nil {
			out.Rules = len(h.preq.Rules)
			out.RulesHash = HashRules(h.preq.Rules)
			out.Stats = h.Proxy.Stats()
			out.Engine = h.preq.Engine
			if out.Engine == "" {
				out.Engine = "ndis"
			}
		}
		if h.req != nil || h.preq != nil {
			if h.requireAuthHealth {
				out.AuthMode = "authenticated_health"
			} else {
				out.AuthMode = "legacy_v5_socks5"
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
		// F4-05-G: never continue reporting Active/Running once the lease has expired.
		if (h.req != nil || h.preq != nil) && !h.leaseExpiresAt.IsZero() && h.now().After(h.leaseExpiresAt) {
			h.stopLocked(ErrLeaseExpired.Error())
		}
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
		requireAuth, err := validateAuthHealthRequirement("start", r)
		if err != nil {
			return resp(err)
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
		if r.Generation > 0 {
			h.generation = r.Generation
		}
		h.healthAddr = r.HealthAddr
		h.healthSecret = r.HealthSecret
		h.coreInstanceID = r.CoreInstanceID
		h.configHash = r.ConfigHash
		h.requireAuthHealth = requireAuth
		if r.LeaseTTLSec > 0 {
			h.leaseExpiresAt = h.now().Add(time.Duration(r.LeaseTTLSec) * time.Second)
		} else {
			h.leaseExpiresAt = time.Time{}
		}
		h.stopped = ""
		h.watch(h.currentTargetLocked(t))
		h.watchChildren()
		return resp(nil)
	case "renew":
		if h.req == nil && h.preq == nil {
			return resp(errors.New("renew: no active capture"))
		}
		if err := h.checkLease(r, false); err != nil {
			return resp(err)
		}
		if h.deploymentID != "" && r.DeploymentID != h.deploymentID {
			return resp(fmt.Errorf("renew: deployment mismatch (%q != %q)", r.DeploymentID, h.deploymentID))
		}
		if h.coreInstanceID != "" && r.CoreInstanceID != h.coreInstanceID {
			return resp(fmt.Errorf("renew: core instance mismatch (%q != %q)", r.CoreInstanceID, h.coreInstanceID))
		}
		if h.requireAuthHealth && (r.LeaseTTLSec < MinLeaseTTLSec || r.LeaseTTLSec > MaxLeaseTTLSec) {
			return resp(fmt.Errorf("renew: lease_ttl_sec must be in [%d, %d] (got %d)", MinLeaseTTLSec, MaxLeaseTTLSec, r.LeaseTTLSec))
		}
		if r.ConfigHash != "" {
			h.configHash = r.ConfigHash
		}
		if r.Generation > h.generation {
			h.generation = r.Generation
		}
		if r.LeaseTTLSec > 0 {
			h.leaseExpiresAt = h.now().Add(time.Duration(r.LeaseTTLSec) * time.Second)
		}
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
		requireAuth, err := validateAuthHealthRequirement("proxify", r)
		if err != nil {
			return resp(err)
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
		if r.Generation > 0 {
			h.generation = r.Generation
		}
		h.healthAddr = r.HealthAddr
		h.healthSecret = r.HealthSecret
		h.coreInstanceID = r.CoreInstanceID
		h.configHash = r.ConfigHash
		h.requireAuthHealth = requireAuth
		if r.LeaseTTLSec > 0 {
			h.leaseExpiresAt = h.now().Add(time.Duration(r.LeaseTTLSec) * time.Second)
		} else {
			h.leaseExpiresAt = time.Time{}
		}
		h.stopped = ""
		h.watch(h.currentTargetLocked(t))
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
	h.generation = 0
	h.healthAddr = ""
	h.healthSecret = ""
	h.coreInstanceID = ""
	h.configHash = ""
	h.requireAuthHealth = false
	h.leaseExpiresAt = time.Time{}
	h.stopped = why
}

func (h *Handler) currentTargetLocked(t TunRequest) WatchdogTarget {
	return WatchdogTarget{
		CorePort:             t.CorePort,
		SocksUser:            t.User,
		SocksPass:            t.Pass,
		HealthAddr:           h.healthAddr,
		HealthSecret:         h.healthSecret,
		ExpectedInstanceID:   h.coreInstanceID,
		ExpectedDeploymentID: h.deploymentID,
		ExpectedConfigHash:   h.configHash,
		LeaseID:              h.leaseID,
		LeaseExpiresAt:       h.leaseExpiresAt,
		RequireAuthHealth:    h.requireAuthHealth,
	}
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

// watch verifies authenticated core identity, deployment binding, config
// digest, and lease validity on every tick. When the core stops answering,
// fails authentication/identity verification, or its lease expires, the TUN
// stops immediately (fail open; SPEC §6.5.5, P1-05).
func (h *Handler) watch(initial WatchdogTarget) {
	if h.stopDog != nil {
		close(h.stopDog)
	}
	done := make(chan struct{})
	h.stopDog = done
	interval := h.WatchdogInterval
	if interval <= 0 {
		interval = 2 * time.Second
	}
	probe := h.HealthCheck
	if probe == nil {
		dial := h.Dial
		probe = func(target WatchdogTarget) error {
			if target.RequireAuthHealth || target.HealthAddr != "" {
				// AUD-06: Authenticated health verification is mandatory; NEVER silently downgrade to SOCKS5-only!
				if err := VerifyCoreHealth(target); err != nil {
					return err
				}
				if dial != nil {
					return dial(target.CorePort)
				}
				return verifySocks5Auth(target.CorePort, target.SocksUser, target.SocksPass)
			}
			if dial != nil {
				return dial(target.CorePort)
			}
			return verifySocks5Auth(target.CorePort, target.SocksUser, target.SocksPass)
		}
	}
	go func() {
		misses := 0
		t := time.NewTicker(interval)
		defer t.Stop()
		for {
			select {
			case <-done:
				return
			case <-t.C:
			}
			h.mu.Lock()
			if h.stopDog != done {
				h.mu.Unlock()
				return
			}
			target := initial
			target.LeaseExpiresAt = h.leaseExpiresAt
			target.ExpectedConfigHash = h.configHash
			h.mu.Unlock()

			// Lease expiration fails open immediately — never wait for 4 misses (P1-05).
			if !target.LeaseExpiresAt.IsZero() && h.now().After(target.LeaseExpiresAt) {
				h.mu.Lock()
				if h.stopDog == done {
					h.stopLocked(fmt.Sprintf("%v (deployment %s)", ErrLeaseExpired, target.ExpectedDeploymentID))
				}
				h.mu.Unlock()
				return
			}

			err := probe(target)
			if err == nil {
				misses = 0
				continue
			}
			misses++
			if misses >= 4 {
				h.mu.Lock()
				if h.stopDog == done {
					h.stopLocked(fmt.Sprintf("core on 127.0.0.1:%d failed verification: %v", target.CorePort, err))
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
