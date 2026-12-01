package engine

import (
	"context"
	"errors"
	"fmt"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"
	T "github.com/metacubex/mihomo/tunnel"
)

const (
	defaultWGFailoverDelay      = 1500 * time.Millisecond
	minDynamicWGFailoverDelay   = 200 * time.Millisecond
	wgMaxCandidates             = 4
	wgEvictAfterConsecutiveFail = 2
)

var (
	// ErrWGTunnelIPv4Only is returned immediately when an IPv6 destination is
	// dialed through an IPv4-only WireGuard tunnel, avoiding blackhole timeouts.
	ErrWGTunnelIPv4Only = errors.New("wireguard tunnel is IPv4-only: IPv6 destination unsupported")
	// ErrWGTunnelIPv6Only is returned immediately when an IPv4 destination is
	// dialed through an IPv6-only WireGuard tunnel.
	ErrWGTunnelIPv6Only = errors.New("wireguard tunnel is IPv6-only: IPv4 destination unsupported")
)

type wgResolveFunc func(ctx context.Context, host string) (v4 []netip.Addr, v6 []netip.Addr, err error)
type wgChildBuilderFunc func(candidate netip.Addr) (C.ProxyAdapter, error)
type wgInnerResolveFunc func(ctx context.Context, host string) (netip.Addr, error)

// dualStackWG wraps a Mihomo WireGuard ProxyAdapter to separate:
//
//  1. Outer endpoint IP family & handshake failover: resolves BOTH A and AAAA
//     records for single-peer domain endpoints, orders them by preference
//     (interleaving families per RFC 8305), runs staggered failover so an
//     unreachable or blackholed address family automatically switches to the
//     other family, caches the working endpoint, and resets on network switch.
//  2. Inner tunnel IP family isolation: derives tunnel capability from local
//     `ip` / `ipv6` prefixes so an IPv4-only tunnel never stalls on IPv6
//     destinations — WITHOUT locking the outer endpoint to IPv4 (so an
//     IPv4-only tunnel can still connect over an IPv6-only or dual-stack outer
//     endpoint).
type dualStackWG struct {
	base C.ProxyAdapter
	raw  map[string]any
	name string

	outerHost          string
	isSinglePeerDomain bool
	remoteDNS          bool
	hasV4Tunnel        bool
	hasV6Tunnel        bool
	outerPolicy        C.DNSPrefer
	innerPolicy        C.DNSPrefer

	failoverDelay  time.Duration
	resolveOuter   wgResolveFunc
	buildChild     wgChildBuilderFunc
	innerResolveV4 wgInnerResolveFunc
	innerResolveV6 wgInnerResolveFunc

	mu               sync.Mutex
	closed           bool
	activeAddr       netip.Addr
	activeChild      C.ProxyAdapter
	consecutiveFails int
	children         map[netip.Addr]C.ProxyAdapter
}

// installWireGuardDualStack wraps every WireGuard proxy in cfg.Proxies with
// dualStackWG before ApplyConfig runs, so every proxy group referencing that
// *adapter.Proxy automatically inherits dual-stack failover and inner tunnel
// isolation without forking Mihomo.
func installWireGuardDualStack(cfg *config.Config, configYAML []byte) []*dualStackWG {
	rawByName := extractWireGuardRawSpecs(configYAML)
	if len(rawByName) == 0 {
		return nil
	}
	var installed []*dualStackWG
	for name, px := range cfg.Proxies {
		ap, ok := px.(*adapter.Proxy)
		if !ok || ap.Type() != C.WireGuard {
			continue
		}
		raw, ok := rawByName[name]
		if !ok {
			continue
		}
		wrapped := newDualStackWG(ap.ProxyAdapter, raw)
		ap.ProxyAdapter = wrapped
		installed = append(installed, wrapped)
	}
	return installed
}

func extractWireGuardRawSpecs(configYAML []byte) map[string]map[string]any {
	var doc struct {
		Proxies []map[string]any `yaml:"proxies"`
	}
	if err := yaml.Unmarshal(configYAML, &doc); err != nil {
		return nil
	}
	out := make(map[string]map[string]any)
	for _, m := range doc.Proxies {
		if !strings.EqualFold(stringVal(m["type"]), "wireguard") {
			continue
		}
		name := strings.TrimSpace(stringVal(m["name"]))
		if name == "" {
			continue
		}
		out[name] = m
	}
	return out
}

