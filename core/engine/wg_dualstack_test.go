package engine

import (
	"context"
	"errors"
	"net/netip"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	N "github.com/metacubex/mihomo/common/net"
	C "github.com/metacubex/mihomo/constant"
)

type fakeConn struct {
	N.ExtendedConn
	endpoint netip.Addr
	closed   atomic.Bool
}

func (c *fakeConn) Chains() C.Chain                { return nil }
func (c *fakeConn) ProviderChains() C.Chain        { return nil }
func (c *fakeConn) AppendToChains(C.ProxyAdapter)  {}
func (c *fakeConn) RemoteDestination() string      { return c.endpoint.String() }
func (c *fakeConn) Upstream() any                  { return nil }
func (c *fakeConn) Close() error                   { c.closed.Store(true); return nil }

type fakeAdapter struct {
	name      string
	dialFn    func(ctx context.Context, md *C.Metadata) (C.Conn, error)
	packetFn  func(ctx context.Context, md *C.Metadata) (C.PacketConn, error)
	closed    atomic.Bool
	dialCalls atomic.Int32
}

func (f *fakeAdapter) Name() string                      { return f.name }
func (f *fakeAdapter) Type() C.AdapterType               { return C.WireGuard }
func (f *fakeAdapter) Addr() string                      { return "wg.example.com:51820" }
func (f *fakeAdapter) SupportUDP() bool                  { return true }
func (f *fakeAdapter) SupportUOT() bool                  { return false }
func (f *fakeAdapter) ProxyInfo() C.ProxyInfo            { return C.ProxyInfo{} }
func (f *fakeAdapter) MarshalJSON() ([]byte, error)      { return []byte(`{"type":"WireGuard"}`), nil }
func (f *fakeAdapter) IsL3Protocol(*C.Metadata) bool     { return true }
func (f *fakeAdapter) Unwrap(*C.Metadata, bool) C.Proxy  { return nil }
func (f *fakeAdapter) Close() error                      { f.closed.Store(true); return nil }
func (f *fakeAdapter) DialContext(ctx context.Context, md *C.Metadata) (C.Conn, error) {
	f.dialCalls.Add(1)
	if f.dialFn != nil {
		return f.dialFn(ctx, md)
	}
	return nil, errors.New("not implemented")
}
func (f *fakeAdapter) ListenPacketContext(ctx context.Context, md *C.Metadata) (C.PacketConn, error) {
	if f.packetFn != nil {
		return f.packetFn(ctx, md)
	}
	return nil, errors.New("not implemented")
}

func newTestDualStackWG(raw map[string]any, resolve wgResolveFunc, children map[netip.Addr]*fakeAdapter) *dualStackWG {
	base := &fakeAdapter{name: stringVal(raw["name"])}
	w := newDualStackWG(base, raw)
	w.failoverDelay = 40 * time.Millisecond
	w.resolveOuter = resolve
	w.buildChild = func(addr netip.Addr) (C.ProxyAdapter, error) {
		ch, ok := children[addr]
		if !ok {
			return nil, errors.New("unexpected candidate: " + addr.String())
		}
		return ch, nil
	}
	w.innerResolveV4 = func(ctx context.Context, host string) (netip.Addr, error) {
		return netip.MustParseAddr("93.184.216.34"), nil
	}
	w.innerResolveV6 = func(ctx context.Context, host string) (netip.Addr, error) {
		return netip.MustParseAddr("2606:2800:220:1:248:1893:25c8:1946"), nil
	}
	return w
}

