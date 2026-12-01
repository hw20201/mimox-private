// Package wgcore implements a standalone, Mihomo-independent single-peer
// WireGuard tunnel built directly on wireguard-go, sing-wireguard, and mipstack.
//
// P0 scope: single peer, single Device, single ClientBind (fixed Reserved),
// single mipstack IP stack, fixed IP literal Endpoint, pre-validated UAPI
// configuration (including native AllowedIPs), IpcGet() status inspection,
// TCP/UDP data path, and race-free Close() lifecycle.
package wgcore

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mipstack"
	wireguard "github.com/metacubex/sing-wireguard"
	E "github.com/metacubex/sing/common/exceptions"
	N "github.com/metacubex/sing/common/network"
	"github.com/metacubex/wireguard-go/device"
	"github.com/metacubex/wireguard-go/tun"
)

const (
	// DefaultMTU matches Mihomo's built-in fallback when MTU is omitted.
	DefaultMTU = 1408
)

var (
	// ErrClosed is returned when an operation is attempted on a closed Tunnel.
	ErrClosed = errors.New("wgcore: tunnel is closed")
	// ErrNotStarted is returned by IpcGet before the tunnel has been started.
	ErrNotStarted = errors.New("wgcore: tunnel is not started")
	// ErrUnsupportedOption signals a WireGuard option intentionally outside P0 scope.
	ErrUnsupportedOption = errors.New("wgcore: unsupported option in P0")
)

// Config holds normalized, fixed-endpoint single-peer WireGuard parameters.
type Config struct {
	Name                 string
	Endpoint             netip.AddrPort
	LocalPrefixes        []netip.Prefix
	AllowedIPs           []netip.Prefix
	PrivateKey           string // base64-encoded 32-byte Curve25519 private key
	PublicKey            string // base64-encoded 32-byte Curve25519 public key
	PreSharedKey         string // optional base64-encoded 32-byte PSK
	Reserved             [3]uint8
	MTU                  int
	Workers              int
	PersistentKeepalive  int
	CongestionController string
	OuterDialer          N.Dialer
	Verbosef             func(format string, args ...any)
	Errorf               func(format string, args ...any)
}

// PeerStatus is a snapshot parsed from wireguard-go's UAPI IpcGet().
type PeerStatus struct {
	PublicKey           string
	Endpoint            string
	LastHandshakeSec    int64
	LastHandshakeNsec   int64
	RxBytes             uint64
	TxBytes             uint64
	PersistentKeepalive int
	AllowedIPs          []string
}

// LastHandshakeTime returns the peer's last handshake wall time, or zero if never handshaked.
func (s PeerStatus) LastHandshakeTime() time.Time {
	if s.LastHandshakeSec == 0 && s.LastHandshakeNsec == 0 {
		return time.Time{}
	}
	return time.Unix(s.LastHandshakeSec, s.LastHandshakeNsec)
}

// Tunnel owns a single WireGuard device, sing-wireguard ClientBind, and mipstack IP stack.
type Tunnel struct {
	cfg           Config
	privKeyHex    string
	pubKeyHex     string
	pskHex        string
	allowedIPs    []netip.Prefix
	localPrefixes []netip.Prefix
	mtu           uint32

	opMu      sync.RWMutex
	started   bool
	closed    bool
	runCtx    context.Context
	runCancel context.CancelFunc
	dev       *device.Device
	bind      *wireguard.ClientBind
	stack     *mipstack.Stack
	tunDev    *ipStackTunDevice

	closeOnce sync.Once
	// Test hook invoked right before/instead of dev.IpcSet; nil in production.
	ipcSetHook func(dev *device.Device, uapi string) error
}

// DefaultAllowedIPs derives WireGuard native default AllowedIPs from local prefixes,
// matching Mihomo's single-peer genIpcConf() semantics.
func DefaultAllowedIPs(localPrefixes []netip.Prefix) []netip.Prefix {
	var has4, has6 bool
	for _, p := range localPrefixes {
		if !p.IsValid() {
			continue
		}
		if p.Addr().Unmap().Is4() {
			has4 = true
		} else {
			has6 = true
		}
	}
	out := make([]netip.Prefix, 0, 2)
	if has4 {
		out = append(out, netip.MustParsePrefix("0.0.0.0/0"))
	}
	if has6 {
		out = append(out, netip.MustParsePrefix("::/0"))
	}
	return out
}