func newDualStackWG(base C.ProxyAdapter, raw map[string]any) *dualStackWG {
	hasV4 := strings.TrimSpace(stringVal(raw["ip"])) != ""
	hasV6 := strings.TrimSpace(stringVal(raw["ipv6"])) != ""
	userPref := parseIPVersionPref(stringVal(raw["ip-version"]))
	innerPolicy := deriveInnerPolicy(hasV4, hasV6, userPref)
	outerPolicy := deriveOuterPolicy(userPref)

	outerHost, isSinglePeer := extractSinglePeerServer(raw)
	isDomain := isSinglePeer && outerHost != "" && !isIPAddress(outerHost)

	remoteDNS := false
	if b, ok := raw["remote-dns-resolve"].(bool); ok && b {
		if dnsList, ok := raw["dns"].([]any); ok && len(dnsList) > 0 {
			remoteDNS = true
		}
	}

	w := &dualStackWG{
		base:               base,
		raw:                deepCopyMap(raw),
		name:               base.Name(),
		outerHost:          outerHost,
		isSinglePeerDomain: isDomain,
		remoteDNS:          remoteDNS,
		hasV4Tunnel:        hasV4,
		hasV6Tunnel:        hasV6,
		outerPolicy:        outerPolicy,
		innerPolicy:        innerPolicy,
		failoverDelay:      defaultWGFailoverDelay,
		children:           make(map[netip.Addr]C.ProxyAdapter),
	}
	w.resolveOuter = defaultResolveOuter
	w.buildChild = w.defaultBuildChild
	w.innerResolveV4 = func(ctx context.Context, host string) (netip.Addr, error) {
		return resolver.ResolveIPv4WithResolver(ctx, host, resolver.DefaultResolver)
	}
	w.innerResolveV6 = func(ctx context.Context, host string) (netip.Addr, error) {
		return resolver.ResolveIPv6WithResolver(ctx, host, resolver.DefaultResolver)
	}
	return w
}

func parseIPVersionPref(v string) C.DNSPrefer {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "ipv4":
		return C.IPv4Only
	case "ipv6":
		return C.IPv6Only
	case "ipv4-prefer":
		return C.IPv4Prefer
	case "ipv6-prefer":
		return C.IPv6Prefer
	default:
		return C.DualStack
	}
}

// deriveInnerPolicy separates inner tunnel capability from outer endpoint
// resolution: single-stack tunnels strictly enforce their own address family,
// while dual-stack tunnels follow the user's ip-version preference.
func deriveInnerPolicy(hasV4, hasV6 bool, userPref C.DNSPrefer) C.DNSPrefer {
	if hasV4 && !hasV6 {
		return C.IPv4Only
	}
	if !hasV4 && hasV6 {
		return C.IPv6Only
	}
	return userPref
}

// deriveOuterPolicy selects outer endpoint ordering. Unless the user explicitly
// pinned ip-version to ipv4 or ipv6, outer resolution stays dual-stack (with
// ipv4-prefer as default so IPv4 is tried first and IPv6 serves as automatic
// failover — or primary if the domain only publishes AAAA records).
func deriveOuterPolicy(userPref C.DNSPrefer) C.DNSPrefer {
	switch userPref {
	case C.IPv4Only, C.IPv6Only, C.IPv6Prefer:
		return userPref
	default:
		return C.IPv4Prefer
	}
}

func extractSinglePeerServer(raw map[string]any) (string, bool) {
	if peersRaw, ok := raw["peers"]; ok && peersRaw != nil {
		if peers, ok := peersRaw.([]any); ok && len(peers) > 0 {
			if len(peers) > 1 {
				return "", false
			}
			if pm, ok := peers[0].(map[string]any); ok {
				return strings.TrimSpace(stringVal(pm["server"])), true
			}
			return "", false
		}
	}
	return strings.TrimSpace(stringVal(raw["server"])), true
}

func isIPAddress(host string) bool {
	h := strings.TrimPrefix(strings.TrimSuffix(strings.TrimSpace(host), "]"), "[")
	_, err := netip.ParseAddr(h)
	return err == nil
}

