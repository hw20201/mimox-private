package wgcore

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"runtime"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mipstack"
	M "github.com/metacubex/sing/common/metadata"
	N "github.com/metacubex/sing/common/network"
	"github.com/metacubex/wireguard-go/conn"
	"github.com/metacubex/wireguard-go/device"
	"golang.org/x/crypto/curve25519"
)

type wgKeyPair struct {
	privB64 string
	pubB64  string
	privHex string
	pubHex  string
}

func generateKeyPair(t *testing.T) wgKeyPair {
	t.Helper()
	var priv [32]byte
	if _, err := rand.Read(priv[:]); err != nil {
		t.Fatalf("rand: %v", err)
	}
	// Standard Curve25519 clamping
	priv[0] &= 248
	priv[31] &= 127
	priv[31] |= 64

	var pub [32]byte
	curve25519.ScalarBaseMult(&pub, &priv)
	return wgKeyPair{
		privB64: base64.StdEncoding.EncodeToString(priv[:]),
		pubB64:  base64.StdEncoding.EncodeToString(pub[:]),
		privHex: hex.EncodeToString(priv[:]),
		pubHex:  hex.EncodeToString(pub[:]),
	}
}

// trackingDialer wraps real UDP dialing so tests can verify outer sockets are
// actually created and closed when the Tunnel closes or fails initialization.
type trackingDialer struct {
	mu      sync.Mutex
	opened  atomic.Int32
	closed  atomic.Int32
	conns   []*trackedConn
}

type trackedConn struct {
	net.Conn
	onClose func()
	once    sync.Once
}

func (c *trackedConn) Close() error {
	c.once.Do(c.onClose)
	return c.Conn.Close()
}

func (d *trackingDialer) DialContext(ctx context.Context, network string, destination M.Socksaddr) (net.Conn, error) {
	var nd net.Dialer
	c, err := nd.DialContext(ctx, network, destination.String())
	if err != nil {
		return nil, err
	}
	d.opened.Add(1)
	tc := &trackedConn{
		Conn:    c,
		onClose: func() { d.closed.Add(1) },
	}
	d.mu.Lock()
	d.conns = append(d.conns, tc)
	d.mu.Unlock()
	return tc, nil
}

func (d *trackingDialer) ListenPacket(ctx context.Context, destination M.Socksaddr) (net.PacketConn, error) {
	var lc net.ListenConfig
	return lc.ListenPacket(ctx, "udp", destination.String())
}

// realWGServer runs a genuine wireguard-go Device + mipstack IP stack on localhost,
// serving real TCP Echo (port 9001) and UDP Echo (port 9002) inside the tunnel.
type realWGServer struct {
	dev       *device.Device
	tunDev    *ipStackTunDevice
	stack     *mipstack.Stack
	endpoint  netip.AddrPort
	tcpLn     net.Listener
	udpPC     net.PacketConn
	logClosed atomic.Bool
	closeOnce sync.Once
	wg        sync.WaitGroup
}