// NewTunnel validates cfg and returns a ready-to-start single-peer Tunnel.
func NewTunnel(cfg Config) (*Tunnel, error) {
	if !cfg.Endpoint.IsValid() || cfg.Endpoint.Port() == 0 {
		return nil, fmt.Errorf("wgcore: invalid fixed endpoint %q", cfg.Endpoint)
	}
	cfg.Endpoint = netip.AddrPortFrom(cfg.Endpoint.Addr().Unmap(), cfg.Endpoint.Port())

	if len(cfg.LocalPrefixes) == 0 {
		return nil, errors.New("wgcore: missing local address prefixes")
	}
	localPrefixes := make([]netip.Prefix, 0, len(cfg.LocalPrefixes))
	for _, p := range cfg.LocalPrefixes {
		if !p.IsValid() {
			return nil, fmt.Errorf("wgcore: invalid local prefix %q", p)
		}
		localPrefixes = append(localPrefixes, netip.PrefixFrom(p.Addr().Unmap(), p.Bits()))
	}

	if len(cfg.AllowedIPs) == 0 {
		return nil, errors.New("wgcore: missing allowed-ips")
	}
	allowedIPs := make([]netip.Prefix, 0, len(cfg.AllowedIPs))
	for _, p := range cfg.AllowedIPs {
		if !p.IsValid() {
			return nil, fmt.Errorf("wgcore: invalid allowed-ip prefix %q", p)
		}
		allowedIPs = append(allowedIPs, netip.PrefixFrom(p.Addr().Unmap(), p.Bits()))
	}

	privHex, err := decodeKeyBase64ToHex("private-key", cfg.PrivateKey)
	if err != nil {
		return nil, err
	}
	pubHex, err := decodeKeyBase64ToHex("public-key", cfg.PublicKey)
	if err != nil {
		return nil, err
	}
	var pskHex string
	if strings.TrimSpace(cfg.PreSharedKey) != "" {
		pskHex, err = decodeKeyBase64ToHex("pre-shared-key", cfg.PreSharedKey)
		if err != nil {
			return nil, err
		}
	}

	if cfg.PersistentKeepalive < 0 || cfg.PersistentKeepalive > 65535 {
		return nil, fmt.Errorf("wgcore: invalid persistent-keepalive %d", cfg.PersistentKeepalive)
	}

	cc := strings.ToLower(strings.TrimSpace(cfg.CongestionController))
	switch cc {
	case "", mipstack.CongestionControlCUBIC, mipstack.CongestionControlReno, mipstack.CongestionControlBBR, mipstack.CongestionControlBBR3:
		cfg.CongestionController = cc
	default:
		return nil, fmt.Errorf("wgcore: invalid congestion-controller %q", cfg.CongestionController)
	}

	if cfg.OuterDialer == nil {
		return nil, errors.New("wgcore: outer dialer is required")
	}

	mtu := cfg.MTU
	if mtu <= 0 {
		mtu = DefaultMTU
	}
	if mtu < 1280 || mtu > 65535 {
		return nil, fmt.Errorf("wgcore: invalid mtu %d", mtu)
	}

	return &Tunnel{
		cfg:           cfg,
		privKeyHex:    privHex,
		pubKeyHex:     pubHex,
		pskHex:        pskHex,
		allowedIPs:    allowedIPs,
		localPrefixes: localPrefixes,
		mtu:           uint32(mtu),
	}, nil
}

// Start initializes the single mipstack IP stack, sing-wireguard ClientBind,
// and wireguard-go Device. Calling Start multiple times is idempotent.
// If any step fails, all partially created resources are closed cleanly.
func (t *Tunnel) Start() error {
	t.opMu.Lock()
	defer t.opMu.Unlock()
	return t.startLocked()
}