func defaultResolveOuter(ctx context.Context, host string) ([]netip.Addr, []netip.Addr, error) {
	r := resolver.ProxyServerHostResolver
	type res struct {
		ips []netip.Addr
		err error
	}
	ch4 := make(chan res, 1)
	ch6 := make(chan res, 1)
	go func() {
		ips, err := resolver.LookupIPv4WithResolver(ctx, host, r)
		ch4 <- res{ips: ips, err: err}
	}()
	go func() {
		ips, err := resolver.LookupIPv6WithResolver(ctx, host, r)
		ch6 <- res{ips: ips, err: err}
	}()
	r4 := <-ch4
	r6 := <-ch6
	if len(r4.ips) == 0 && len(r6.ips) == 0 {
		switch {
		case r4.err != nil && r6.err != nil:
			return nil, nil, fmt.Errorf("resolve %s: ipv4=%v; ipv6=%v", host, r4.err, r6.err)
		case r4.err != nil:
			return nil, nil, fmt.Errorf("resolve %s: %w", host, r4.err)
		case r6.err != nil:
			return nil, nil, fmt.Errorf("resolve %s: %w", host, r6.err)
		default:
			return nil, nil, fmt.Errorf("resolve %s: no A or AAAA records", host)
		}
	}
	return r4.ips, r6.ips, nil
}

// orderWGCandidates deduplicates, unmaps, and orders A/AAAA candidates.
// For dual-stack policies it interleaves address families (RFC 8305) so the
// very first failover crosses from IPv4 to IPv6 (or vice versa) instead of
// timing out across multiple dead addresses of the same family.
func orderWGCandidates(v4, v6 []netip.Addr, policy C.DNSPrefer) []netip.Addr {
	clean := func(in []netip.Addr, wantV4 bool) []netip.Addr {
		seen := make(map[netip.Addr]struct{}, len(in))
		out := make([]netip.Addr, 0, len(in))
		for _, a := range in {
			if !a.IsValid() {
				continue
			}
			a = a.Unmap()
			if wantV4 && !a.Is4() {
				continue
			}
			if !wantV4 && !a.Is6() {
				continue
			}
			if _, dup := seen[a]; dup {
				continue
			}
			seen[a] = struct{}{}
			out = append(out, a)
		}
		return out
	}

	f4 := clean(v4, true)
	f6 := clean(v6, false)

	capOut := func(in []netip.Addr) []netip.Addr {
		if len(in) > wgMaxCandidates {
			return in[:wgMaxCandidates]
		}
		return in
	}

	switch policy {
	case C.IPv4Only:
		return capOut(f4)
	case C.IPv6Only:
		return capOut(f6)
	}

	first, second := f4, f6
	if policy == C.IPv6Prefer {
		first, second = f6, f4
	}
	out := make([]netip.Addr, 0, min(wgMaxCandidates, len(first)+len(second)))
	for i := 0; len(out) < wgMaxCandidates && (i < len(first) || i < len(second)); i++ {
		if i < len(first) {
			out = append(out, first[i])
		}
		if len(out) < wgMaxCandidates && i < len(second) {
			out = append(out, second[i])
		}
	}
	return out
}

func (w *dualStackWG) defaultBuildChild(candidate netip.Addr) (C.ProxyAdapter, error) {
	cloned := deepCopyMap(w.raw)
	addrStr := candidate.Unmap().String()
	if peersRaw, ok := cloned["peers"]; ok && peersRaw != nil {
		if peers, ok := peersRaw.([]any); ok && len(peers) == 1 {
			if pm, ok := peers[0].(map[string]any); ok {
				pm["server"] = addrStr
			}
		}
	}
	if _, hasServer := cloned["server"]; hasServer {
		cloned["server"] = addrStr
	}

	// Never pass ipv4/ipv6 single-stack lock into the child Mihomo WireGuard
	// adapter, because Mihomo applies it to the outer endpoint dialer too.
	// Keep prefer hints for dual-stack tunnels; single-stack inner enforcement
	// is handled strictly by prepareInnerMetadata.
	switch w.innerPolicy {
	case C.IPv4Prefer:
		cloned["ip-version"] = "ipv4-prefer"
	case C.IPv6Prefer:
		cloned["ip-version"] = "ipv6-prefer"
	default:
		delete(cloned, "ip-version")
	}

	px, err := adapter.ParseProxy(cloned, adapter.WithTunnelForAPI(T.Tunnel))
	if err != nil {
		return nil, err
	}
	return px.Adapter(), nil
}