func startRealWGServer(t *testing.T, serverKeys, clientKeys wgKeyPair, serverPrefix, clientAllowed netip.Prefix) *realWGServer {
	t.Helper()

	srv := &realWGServer{}
	t.Cleanup(func() { srv.logClosed.Store(true) })

	stack, err := mipstack.New(mipstack.Config{
		LocalAddresses: []netip.Prefix{serverPrefix},
		MTU:            1280,
	})
	if err != nil {
		t.Fatalf("server mipstack.New: %v", err)
	}
	if err := stack.Start(); err != nil {
		_ = stack.Close()
		t.Fatalf("server mipstack.Start: %v", err)
	}
	tunDev := newIPStackTunDevice(stack)
	bind := conn.NewDefaultBind()
	logger := &device.Logger{
		Verbosef: func(format string, args ...any) {
			if !srv.logClosed.Load() {
				t.Logf("[wg-server] "+format, args...)
			}
		},
		Errorf: func(format string, args ...any) {
			if !srv.logClosed.Load() {
				t.Logf("[wg-server][ERR] "+format, args...)
			}
		},
	}
	dev := device.NewDevice(tunDev, bind, logger, 0)

	uapi := fmt.Sprintf("private_key=%s\nlisten_port=0\npublic_key=%s\nallowed_ip=%s\n",
		serverKeys.privHex, clientKeys.pubHex, clientAllowed.String())
	if err := dev.IpcSet(uapi); err != nil {
		dev.Close()
		t.Fatalf("server IpcSet: %v", err)
	}
	tunDev.Up()
	if err := dev.Up(); err != nil {
		dev.Close()
		t.Fatalf("server dev.Up: %v", err)
	}

	// Discover actual assigned UDP listen port from server UAPI.
	raw, err := dev.IpcGet()
	if err != nil {
		dev.Close()
		t.Fatalf("server IpcGet: %v", err)
	}
	var listenPort uint16
	for _, line := range splitLines(raw) {
		if len(line) > 12 && line[:12] == "listen_port=" {
			var p int
			_, _ = fmt.Sscanf(line[12:], "%d", &p)
			listenPort = uint16(p)
		}
	}
	if listenPort == 0 {
		dev.Close()
		t.Fatalf("server did not report listen_port in UAPI:\n%s", raw)
	}

	serverIP := serverPrefix.Addr().Unmap()
	tcpLn, err := stack.ListenTCP(context.Background(), "tcp", netip.AddrPortFrom(serverIP, 9001))
	if err != nil {
		dev.Close()
		t.Fatalf("server ListenTCP: %v", err)
	}
	udpPC, err := stack.ListenUDP(context.Background(), "udp", netip.AddrPortFrom(serverIP, 9002))
	if err != nil {
		_ = tcpLn.Close()
		dev.Close()
		t.Fatalf("server ListenUDP: %v", err)
	}

	srv.dev = dev
	srv.tunDev = tunDev
	srv.stack = stack
	srv.endpoint = netip.AddrPortFrom(netip.MustParseAddr("127.0.0.1"), listenPort)
	srv.tcpLn = tcpLn
	srv.udpPC = udpPC

	// TCP echo loop
	srv.wg.Add(1)
	go func() {
		defer srv.wg.Done()
		for {
			c, err := tcpLn.Accept()
			if err != nil {
				return
			}
			srv.wg.Add(1)
			go func(conn net.Conn) {
				defer srv.wg.Done()
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}(c)
		}
	}()

	// UDP echo loop
	srv.wg.Add(1)
	go func() {
		defer srv.wg.Done()
		buf := make([]byte, 2048)
		for {
			n, addr, err := udpPC.ReadFrom(buf)
			if err != nil {
				return
			}
			_, _ = udpPC.WriteTo(buf[:n], addr)
		}
	}()

	return srv
}

func (s *realWGServer) Close() {
	s.closeOnce.Do(func() {
		s.logClosed.Store(true)
		_ = s.tcpLn.Close()
		_ = s.udpPC.Close()
		s.dev.Close()
		_ = s.tunDev.Close()
		s.wg.Wait()
	})
}

func splitLines(s string) []string {
	var out []string
	start := 0
	for i := 0; i < len(s); i++ {
		if s[i] == '\n' {
			out = append(out, s[start:i])
			start = i + 1
		}
	}
	if start < len(s) {
		out = append(out, s[start:])
	}
	return out
}