func (t *Tunnel) startLocked() error {
	if t.closed {
		return ErrClosed
	}
	if t.started {
		return nil
	}

	stack, err := mipstack.New(mipstack.Config{
		LocalAddresses: t.localPrefixes,
		MTU:            t.mtu,
		TCP: mipstack.TCPSocketDefaults{
			CongestionControl: t.cfg.CongestionController,
			KeepAlive:         true,
			KeepAliveConfig: mipstack.KeepAliveConfig{
				Idle:     15 * time.Second,
				Interval: 15 * time.Second,
				Count:    9,
			},
		},
		IP: mipstack.IPSocketDefaults{
			IPHeaderIncludedOnRead:  true,
			IPHeaderIncludedOnWrite: true,
		},
	})
	if err != nil {
		return fmt.Errorf("wgcore: create mipstack: %w", err)
	}
	if err := stack.Start(); err != nil {
		_ = stack.Close()
		return fmt.Errorf("wgcore: start mipstack: %w", err)
	}

	tunDev := newIPStackTunDevice(stack)
	runCtx, runCancel := context.WithCancel(context.Background())

	// Pass fixed Reserved once at ClientBind construction; never mutate
	// reservedForEndpoint at runtime (sing-wireguard reads that map without locks).
	bind := wireguard.NewClientBind(
		runCtx,
		tunnelErrorHandler{name: t.cfg.Name, errf: t.cfg.Errorf},
		t.cfg.OuterDialer,
		true,
		t.cfg.Endpoint,
		t.cfg.Reserved,
	)
	if bind == nil {
		runCancel()
		_ = tunDev.Close()
		return errors.New("wgcore: failed to create client bind")
	}

	logger := &device.Logger{
		Verbosef: func(format string, args ...any) {
			if t.cfg.Verbosef != nil {
				t.cfg.Verbosef(format, args...)
			}
		},
		Errorf: func(format string, args ...any) {
			if t.cfg.Errorf != nil {
				t.cfg.Errorf(format, args...)
			}
		},
	}

	dev := device.NewDevice(tunDev, bind, logger, t.cfg.Workers)
	uapi := t.buildUAPI()

	var ipcErr error
	if t.ipcSetHook != nil {
		ipcErr = t.ipcSetHook(dev, uapi)
	} else {
		ipcErr = dev.IpcSet(uapi)
	}
	if ipcErr != nil {
		runCancel()
		dev.Close()
		_ = bind.Close()
		_ = tunDev.Close()
		return fmt.Errorf("wgcore: configure device uapi: %w", ipcErr)
	}

	tunDev.Up()
	if err := dev.Up(); err != nil {
		runCancel()
		dev.Close()
		_ = bind.Close()
		_ = tunDev.Close()
		return fmt.Errorf("wgcore: bring device up: %w", err)
	}

	t.runCtx = runCtx
	t.runCancel = runCancel
	t.stack = stack
	t.tunDev = tunDev
	t.bind = bind
	t.dev = dev
	t.started = true
	return nil
}

func (t *Tunnel) ensureStarted() (*mipstack.Stack, context.Context, error) {
	t.opMu.RLock()
	if t.closed {
		t.opMu.RUnlock()
		return nil, nil, ErrClosed
	}
	if t.started {
		s, ctx := t.stack, t.runCtx
		t.opMu.RUnlock()
		return s, ctx, nil
	}
	t.opMu.RUnlock()

	t.opMu.Lock()
	defer t.opMu.Unlock()
	if err := t.startLocked(); err != nil {
		return nil, nil, err
	}
	return t.stack, t.runCtx, nil
}

// DialTCP opens a TCP connection through the WireGuard userspace IP stack.
func (t *Tunnel) DialTCP(ctx context.Context, dst netip.AddrPort) (net.Conn, error) {
	if !dst.IsValid() {
		return nil, fmt.Errorf("wgcore: invalid tcp destination %q", dst)
	}
	stack, runCtx, err := t.ensureStarted()
	if err != nil {
		return nil, err
	}
	dialCtx, cancel := mergeCancel(ctx, runCtx)
	defer cancel()
	return stack.DialTCP(dialCtx, "tcp", netip.AddrPort{}, netip.AddrPortFrom(dst.Addr().Unmap(), dst.Port()))
}

// ListenUDP opens a wildcard UDP PacketConn on the WireGuard userspace IP stack.
func (t *Tunnel) ListenUDP(ctx context.Context) (net.PacketConn, error) {
	stack, runCtx, err := t.ensureStarted()
	if err != nil {
		return nil, err
	}
	dialCtx, cancel := mergeCancel(ctx, runCtx)
	defer cancel()
	return stack.ListenUDP(dialCtx, "udp", netip.AddrPort{})
}

// IpcGet queries wireguard-go's live UAPI state and returns the single peer's status.
// Safe for concurrent calls and coordinated with Close() via opMu.
func (t *Tunnel) IpcGet() (PeerStatus, error) {
	t.opMu.RLock()
	defer t.opMu.RUnlock()
	if t.closed {
		return PeerStatus{}, ErrClosed
	}
	if !t.started || t.dev == nil {
		return PeerStatus{}, ErrNotStarted
	}
	raw, err := t.dev.IpcGet()
	if err != nil {
		return PeerStatus{}, fmt.Errorf("wgcore: ipc get: %w", err)
	}
	return ParsePeerStatus(raw)
}

// Close shuts down the WireGuard Device, ClientBind, and mipstack IP stack.
// Safe to call concurrently or repeatedly; cancels in-flight dials and waits
// for any in-flight IpcGet() before closing the Device.
func (t *Tunnel) Close() error {
	t.opMu.Lock()
	t.closed = true
	cancel := t.runCancel
	dev := t.dev
	bind := t.bind
	tunDev := t.tunDev
	t.dev = nil
	t.bind = nil
	t.stack = nil
	t.tunDev = nil
	t.started = false
	t.opMu.Unlock()

	t.closeOnce.Do(func() {
		if cancel != nil {
			cancel()
		}
		if dev != nil {
			dev.Close()
		}
		if bind != nil {
			_ = bind.Close()
		}
		if tunDev != nil {
			_ = tunDev.Close()
		}
	})
	return nil
}