func (w *dualStackWG) prepareInnerMetadata(ctx context.Context, metadata *C.Metadata) (*C.Metadata, error) {
	if metadata == nil {
		return nil, nil
	}
	md := *metadata
	if md.DstIP.IsValid() {
		ip := md.DstIP.Unmap()
		if w.innerPolicy == C.IPv4Only && ip.Is6() {
			return nil, ErrWGTunnelIPv4Only
		}
		if w.innerPolicy == C.IPv6Only && ip.Is4() {
			return nil, ErrWGTunnelIPv6Only
		}
		return &md, nil
	}
	if md.Host != "" && !w.remoteDNS {
		switch w.innerPolicy {
		case C.IPv4Only:
			ip, err := w.innerResolveV4(ctx, md.Host)
			if err != nil {
				return nil, fmt.Errorf("wireguard inner ipv4 resolve %s: %w", md.Host, err)
			}
			md.DstIP = ip.Unmap()
		case C.IPv6Only:
			ip, err := w.innerResolveV6(ctx, md.Host)
			if err != nil {
				return nil, fmt.Errorf("wireguard inner ipv6 resolve %s: %w", md.Host, err)
			}
			md.DstIP = ip.Unmap()
		}
	}
	return &md, nil
}

func (w *dualStackWG) getOrCreateChild(addr netip.Addr) (C.ProxyAdapter, error) {
	addr = addr.Unmap()
	w.mu.Lock()
	if w.closed {
		w.mu.Unlock()
		return nil, errors.New("wireguard proxy closed")
	}
	if ch, ok := w.children[addr]; ok {
		w.mu.Unlock()
		return ch, nil
	}
	w.mu.Unlock()

	created, err := w.buildChild(addr)
	if err != nil {
		return nil, err
	}

	w.mu.Lock()
	if w.closed {
		w.mu.Unlock()
		_ = created.Close()
		return nil, errors.New("wireguard proxy closed")
	}
	if existing, ok := w.children[addr]; ok {
		w.mu.Unlock()
		_ = created.Close()
		return existing, nil
	}
	w.children[addr] = created
	w.mu.Unlock()
	return created, nil
}

func (w *dualStackWG) promoteActive(addr netip.Addr, child C.ProxyAdapter) {
	addr = addr.Unmap()
	var toClose []C.ProxyAdapter

	w.mu.Lock()
	if w.closed {
		w.mu.Unlock()
		return
	}
	prev := w.activeAddr
	w.activeAddr = addr
	w.activeChild = child
	w.consecutiveFails = 0
	w.children[addr] = child
	for k, ch := range w.children {
		if k != addr {
			toClose = append(toClose, ch)
			delete(w.children, k)
		}
	}
	w.mu.Unlock()

	if prev != addr {
		if prev.IsValid() {
			log.Infoln("[WG-DualStack](%s) switched endpoint %s -> %s", w.name, prev, addr)
		} else {
			log.Infoln("[WG-DualStack](%s) selected endpoint %s", w.name, addr)
		}
	}
	for _, ch := range toClose {
		go func(c C.ProxyAdapter) { _ = c.Close() }(ch)
	}
}

func (w *dualStackWG) activeEndpoint() netip.Addr {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.activeAddr
}

func (w *dualStackWG) ResetEndpoints() {
	var toClose []C.ProxyAdapter
	w.mu.Lock()
	w.activeAddr = netip.Addr{}
	w.activeChild = nil
	w.consecutiveFails = 0
	for k, ch := range w.children {
		toClose = append(toClose, ch)
		delete(w.children, k)
	}
	w.mu.Unlock()

	for _, ch := range toClose {
		go func(c C.ProxyAdapter) { _ = c.Close() }(ch)
	}
}

func (w *dualStackWG) effectiveStagger(ctx context.Context) time.Duration {
	d := w.failoverDelay
	if d <= 0 {
		d = defaultWGFailoverDelay
	}
	if deadline, ok := ctx.Deadline(); ok {
		rem := time.Until(deadline)
		if rem > 0 {
			slice := rem / 3
			if slice < d {
				d = slice
			}
			// Keep a reasonable floor for real network deadlines, while still
			// honoring explicit sub-200ms test delays.
			floor := min(minDynamicWGFailoverDelay, w.failoverDelay)
			if d < floor {
				d = floor
			}
		}
	}
	return d
}