func TestOrderWGCandidatesInterleavesFamilies(t *testing.T) {
	v4 := []netip.Addr{netip.MustParseAddr("1.1.1.1"), netip.MustParseAddr("1.1.1.2")}
	v6 := []netip.Addr{netip.MustParseAddr("2001:db8::1"), netip.MustParseAddr("2001:db8::2")}

	gotV4Pref := orderWGCandidates(v4, v6, C.IPv4Prefer)
	wantV4Pref := []netip.Addr{v4[0], v6[0], v4[1], v6[1]}
	if len(gotV4Pref) != len(wantV4Pref) {
		t.Fatalf("len=%d want %d", len(gotV4Pref), len(wantV4Pref))
	}
	for i := range wantV4Pref {
		if gotV4Pref[i] != wantV4Pref[i] {
			t.Fatalf("ipv4-prefer[%d]=%s want %s", i, gotV4Pref[i], wantV4Pref[i])
		}
	}

	gotV6Pref := orderWGCandidates(v4, v6, C.IPv6Prefer)
	if gotV6Pref[0] != v6[0] || gotV6Pref[1] != v4[0] {
		t.Fatalf("ipv6-prefer got %v, want v6 then v4 interleaved", gotV6Pref)
	}

	gotV6OnlyDomain := orderWGCandidates(nil, v6, C.IPv4Prefer)
	if len(gotV6OnlyDomain) != 2 || gotV6OnlyDomain[0] != v6[0] {
		t.Fatalf("AAAA-only domain under ipv4-prefer got %v, want %v", gotV6OnlyDomain, v6)
	}
}

// Scenario 1: IPv4 OK + IPv6 OK -> prefers configured family without touching the secondary, and caches endpoint.
func TestDualStackWG_BothHealthyPrefersConfiguredFamily(t *testing.T) {
	v4Addr := netip.MustParseAddr("198.51.100.1")
	v6Addr := netip.MustParseAddr("2001:db8::1")

	c4 := &fakeAdapter{
		name: "v4",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			return &fakeConn{endpoint: v4Addr}, nil
		},
	}
	c6 := &fakeAdapter{
		name: "v6",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			return &fakeConn{endpoint: v6Addr}, nil
		},
	}

	var resolveCount atomic.Int32
	w := newTestDualStackWG(
		map[string]any{
			"name":   "wg-dual",
			"type":   "wireguard",
			"server": "wg.example.com",
			"port":   51820,
			"ip":     "10.14.0.2/16",
			"ipv6":   "fd00::2/64",
		},
		func(ctx context.Context, host string) ([]netip.Addr, []netip.Addr, error) {
			resolveCount.Add(1)
			return []netip.Addr{v4Addr}, []netip.Addr{v6Addr}, nil
		},
		map[netip.Addr]*fakeAdapter{v4Addr: c4, v6Addr: c6},
	)
	defer w.Close()

	conn, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	if err != nil {
		t.Fatalf("first dial failed: %v", err)
	}
	if conn.RemoteDestination() != v4Addr.String() {
		t.Fatalf("got endpoint %s, want %s", conn.RemoteDestination(), v4Addr)
	}
	if c6.dialCalls.Load() != 0 {
		t.Fatalf("expected IPv6 not to be dialed when IPv4 succeeds immediately, got %d calls", c6.dialCalls.Load())
	}

	// Second dial must reuse cached endpoint without re-resolving DNS.
	conn2, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("8.8.8.8"), DstPort: 443})
	if err != nil {
		t.Fatalf("second dial failed: %v", err)
	}
	if conn2.RemoteDestination() != v4Addr.String() {
		t.Fatalf("second dial endpoint %s, want %s", conn2.RemoteDestination(), v4Addr)
	}
	if resolveCount.Load() != 1 {
		t.Fatalf("expected cached endpoint to avoid repeat DNS resolve, got %d resolves", resolveCount.Load())
	}
}