// Endpoint returns the tunnel's fixed outer endpoint.
func (t *Tunnel) Endpoint() netip.AddrPort {
	return t.cfg.Endpoint
}

func (t *Tunnel) buildUAPI() string {
	var b strings.Builder
	b.WriteString("private_key=")
	b.WriteString(t.privKeyHex)
	b.WriteByte('\n')
	b.WriteString("public_key=")
	b.WriteString(t.pubKeyHex)
	b.WriteByte('\n')
	b.WriteString("endpoint=")
	b.WriteString(t.cfg.Endpoint.String())
	b.WriteByte('\n')
	if t.pskHex != "" {
		b.WriteString("preshared_key=")
		b.WriteString(t.pskHex)
		b.WriteByte('\n')
	}
	for _, p := range t.allowedIPs {
		b.WriteString("allowed_ip=")
		b.WriteString(p.String())
		b.WriteByte('\n')
	}
	if t.cfg.PersistentKeepalive > 0 {
		b.WriteString("persistent_keepalive_interval=")
		b.WriteString(strconv.Itoa(t.cfg.PersistentKeepalive))
		b.WriteByte('\n')
	}
	return b.String()
}

// ParsePeerStatus parses the first peer block from wireguard-go's UAPI IpcGet output.
func ParsePeerStatus(uapi string) (PeerStatus, error) {
	var st PeerStatus
	inPeer := false
	sc := bufio.NewScanner(strings.NewReader(uapi))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		if k == "public_key" {
			if inPeer {
				break // single peer: stop at second peer if any
			}
			inPeer = true
			st.PublicKey = v
			continue
		}
		if !inPeer {
			continue
		}
		switch k {
		case "endpoint":
			st.Endpoint = v
		case "last_handshake_time_sec":
			st.LastHandshakeSec, _ = strconv.ParseInt(v, 10, 64)
		case "last_handshake_time_nsec":
			st.LastHandshakeNsec, _ = strconv.ParseInt(v, 10, 64)
		case "rx_bytes":
			st.RxBytes, _ = strconv.ParseUint(v, 10, 64)
		case "tx_bytes":
			st.TxBytes, _ = strconv.ParseUint(v, 10, 64)
		case "persistent_keepalive_interval":
			st.PersistentKeepalive, _ = strconv.Atoi(v)
		case "allowed_ip":
			st.AllowedIPs = append(st.AllowedIPs, v)
		}
	}
	if !inPeer {
		return PeerStatus{}, errors.New("wgcore: no peer found in uapi output")
	}
	return st, nil
}

func decodeKeyBase64ToHex(field, raw string) (string, error) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return "", fmt.Errorf("wgcore: missing %s", field)
	}
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		return "", fmt.Errorf("wgcore: decode %s: %w", field, err)
	}
	if len(b) != 32 {
		return "", fmt.Errorf("wgcore: %s must decode to 32 bytes, got %d", field, len(b))
	}
	return hex.EncodeToString(b), nil
}

func mergeCancel(parent, extra context.Context) (context.Context, context.CancelFunc) {
	ctx, cancel := context.WithCancel(parent)
	stop := context.AfterFunc(extra, cancel)
	return ctx, func() {
		stop()
		cancel()
	}
}

type tunnelErrorHandler struct {
	name string
	errf func(format string, args ...any)
}

var _ E.Handler = tunnelErrorHandler{}

func (h tunnelErrorHandler) NewError(_ context.Context, err error) {
	if h.errf == nil || E.IsClosedOrCanceled(err) {
		return
	}
	h.errf("[wgcore](%s) %v", h.name, err)
}

// ipStackTunDevice adapts *mipstack.Stack to wireguard-go/tun.Device.
type ipStackTunDevice struct {
	*mipstack.Stack
	events    chan tun.Event
	closeOnce sync.Once
	closeErr  error
}

var _ tun.Device = (*ipStackTunDevice)(nil)

func newIPStackTunDevice(stack *mipstack.Stack) *ipStackTunDevice {
	return &ipStackTunDevice{
		Stack:  stack,
		events: make(chan tun.Event, 1),
	}
}

func (d *ipStackTunDevice) File() *os.File { return nil }

func (d *ipStackTunDevice) Events() <-chan tun.Event { return d.events }

func (d *ipStackTunDevice) Up() {
	select {
	case d.events <- tun.EventUp:
	default:
	}
}

func (d *ipStackTunDevice) Close() error {
	d.closeOnce.Do(func() {
		close(d.events)
		d.closeErr = d.Stack.Close()
	})
	return d.closeErr
}