// DialContext implements C.ProxyAdapter.
func (w *dualStackWG) DialContext(ctx context.Context, metadata *C.Metadata) (C.Conn, error) {
	md, err := w.prepareInnerMetadata(ctx, metadata)
	if err != nil {
		return nil, err
	}
	if !w.isSinglePeerDomain {
		return w.base.DialContext(ctx, md)
	}

	// Fast path: reuse verified active endpoint.
	w.mu.Lock()
	activeAddr := w.activeAddr
	activeChild := w.activeChild
	w.mu.Unlock()

	if activeChild != nil {
		conn, err := activeChild.DialContext(ctx, md)
		if err == nil {
			w.mu.Lock()
			if w.activeAddr == activeAddr {
				w.consecutiveFails = 0
			}
			w.mu.Unlock()
			return conn, nil
		}
		if ctx.Err() != nil {
			return nil, err
		}
		evicted := false
		w.mu.Lock()
		if w.activeAddr == activeAddr {
			w.consecutiveFails++
			if w.consecutiveFails >= wgEvictAfterConsecutiveFail {
				w.activeAddr = netip.Addr{}
				w.activeChild = nil
				w.consecutiveFails = 0
				evicted = true
			}
		}
		w.mu.Unlock()
		if !evicted {
			return nil, err
		}
		log.Warnln("[WG-DualStack](%s) active endpoint %s failed consecutively; re-probing dual-stack endpoints", w.name, activeAddr)
	}

	// Candidate election with staggered Happy Eyeballs failover.
	v4, v6, err := w.resolveOuter(ctx, w.outerHost)
	if err != nil {
		return nil, err
	}
	candidates := orderWGCandidates(v4, v6, w.outerPolicy)
	if len(candidates) == 0 {
		return nil, fmt.Errorf("wireguard endpoint %s: no usable %s addresses", w.outerHost, w.outerPolicy)
	}

	if len(candidates) == 1 {
		c0 := candidates[0]
		ch, err := w.getOrCreateChild(c0)
		if err != nil {
			return nil, err
		}
		conn, err := ch.DialContext(ctx, md)
		if err != nil {
			return nil, fmt.Errorf("wireguard endpoint %s failed: %w", c0, err)
		}
		w.promoteActive(c0, ch)
		return conn, nil
	}

	return w.dialWithStaggeredFailover(ctx, md, candidates)
}

func (w *dualStackWG) dialWithStaggeredFailover(ctx context.Context, md *C.Metadata, candidates []netip.Addr) (C.Conn, error) {
	raceCtx, cancelRace := context.WithCancel(ctx)
	defer cancelRace()

	type attemptResult struct {
		idx   int
		addr  netip.Addr
		child C.ProxyAdapter
		conn  C.Conn
		err   error
	}

	resCh := make(chan attemptResult, len(candidates))
	launch := func(idx int) {
		addr := candidates[idx]
		mdCopy := *md
		go func() {
			ch, err := w.getOrCreateChild(addr)
			if err != nil {
				resCh <- attemptResult{idx: idx, addr: addr, err: err}
				return
			}
			conn, err := ch.DialContext(raceCtx, &mdCopy)
			if err != nil {
				resCh <- attemptResult{idx: idx, addr: addr, child: ch, err: err}
				return
			}
			select {
			case <-raceCtx.Done():
				_ = conn.Close()
				resCh <- attemptResult{idx: idx, addr: addr, child: ch, err: raceCtx.Err()}
			default:
				resCh <- attemptResult{idx: idx, addr: addr, child: ch, conn: conn}
			}
		}()
	}

	stagger := w.effectiveStagger(ctx)
	nextIdx := 0
	inFlight := 0
	errs := make([]string, len(candidates))

	launch(nextIdx)
	nextIdx++
	inFlight++

	timer := time.NewTimer(stagger)
	defer timer.Stop()

	for inFlight > 0 {
		var timerCh <-chan time.Time
		if nextIdx < len(candidates) {
			timerCh = timer.C
		}

		select {
		case r := <-resCh:
			inFlight--
			if r.err == nil && r.conn != nil {
				cancelRace()
				w.promoteActive(r.addr, r.child)
				// Drain any late-finishing goroutines cleanly so they never leak connections.
				if inFlight > 0 {
					go func(rem int) {
						for i := 0; i < rem; i++ {
							late := <-resCh
							if late.conn != nil {
								_ = late.conn.Close()
							}
						}
					}(inFlight)
				}
				return r.conn, nil
			}
			errs[r.idx] = fmt.Sprintf("%s: %v", r.addr, r.err)
			// Fast failover on immediate failure: launch next candidate without waiting for timer.
			if nextIdx < len(candidates) && inFlight == 0 {
				if !timer.Stop() {
					select {
					case <-timer.C:
					default:
					}
				}
				launch(nextIdx)
				nextIdx++
				inFlight++
				if nextIdx < len(candidates) {
					timer.Reset(stagger)
				}
			}

		case <-timerCh:
			if nextIdx < len(candidates) {
				launch(nextIdx)
				nextIdx++
				inFlight++
				if nextIdx < len(candidates) {
					timer.Reset(stagger)
				}
			}

		case <-ctx.Done():
			cancelRace()
			if inFlight > 0 {
				go func(rem int) {
					for i := 0; i < rem; i++ {
						late := <-resCh
						if late.conn != nil {
							_ = late.conn.Close()
						}
					}
				}(inFlight)
			}
			return nil, fmt.Errorf("wireguard %s dial canceled: %w", w.outerHost, ctx.Err())
		}
	}

	parts := make([]string, 0, len(errs))
	for _, e := range errs {
		if e != "" {
			parts = append(parts, e)
		}
	}
	return nil, fmt.Errorf("wireguard %s all endpoints failed (%s)", w.outerHost, strings.Join(parts, "; "))
}