// Scenario 2: IPv4 blackholed (silent hang) + IPv6 healthy -> staggered failover switches to IPv6, caches it, closes v4.
func TestDualStackWG_IPv4BlackholedFailsOverToIPv6(t *testing.T) {
	v4Addr := netip.MustParseAddr("198.51.100.1")
	v6Addr := netip.MustParseAddr("2001:db8::1")

	c4 := &fakeAdapter{
		name: "v4-blackhole",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			<-ctx.Done()
			return nil, ctx.Err()
		},
	}
	c6 := &fakeAdapter{
		name: "v6-ok",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			return &fakeConn{endpoint: v6Addr}, nil
		},
	}

	w := newTestDualStackWG(
		map[string]any{
			"name":   "wg-surfshark",
			"type":   "wireguard",
			"server": "mo-mfm.prod.surfshark.com",
			"port":   51820,
			"ip":     "10.14.0.2/16",
		},
		func(ctx context.Context, host string) ([]netip.Addr, []netip.Addr, error) {
			return []netip.Addr{v4Addr}, []netip.Addr{v6Addr}, nil
		},
		map[netip.Addr]*fakeAdapter{v4Addr: c4, v6Addr: c6},
	)
	defer w.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	conn, err := w.DialContext(ctx, &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	if err != nil {
		t.Fatalf("expected failover to IPv6 to succeed, got err: %v", err)
	}
	if conn.RemoteDestination() != v6Addr.String() {
		t.Fatalf("got endpoint %s, want %s", conn.RemoteDestination(), v6Addr)
	}
	if w.activeEndpoint() != v6Addr {
		t.Fatalf("activeEndpoint=%s, want %s", w.activeEndpoint(), v6Addr)
	}

	// Wait briefly for async loser close.
	deadline := time.Now().Add(500 * time.Millisecond)
	for !c4.closed.Load() && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	if !c4.closed.Load() {
		t.Fatal("losing IPv4 child was not closed after IPv6 won")
	}
}

// Scenario 3: IPv6 unreachable (instant error) + IPv4 healthy under ipv6-prefer -> immediate failover to IPv4.
func TestDualStackWG_IPv6UnreachableFailsOverToIPv4(t *testing.T) {
	v4Addr := netip.MustParseAddr("198.51.100.1")
	v6Addr := netip.MustParseAddr("2001:db8::1")

	c4 := &fakeAdapter{
		name: "v4-ok",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			return &fakeConn{endpoint: v4Addr}, nil
		},
	}
	c6 := &fakeAdapter{
		name: "v6-fail",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			return nil, errors.New("network is unreachable")
		},
	}

	w := newTestDualStackWG(
		map[string]any{
			"name":       "wg-v6pref",
			"type":       "wireguard",
			"server":     "wg.example.com",
			"port":       51820,
			"ip":         "10.14.0.2/16",
			"ipv6":       "fd00::2/64",
			"ip-version": "ipv6-prefer",
		},
		func(ctx context.Context, host string) ([]netip.Addr, []netip.Addr, error) {
			return []netip.Addr{v4Addr}, []netip.Addr{v6Addr}, nil
		},
		map[netip.Addr]*fakeAdapter{v4Addr: c4, v6Addr: c6},
	)
	w.failoverDelay = 2 * time.Second // prove instant error does NOT wait for stagger timer
	defer w.Close()

	start := time.Now()
	conn, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	elapsed := time.Since(start)
	if err != nil {
		t.Fatalf("expected immediate failover to IPv4, got err: %v", err)
	}
	if conn.RemoteDestination() != v4Addr.String() {
		t.Fatalf("got endpoint %s, want %s", conn.RemoteDestination(), v4Addr)
	}
	if elapsed > 500*time.Millisecond {
		t.Fatalf("failover after instant IPv6 error took %v; expected fast failover without waiting for stagger", elapsed)
	}
}

// Scenario 4: Both IPv4 and IPv6 fail -> returns clear aggregated error reporting both endpoints.
func TestDualStackWG_BothEndpointsFailReportsClearError(t *testing.T) {
	v4Addr := netip.MustParseAddr("198.51.100.1")
	v6Addr := netip.MustParseAddr("2001:db8::1")

	c4 := &fakeAdapter{
		name: "v4-fail",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			return nil, errors.New("v4 handshake timeout")
		},
	}
	c6 := &fakeAdapter{
		name: "v6-fail",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			return nil, errors.New("v6 network unreachable")
		},
	}

	w := newTestDualStackWG(
		map[string]any{
			"name":   "wg-dead",
			"type":   "wireguard",
			"server": "dead.example.com",
			"port":   51820,
			"ip":     "10.14.0.2/16",
		},
		func(ctx context.Context, host string) ([]netip.Addr, []netip.Addr, error) {
			return []netip.Addr{v4Addr}, []netip.Addr{v6Addr}, nil
		},
		map[netip.Addr]*fakeAdapter{v4Addr: c4, v6Addr: c6},
	)
	defer w.Close()

	_, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	if err == nil {
		t.Fatal("expected error when both IPv4 and IPv6 endpoints fail")
	}
	msg := err.Error()
	if !strings.Contains(msg, v4Addr.String()) || !strings.Contains(msg, v6Addr.String()) {
		t.Fatalf("error %q should mention both failed endpoint IPs", msg)
	}
}