func TestTunnel_RealHandshakeTCPEchoUDPEcho(t *testing.T) {
	serverKeys := generateKeyPair(t)
	clientKeys := generateKeyPair(t)

	serverPrefix := netip.MustParsePrefix("10.200.0.1/24")
	clientPrefix := netip.MustParsePrefix("10.200.0.2/24")
	srv := startRealWGServer(t, serverKeys, clientKeys, serverPrefix, netip.MustParsePrefix("10.200.0.2/32"))
	defer srv.Close()

	var clientLogDone atomic.Bool
	t.Cleanup(func() { clientLogDone.Store(true) })
	dialer := &trackingDialer{}
	tun, err := NewTunnel(Config{
		Name:          "p0-real-wg",
		Endpoint:      srv.endpoint,
		LocalPrefixes: []netip.Prefix{clientPrefix},
		AllowedIPs:    []netip.Prefix{netip.MustParsePrefix("10.200.0.0/24")},
		PrivateKey:    clientKeys.privB64,
		PublicKey:     serverKeys.pubB64,
		MTU:           1280,
		OuterDialer:   dialer,
		Verbosef: func(format string, args ...any) {
			if !clientLogDone.Load() {
				t.Logf("[wg-client] "+format, args...)
			}
		},
		Errorf: func(format string, args ...any) {
			if !clientLogDone.Load() {
				t.Logf("[wg-client][ERR] "+format, args...)
			}
		},
	})
	if err != nil {
		t.Fatalf("NewTunnel: %v", err)
	}
	if err := tun.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}

	// 1. Real TCP Echo across real Noise_IKpsk2 WireGuard tunnel.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	tcpConn, err := tun.DialTCP(ctx, netip.AddrPortFrom(serverPrefix.Addr(), 9001))
	if err != nil {
		t.Fatalf("DialTCP over real WireGuard failed: %v", err)
	}
	const tcpMsg = "hello-mimox-p0-wireguard-tcp"
	if _, err := tcpConn.Write([]byte(tcpMsg)); err != nil {
		t.Fatalf("tcp write: %v", err)
	}
	reply := make([]byte, len(tcpMsg))
	if _, err := io.ReadFull(tcpConn, reply); err != nil {
		t.Fatalf("tcp read: %v", err)
	}
	if string(reply) != tcpMsg {
		t.Fatalf("tcp echo got %q, want %q", string(reply), tcpMsg)
	}
	_ = tcpConn.Close()

	// 2. Real UDP Echo across the exact same WireGuard Device & mipstack.
	udpPC, err := tun.ListenUDP(ctx)
	if err != nil {
		t.Fatalf("ListenUDP over real WireGuard failed: %v", err)
	}
	const udpMsg = "hello-mimox-p0-wireguard-udp"
	udpTarget := net.UDPAddrFromAddrPort(netip.AddrPortFrom(serverPrefix.Addr(), 9002))
	if _, err := udpPC.WriteTo([]byte(udpMsg), udpTarget); err != nil {
		t.Fatalf("udp write: %v", err)
	}
	_ = udpPC.SetReadDeadline(time.Now().Add(3 * time.Second))
	ubuf := make([]byte, 256)
	n, from, err := udpPC.ReadFrom(ubuf)
	if err != nil {
		t.Fatalf("udp read: %v", err)
	}
	if string(ubuf[:n]) != udpMsg {
		t.Fatalf("udp echo got %q from %v, want %q", string(ubuf[:n]), from, udpMsg)
	}
	_ = udpPC.Close()

	// 3. Verify real handshake & traffic counters via IpcGet().
	st, err := tun.IpcGet()
	if err != nil {
		t.Fatalf("IpcGet: %v", err)
	}
	t.Logf("IpcGet PeerStatus: endpoint=%s last_handshake_sec=%d rx=%d tx=%d allowed_ips=%v",
		st.Endpoint, st.LastHandshakeSec, st.RxBytes, st.TxBytes, st.AllowedIPs)
	if st.LastHandshakeSec <= 0 {
		t.Fatalf("expected LastHandshakeSec > 0 after real Noise handshake, got %d", st.LastHandshakeSec)
	}
	if st.RxBytes == 0 || st.TxBytes == 0 {
		t.Fatalf("expected non-zero rx/tx bytes, got rx=%d tx=%d", st.RxBytes, st.TxBytes)
	}
	if st.Endpoint != srv.endpoint.String() {
		t.Fatalf("endpoint=%q, want %q", st.Endpoint, srv.endpoint.String())
	}
	if len(st.AllowedIPs) != 1 || st.AllowedIPs[0] != "10.200.0.0/24" {
		t.Fatalf("allowed_ips=%v, want [10.200.0.0/24]", st.AllowedIPs)
	}

	// 4. Close and verify outer UDP socket is actually closed.
	if err := tun.Close(); err != nil {
		t.Fatalf("Close: %v", err)
	}
	if opened, closed := dialer.opened.Load(), dialer.closed.Load(); opened == 0 || closed != opened {
		t.Fatalf("outer UDP socket leak: opened=%d closed=%d", opened, closed)
	}
}