// ListenPacketContext implements C.ProxyAdapter.
func (w *dualStackWG) ListenPacketContext(ctx context.Context, metadata *C.Metadata) (C.PacketConn, error) {
	md, err := w.prepareInnerMetadata(ctx, metadata)
	if err != nil {
		return nil, err
	}
	if !w.isSinglePeerDomain {
		return w.base.ListenPacketContext(ctx, md)
	}

	w.mu.Lock()
	activeChild := w.activeChild
	w.mu.Unlock()
	if activeChild != nil {
		return activeChild.ListenPacketContext(ctx, md)
	}

	v4, v6, err := w.resolveOuter(ctx, w.outerHost)
	if err != nil {
		return nil, err
	}
	candidates := orderWGCandidates(v4, v6, w.outerPolicy)
	if len(candidates) == 0 {
		return nil, fmt.Errorf("wireguard endpoint %s: no usable %s addresses", w.outerHost, w.outerPolicy)
	}
	var lastErr error
	for _, c := range candidates {
		ch, err := w.getOrCreateChild(c)
		if err != nil {
			lastErr = err
			continue
		}
		mdCopy := *md
		pc, err := ch.ListenPacketContext(ctx, &mdCopy)
		if err == nil {
			return pc, nil
		}
		lastErr = err
	}
	return nil, fmt.Errorf("wireguard %s udp failed: %w", w.outerHost, lastErr)
}

// Metadata & lifecycle delegation to base C.ProxyAdapter.
func (w *dualStackWG) Name() string                      { return w.base.Name() }
func (w *dualStackWG) Type() C.AdapterType               { return w.base.Type() }
func (w *dualStackWG) Addr() string                      { return w.base.Addr() }
func (w *dualStackWG) SupportUDP() bool                  { return w.base.SupportUDP() }
func (w *dualStackWG) SupportUOT() bool                  { return w.base.SupportUOT() }
func (w *dualStackWG) ProxyInfo() C.ProxyInfo            { return w.base.ProxyInfo() }
func (w *dualStackWG) MarshalJSON() ([]byte, error)      { return w.base.MarshalJSON() }
func (w *dualStackWG) IsL3Protocol(m *C.Metadata) bool   { return w.base.IsL3Protocol(m) }
func (w *dualStackWG) Unwrap(m *C.Metadata, t bool) C.Proxy { return w.base.Unwrap(m, t) }

func (w *dualStackWG) Close() error {
	var toClose []C.ProxyAdapter
	w.mu.Lock()
	if w.closed {
		w.mu.Unlock()
		return nil
	}
	w.closed = true
	w.activeAddr = netip.Addr{}
	w.activeChild = nil
	for k, ch := range w.children {
		toClose = append(toClose, ch)
		delete(w.children, k)
	}
	w.mu.Unlock()

	for _, ch := range toClose {
		_ = ch.Close()
	}
	return w.base.Close()
}

func stringVal(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	return ""
}

func deepCopyMap(m map[string]any) map[string]any {
	if m == nil {
		return nil
	}
	out := make(map[string]any, len(m))
	for k, v := range m {
		out[k] = deepCopyValue(v)
	}
	return out
}

func deepCopyValue(v any) any {
	switch x := v.(type) {
	case map[string]any:
		return deepCopyMap(x)
	case []any:
		cp := make([]any, len(x))
		for i := range x {
			cp[i] = deepCopyValue(x[i])
		}
		return cp
	default:
		return v
	}
}