// Decoupling test: IPv4-only inner tunnel + IPv6-only (AAAA) outer endpoint.
// Outer MUST connect via IPv6; inner IPv6 destination MUST fail fast; inner domain MUST resolve to IPv4.
func TestDualStackWG_DecouplesInnerIPv4TunnelFromOuterIPv6Endpoint(t *testing.T) {
	v6Addr := netip.MustParseAddr("2001:db8::42")
	var seenInnerIP netip.Addr
	c6 := &fakeAdapter{
		name: "v6-outer",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			seenInnerIP = md.DstIP
			return &fakeConn{endpoint: v6Addr}, nil
		},
	}

	w := newTestDualStackWG(
		map[string]any{
			"name":   "wg-v4-tunnel-v6-outer",
			"type":   "wireguard",
			"server": "v6only.example.com",
			"port":   51820,
			"ip":     "10.14.0.2/16",
		},
		func(ctx context.Context, host string) ([]netip.Addr, []netip.Addr, error) {
			// Domain publishes ONLY AAAA!
			return nil, []netip.Addr{v6Addr}, nil
		},
		map[netip.Addr]*fakeAdapter{v6Addr: c6},
	)
	defer w.Close()

	// 1. Inner IPv6 literal destination fails fast immediately without dialing outer.
	_, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("2606:4700:4700::1111"), DstPort: 443})
	if !errors.Is(err, ErrWGTunnelIPv4Only) {
		t.Fatalf("inner IPv6 dst on IPv4-only tunnel got err=%v, want ErrWGTunnelIPv4Only", err)
	}
	if c6.dialCalls.Load() != 0 {
		t.Fatal("inner IPv6 reject must fail fast before dialing outer endpoint")
	}

	// 2. Inner domain destination resolves IPv4-only and connects over the IPv6 outer endpoint.
	conn, err := w.DialContext(context.Background(), &C.Metadata{Host: "example.com", DstPort: 443})
	if err != nil {
		t.Fatalf("inner domain over AAAA-only outer endpoint failed: %v", err)
	}
	if conn.RemoteDestination() != v6Addr.String() {
		t.Fatalf("outer endpoint=%s, want %s", conn.RemoteDestination(), v6Addr)
	}
	if !seenInnerIP.Is4() {
		t.Fatalf("inner destination should be resolved to IPv4, got %s", seenInnerIP)
	}
}