func TestTunnel_InitFailureCleansUpAllResources(t *testing.T) {
	serverKeys := generateKeyPair(t)
	clientKeys := generateKeyPair(t)
	dialer := &trackingDialer{}

	tun, err := NewTunnel(Config{
		Name:          "p0-init-fail",
		Endpoint:      netip.MustParseAddrPort("127.0.0.1:51820"),
		LocalPrefixes: []netip.Prefix{netip.MustParsePrefix("10.201.0.2/24")},
		AllowedIPs:    []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0")},
		PrivateKey:    clientKeys.privB64,
		PublicKey:     serverKeys.pubB64,
		MTU:           1280,
		OuterDialer:   dialer,
	})
	if err != nil {
		t.Fatalf("NewTunnel: %v", err)
	}

	var capturedDev *device.Device
	tun.ipcSetHook = func(dev *device.Device, uapi string) error {
		capturedDev = dev
		// Inject a real UAPI failure after Device, Stack, and Bind are constructed.
		return errors.New("injected uapi failure")
	}

	err = tun.Start()
	if err == nil {
		t.Fatal("expected Start() to fail when IpcSet fails")
	}
	if capturedDev == nil {
		t.Fatal("expected Device to be constructed before hook failure")
	}
	// Device must already be closed: Wait() must return immediately.
	select {
	case <-capturedDev.Wait():
	case <-time.After(2 * time.Second):
		t.Fatal("wireguard-go Device was not closed after init failure")
	}
	// Any opened outer UDP sockets must be closed.
	if opened, closed := dialer.opened.Load(), dialer.closed.Load(); closed != opened {
		t.Fatalf("outer UDP sockets leaked on init failure: opened=%d closed=%d", opened, closed)
	}
	// Internal handles must remain clean so failed Start didn't leave half-started state.
	if _, err := tun.IpcGet(); !errors.Is(err, ErrNotStarted) {
		t.Fatalf("IpcGet after failed Start got %v, want ErrNotStarted", err)
	}
}

func TestTunnel_CloseLifecycleAndRace(t *testing.T) {
	baseGoroutines := runtime.NumGoroutine()

	serverKeys := generateKeyPair(t)
	clientKeys := generateKeyPair(t)
	serverPrefix := netip.MustParsePrefix("10.202.0.1/24")
	clientPrefix := netip.MustParsePrefix("10.202.0.2/24")
	srv := startRealWGServer(t, serverKeys, clientKeys, serverPrefix, netip.MustParsePrefix("10.202.0.2/32"))
	defer srv.Close()

	dialer := &trackingDialer{}
	tun, err := NewTunnel(Config{
		Name:          "p0-race",
		Endpoint:      srv.endpoint,
		LocalPrefixes: []netip.Prefix{clientPrefix},
		AllowedIPs:    DefaultAllowedIPs([]netip.Prefix{clientPrefix}),
		PrivateKey:    clientKeys.privB64,
		PublicKey:     serverKeys.pubB64,
		MTU:           1280,
		OuterDialer:   dialer,
	})
	if err != nil {
		t.Fatalf("NewTunnel: %v", err)
	}
	if err := tun.Start(); err != nil {
		t.Fatalf("Start: %v", err)
	}

	// Establish an active TCP connection first so real traffic is flowing.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	c, err := tun.DialTCP(ctx, netip.AddrPortFrom(serverPrefix.Addr(), 9001))
	if err != nil {
		t.Fatalf("initial DialTCP: %v", err)
	}
	if _, err := c.Write([]byte("ping")); err != nil {
		t.Fatalf("write: %v", err)
	}
	buf := make([]byte, 4)
	if _, err := io.ReadFull(c, buf); err != nil {
		t.Fatalf("read: %v", err)
	}

	// Hammer concurrent IpcGet, DialTCP, ListenUDP, and repeated Close under -race.
	var wg sync.WaitGroup
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 20; j++ {
				_, _ = tun.IpcGet()
			}
		}()
	}
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			dctx, dcancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer dcancel()
			if conn, err := tun.DialTCP(dctx, netip.AddrPortFrom(serverPrefix.Addr(), 9001)); err == nil {
				_ = conn.Close()
			}
			if pc, err := tun.ListenUDP(dctx); err == nil {
				_ = pc.Close()
			}
		}()
	}
	// Repeated concurrent Close calls.
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			time.Sleep(5 * time.Millisecond)
			_ = tun.Close()
		}()
	}
	wg.Wait()
	_ = c.Close()

	// Idempotent Close after everything finished.
	if err := tun.Close(); err != nil {
		t.Fatalf("repeated Close: %v", err)
	}

	// Post-close operations must all be rejected cleanly with ErrClosed.
	if _, err := tun.IpcGet(); !errors.Is(err, ErrClosed) {
		t.Fatalf("post-close IpcGet got %v, want ErrClosed", err)
	}
	if _, err := tun.DialTCP(context.Background(), netip.AddrPortFrom(serverPrefix.Addr(), 9001)); !errors.Is(err, ErrClosed) {
		t.Fatalf("post-close DialTCP got %v, want ErrClosed", err)
	}
	if _, err := tun.ListenUDP(context.Background()); !errors.Is(err, ErrClosed) {
		t.Fatalf("post-close ListenUDP got %v, want ErrClosed", err)
	}
	if err := tun.Start(); !errors.Is(err, ErrClosed) {
		t.Fatalf("post-close Start got %v, want ErrClosed", err)
	}

	// Primary lifecycle proof: outer UDP sockets all closed.
	if opened, closed := dialer.opened.Load(), dialer.closed.Load(); opened == 0 || closed != opened {
		t.Fatalf("outer UDP socket leak after Close: opened=%d closed=%d", opened, closed)
	}

	// Secondary observation: after both client and server close, goroutines settle back to baseline.
	srv.Close()
	time.Sleep(150 * time.Millisecond)
	afterGoroutines := runtime.NumGoroutine()
	t.Logf("goroutines: before=%d after_close=%d", baseGoroutines, afterGoroutines)
}