// Network switch & consecutive failure eviction test.
func TestDualStackWG_ResetAndEvictReProbesEndpoints(t *testing.T) {
	v4Addr := netip.MustParseAddr("198.51.100.1")
	v6Addr := netip.MustParseAddr("2001:db8::1")

	var mu sync.Mutex
	v4Healthy := true
	v6Healthy := false

	c4 := &fakeAdapter{
		name: "v4",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			mu.Lock()
			ok := v4Healthy
			mu.Unlock()
			if !ok {
				return nil, errors.New("v4 down")
			}
			return &fakeConn{endpoint: v4Addr}, nil
		},
	}
	c6 := &fakeAdapter{
		name: "v6",
		dialFn: func(ctx context.Context, md *C.Metadata) (C.Conn, error) {
			mu.Lock()
			ok := v6Healthy
			mu.Unlock()
			if !ok {
				return nil, errors.New("v6 down")
			}
			return &fakeConn{endpoint: v6Addr}, nil
		},
	}

	w := newTestDualStackWG(
		map[string]any{
			"name":   "wg-roam",
			"type":   "wireguard",
			"server": "roam.example.com",
			"port":   51820,
			"ip":     "10.14.0.2/16",
		},
		func(ctx context.Context, host string) ([]netip.Addr, []netip.Addr, error) {
			return []netip.Addr{v4Addr}, []netip.Addr{v6Addr}, nil
		},
		map[netip.Addr]*fakeAdapter{v4Addr: c4, v6Addr: c6},
	)
	defer w.Close()

	// Initially IPv4 wins.
	conn, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	if err != nil || conn.RemoteDestination() != v4Addr.String() {
		t.Fatalf("initial dial got (%v, %v), want v4", conn, err)
	}

	// Simulate network switch to IPv6-only cellular: v4 breaks, v6 works.
	mu.Lock()
	v4Healthy = false
	v6Healthy = true
	mu.Unlock()

	w.ResetEndpoints()

	conn2, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	if err != nil || conn2.RemoteDestination() != v6Addr.String() {
		t.Fatalf("post-reset dial got (%v, %v), want v6", conn2, err)
	}

	// Now simulate runtime degradation on v6 without explicit ResetEndpoints (v6 breaks, v4 recovers).
	mu.Lock()
	v6Healthy = false
	v4Healthy = true
	mu.Unlock()

	// First failure keeps cached v6 (avoids flapping on a single dead destination).
	if _, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443}); err == nil {
		t.Fatal("expected first failure on degraded v6")
	}
	// Second consecutive failure evicts cached v6 and immediately fails over to v4.
	conn3, err := w.DialContext(context.Background(), &C.Metadata{DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	if err != nil || conn3.RemoteDestination() != v4Addr.String() {
		t.Fatalf("expected eviction failover to v4, got (%v, %v)", conn3, err)
	}
}

// End-to-end integration test with Mihomo config parser + real outbound.WireGuard construction.
func TestInstallWireGuardDualStackIntegration(t *testing.T) {
	cfgYAML := []byte(`mixed-port: 0
mode: rule
proxies:
  - name: WG-Test
    type: wireguard
    server: mo-mfm.prod.surfshark.com
    port: 51820
    ip: 10.14.0.2/16
    private-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    public-key: BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
    mtu: 1280
    udp: true
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - WG-Test
rules:
  - MATCH,PROXY
`)
	cfg, err := parse(cfgYAML)
	if err != nil {
		t.Fatalf("parse failed: %v", err)
	}
	wgs := installWireGuardDualStack(cfg, cfgYAML)
	if len(wgs) != 1 {
		t.Fatalf("installed %d dualStackWGs, want 1", len(wgs))
	}
	ap, ok := cfg.Proxies["WG-Test"].(*adapter.Proxy)
	if !ok {
		t.Fatalf("proxy WG-Test is not *adapter.Proxy")
	}
	dswg, ok := ap.Adapter().(*dualStackWG)
	if !ok {
		t.Fatalf("adapter is %T, want *dualStackWG", ap.Adapter())
	}
	if dswg.innerPolicy != C.IPv4Only {
		t.Fatalf("innerPolicy=%v, want IPv4Only", dswg.innerPolicy)
	}
	if dswg.outerPolicy != C.IPv4Prefer {
		t.Fatalf("outerPolicy=%v, want IPv4Prefer", dswg.outerPolicy)
	}
	// Verify real Mihomo child construction succeeds for BOTH IPv4 and IPv6 literal endpoints!
	ch4, err := dswg.defaultBuildChild(netip.MustParseAddr("62.197.154.17"))
	if err != nil {
		t.Fatalf("defaultBuildChild(v4) failed: %v", err)
	}
	defer ch4.Close()
	ch6, err := dswg.defaultBuildChild(netip.MustParseAddr("2001:db8::17"))
	if err != nil {
		t.Fatalf("defaultBuildChild(v6) failed: %v", err)
	}
	defer ch6.Close()
}