func TestTunnel_ValidationAndDefaultAllowedIPs(t *testing.T) {
	k := generateKeyPair(t)
	d := N.SystemDialer

	// DefaultAllowedIPs matches Mihomo single-peer local-address rules.
	v4Def := DefaultAllowedIPs([]netip.Prefix{netip.MustParsePrefix("10.0.0.2/24")})
	if len(v4Def) != 1 || v4Def[0] != netip.MustParsePrefix("0.0.0.0/0") {
		t.Fatalf("v4 DefaultAllowedIPs=%v", v4Def)
	}
	dualDef := DefaultAllowedIPs([]netip.Prefix{
		netip.MustParsePrefix("10.0.0.2/24"),
		netip.MustParsePrefix("fd00::2/64"),
	})
	if len(dualDef) != 2 {
		t.Fatalf("dual DefaultAllowedIPs=%v", dualDef)
	}

	// Invalid configs rejected upfront.
	cases := []struct {
		name string
		cfg  Config
	}{
		{"invalid endpoint", Config{LocalPrefixes: []netip.Prefix{netip.MustParsePrefix("10.0.0.2/32")}, AllowedIPs: v4Def, PrivateKey: k.privB64, PublicKey: k.pubB64, OuterDialer: d}},
		{"missing allowed-ips", Config{Endpoint: netip.MustParseAddrPort("127.0.0.1:51820"), LocalPrefixes: []netip.Prefix{netip.MustParsePrefix("10.0.0.2/32")}, PrivateKey: k.privB64, PublicKey: k.pubB64, OuterDialer: d}},
		{"bad key", Config{Endpoint: netip.MustParseAddrPort("127.0.0.1:51820"), LocalPrefixes: []netip.Prefix{netip.MustParsePrefix("10.0.0.2/32")}, AllowedIPs: v4Def, PrivateKey: "not-base64", PublicKey: k.pubB64, OuterDialer: d}},
		{"bad keepalive", Config{Endpoint: netip.MustParseAddrPort("127.0.0.1:51820"), LocalPrefixes: []netip.Prefix{netip.MustParsePrefix("10.0.0.2/32")}, AllowedIPs: v4Def, PrivateKey: k.privB64, PublicKey: k.pubB64, PersistentKeepalive: 70000, OuterDialer: d}},
	}
	for _, tc := range cases {
		if _, err := NewTunnel(tc.cfg); err == nil {
			t.Fatalf("%s: expected validation error, got nil", tc.name)
		}
	}
}
