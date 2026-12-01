package wgbridge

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
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/metacubex/mihomo/adapter"
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/common/yaml"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	T "github.com/metacubex/mihomo/tunnel"
	"github.com/metacubex/mipstack"
	"github.com/metacubex/wireguard-go/conn"
	"github.com/metacubex/wireguard-go/device"
	"github.com/metacubex/wireguard-go/tun"
	"golang.org/x/crypto/curve25519"

	"github.com/seweratian/mimox/core/wgcore"
)

type keyPair struct {
	privB64, pubB64 string
	privHex, pubHex string
}

func genKeys(t *testing.T) keyPair {
	t.Helper()
	var priv [32]byte
	if _, err := rand.Read(priv[:]); err != nil {
		t.Fatal(err)
	}
	priv[0] &= 248
	priv[31] &= 127
	priv[31] |= 64
	var pub [32]byte
	curve25519.ScalarBaseMult(&pub, &priv)
	return keyPair{
		privB64: base64.StdEncoding.EncodeToString(priv[:]),
		pubB64:  base64.StdEncoding.EncodeToString(pub[:]),
		privHex: hex.EncodeToString(priv[:]),
		pubHex:  hex.EncodeToString(pub[:]),
	}
}

type srvTun struct {
	*mipstack.Stack
	events    chan tun.Event
	closeOnce sync.Once
}

func (s *srvTun) File() *os.File           { return nil }
func (s *srvTun) Events() <-chan tun.Event { return s.events }
func (s *srvTun) Close() error {
	var err error
	s.closeOnce.Do(func() {
		close(s.events)
		err = s.Stack.Close()
	})
	return err
}

type localWGServer struct {
	dev       *device.Device
	tunDev    *srvTun
	endpoint  netip.AddrPort
	tcpLn     net.Listener
	udpPC     net.PacketConn
	logClosed atomic.Bool
	wg        sync.WaitGroup
}

type peerEntry struct {
	pubHex  string
	allowed netip.Prefix
}

func startLocalWGServer(t *testing.T, srvKeys keyPair, srvPrefix netip.Prefix, peers []peerEntry) *localWGServer {
	t.Helper()
	s := &localWGServer{}
	t.Cleanup(func() { s.logClosed.Store(true) })
	stack, err := mipstack.New(mipstack.Config{
		LocalAddresses: []netip.Prefix{srvPrefix},
		MTU:            1280,
	})
	if err != nil {
		t.Fatalf("server mipstack.New: %v", err)
	}
	if err := stack.Start(); err != nil {
		_ = stack.Close()
		t.Fatalf("server mipstack.Start: %v", err)
	}
	tunDev := &srvTun{Stack: stack, events: make(chan tun.Event, 1)}
	logger := &device.Logger{
		Verbosef: func(format string, args ...any) {
			if !s.logClosed.Load() {
				t.Logf("[bridge-wg-srv] "+format, args...)
			}
		},
		Errorf: func(format string, args ...any) {
			if !s.logClosed.Load() {
				t.Logf("[bridge-wg-srv][ERR] "+format, args...)
			}
		},
	}
	dev := device.NewDevice(tunDev, conn.NewDefaultBind(), logger, 0)
	var uapi strings.Builder
	fmt.Fprintf(&uapi, "private_key=%s\nlisten_port=0\n", srvKeys.privHex)
	for _, p := range peers {
		fmt.Fprintf(&uapi, "public_key=%s\nallowed_ip=%s\n", p.pubHex, p.allowed.String())
	}
	if err := dev.IpcSet(uapi.String()); err != nil {
		dev.Close()
		t.Fatalf("server IpcSet: %v", err)
	}
	tunDev.events <- tun.EventUp
	if err := dev.Up(); err != nil {
		dev.Close()
		t.Fatalf("server Up: %v", err)
	}

	raw, err := dev.IpcGet()
	if err != nil {
		dev.Close()
		t.Fatalf("server IpcGet: %v", err)
	}
	var port uint16
	for _, line := range strings.Split(raw, "\n") {
		if rest, ok := strings.CutPrefix(strings.TrimSpace(line), "listen_port="); ok {
			var p int
			_, _ = fmt.Sscanf(rest, "%d", &p)
			port = uint16(p)
		}
	}
	if port == 0 {
		dev.Close()
		t.Fatalf("server listen_port=0:\n%s", raw)
	}

	ip := srvPrefix.Addr().Unmap()
	tcpLn, err := stack.ListenTCP(context.Background(), "tcp", netip.AddrPortFrom(ip, 9101))
	if err != nil {
		dev.Close()
		t.Fatalf("server ListenTCP: %v", err)
	}
	udpPC, err := stack.ListenUDP(context.Background(), "udp", netip.AddrPortFrom(ip, 9102))
	if err != nil {
		_ = tcpLn.Close()
		dev.Close()
		t.Fatalf("server ListenUDP: %v", err)
	}

	s.dev = dev
	s.tunDev = tunDev
	s.endpoint = netip.AddrPortFrom(netip.MustParseAddr("127.0.0.1"), port)
	s.tcpLn = tcpLn
	s.udpPC = udpPC
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		for {
			c, err := tcpLn.Accept()
			if err != nil {
				return
			}
			s.wg.Add(1)
			go func(nc net.Conn) {
				defer s.wg.Done()
				defer nc.Close()
				_, _ = io.Copy(nc, nc)
			}(c)
		}
	}()
	s.wg.Add(1)
	go func() {
		defer s.wg.Done()
		buf := make([]byte, 2048)
		for {
			n, addr, err := udpPC.ReadFrom(buf)
			if err != nil {
				return
			}
			_, _ = udpPC.WriteTo(buf[:n], addr)
		}
	}()
	return s
}

func (s *localWGServer) Close() {
	s.logClosed.Store(true)
	_ = s.tcpLn.Close()
	_ = s.udpPC.Close()
	s.dev.Close()
	_ = s.tunDev.Close()
	s.wg.Wait()
}

// End-to-end integration test through Mihomo's real config parser, adapter.Proxy,
// and select proxy group for BOTH legacy top-level and single-peer `peers:` formats,
// while verifying multi-peer stays on Mihomo native *outbound.WireGuard.
func TestBridge_MihomoIntegrationRealTCPEchoUDPEcho(t *testing.T) {
	srvKeys := genKeys(t)
	cliKeys1 := genKeys(t)
	cliKeys2 := genKeys(t)
	srvPrefix := netip.MustParsePrefix("10.210.0.1/24")
	srv := startLocalWGServer(t, srvKeys, srvPrefix, []peerEntry{
		{pubHex: cliKeys1.pubHex, allowed: netip.MustParsePrefix("10.210.0.2/32")},
		{pubHex: cliKeys2.pubHex, allowed: netip.MustParsePrefix("10.210.0.3/32")},
	})
	defer srv.Close()

	cfgYAML := []byte(fmt.Sprintf(`mixed-port: 0
mode: rule
proxies:
  - name: WG-Legacy
    type: wireguard
    server: %s
    port: %d
    ip: 10.210.0.2/24
    private-key: %s
    public-key: %s
    mtu: 1280
    udp: true
    dialer-proxy: DIRECT
  - name: WG-SinglePeerList
    type: wireguard
    ip: 10.210.0.3/24
    private-key: %s
    mtu: 1280
    udp: true
    peers:
      - server: %s
        port: %d
        public-key: %s
        allowed-ips:
          - 10.210.0.0/24
  - name: WG-MultiPeer
    type: wireguard
    ip: 10.210.0.4/24
    private-key: %s
    udp: true
    peers:
      - server: 127.0.0.1
        port: %d
        public-key: %s
        allowed-ips:
          - 10.210.0.0/24
      - server: 127.0.0.1
        port: %d
        public-key: %s
        allowed-ips:
          - 10.211.0.0/24
proxy-groups:
  - name: PROXY
    type: select
    proxies:
      - WG-Legacy
      - WG-SinglePeerList
      - WG-MultiPeer
rules:
  - MATCH,PROXY
`,
		srv.endpoint.Addr(), srv.endpoint.Port(), cliKeys1.privB64, srvKeys.pubB64,
		cliKeys2.privB64, srv.endpoint.Addr(), srv.endpoint.Port(), srvKeys.pubB64,
		cliKeys1.privB64, srv.endpoint.Port(), srvKeys.pubB64, srv.endpoint.Port(), genKeys(t).pubB64,
	))

	cfg, err := executor.ParseWithBytes(cfgYAML)
	if err != nil {
		t.Fatalf("executor.ParseWithBytes: %v", err)
	}

	var doc struct {
		Proxies []map[string]any `yaml:"proxies"`
	}
	if err := yaml.Unmarshal(cfgYAML, &doc); err != nil {
		t.Fatalf("yaml.Unmarshal: %v", err)
	}
	rawByName := map[string]map[string]any{}
	for _, m := range doc.Proxies {
		rawByName[fmt.Sprint(m["name"])] = m
	}

	// Install wgbridge on single-peer proxies; multi-peer must return ErrUnsupportedOption
	// and remain on Mihomo's native *outbound.WireGuard.
	for _, name := range []string{"WG-Legacy", "WG-SinglePeerList"} {
		opt, err := DecodeWireGuardOption(rawByName[name], T.Tunnel)
		if err != nil {
			t.Fatalf("DecodeWireGuardOption(%s): %v", name, err)
		}
		br, err := NewSinglePeer(opt)
		if err != nil {
			t.Fatalf("NewSinglePeer(%s): %v", name, err)
		}
		defer br.Close()

		ap := cfg.Proxies[name].(*adapter.Proxy)
		_ = ap.ProxyAdapter.Close()
		ap.ProxyAdapter = br
	}

	// Verify multi-peer explicitly rejected with ErrUnsupportedOption and stays native.
	multiOpt, err := DecodeWireGuardOption(rawByName["WG-MultiPeer"], T.Tunnel)
	if err != nil {
		t.Fatalf("DecodeWireGuardOption(WG-MultiPeer): %v", err)
	}
	if _, err := NewSinglePeer(multiOpt); !errors.Is(err, wgcore.ErrUnsupportedOption) {
		t.Fatalf("multi-peer got err=%v, want ErrUnsupportedOption", err)
	}
	if cfg.Proxies["WG-MultiPeer"].Type() != C.WireGuard {
		t.Fatalf("WG-MultiPeer type=%v, want WireGuard", cfg.Proxies["WG-MultiPeer"].Type())
	}
	if _, isBridge := cfg.Proxies["WG-MultiPeer"].Adapter().(*Bridge); isBridge {
		t.Fatal("WG-MultiPeer should remain on Mihomo native WireGuard adapter, not *Bridge")
	}

	// Register parsed proxies on Mihomo's Tunnel so dialer-proxy: DIRECT works end-to-end.
	T.UpdateProxies(cfg.Proxies, cfg.Providers)

	// Verify ProxyInfo preserves DialerProxy.
	if got := cfg.Proxies["WG-Legacy"].ProxyInfo().DialerProxy; got != "DIRECT" {
		t.Fatalf("WG-Legacy DialerProxy=%q, want DIRECT", got)
	}

	// Run real TCP Echo & UDP Echo through Mihomo's *adapter.Proxy (both formats).
	for _, name := range []string{"WG-Legacy", "WG-SinglePeerList"} {
		t.Run(name, func(t *testing.T) {
			px := cfg.Proxies[name]
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()

			// TCP Echo through Mihomo adapter.Proxy -> wgbridge -> wgcore -> real wireguard-go server
			tcpMD := &C.Metadata{
				NetWork: C.TCP,
				DstIP:   srvPrefix.Addr(),
				DstPort: 9101,
			}
			conn, err := px.DialContext(ctx, tcpMD)
			if err != nil {
				t.Fatalf("DialContext: %v", err)
			}
			const tcpPayload = "mihomo-bridge-tcp-echo"
			if _, err := conn.Write([]byte(tcpPayload)); err != nil {
				t.Fatalf("tcp write: %v", err)
			}
			got := make([]byte, len(tcpPayload))
			if _, err := io.ReadFull(conn, got); err != nil {
				t.Fatalf("tcp read: %v", err)
			}
			if string(got) != tcpPayload {
				t.Fatalf("tcp echo got %q, want %q", string(got), tcpPayload)
			}
			_ = conn.Close()

			// UDP Echo through Mihomo adapter.Proxy -> outbound.NewPacketConn -> wgcore -> real server
			udpMD := &C.Metadata{
				NetWork: C.UDP,
				DstIP:   srvPrefix.Addr(),
				DstPort: 9102,
			}
			pc, err := px.ListenPacketContext(ctx, udpMD)
			if err != nil {
				t.Fatalf("ListenPacketContext: %v", err)
			}
			const udpPayload = "mihomo-bridge-udp-echo"
			dst := net.UDPAddrFromAddrPort(netip.AddrPortFrom(srvPrefix.Addr(), 9102))
			if _, err := pc.WriteTo([]byte(udpPayload), dst); err != nil {
				t.Fatalf("udp write: %v", err)
			}
			_ = pc.SetReadDeadline(time.Now().Add(3 * time.Second))
			ubuf := make([]byte, 256)
			n, _, err := pc.ReadFrom(ubuf)
			if err != nil {
				t.Fatalf("udp read: %v", err)
			}
			if string(ubuf[:n]) != udpPayload {
				t.Fatalf("udp echo got %q, want %q", string(ubuf[:n]), udpPayload)
			}
			_ = pc.Close()

			// Verify real handshake via IpcGet().
			br := px.Adapter().(*Bridge)
			st, err := br.PeerStatus()
			if err != nil {
				t.Fatalf("PeerStatus: %v", err)
			}
			t.Logf("[%s] PeerStatus: endpoint=%s last_handshake_sec=%d rx=%d tx=%d allowed_ips=%v",
				name, st.Endpoint, st.LastHandshakeSec, st.RxBytes, st.TxBytes, st.AllowedIPs)
			if st.LastHandshakeSec <= 0 || st.RxBytes == 0 || st.TxBytes == 0 {
				t.Fatalf("unexpected PeerStatus: %+v", st)
			}
		})
	}
}

func TestBridge_RejectsUnsupportedP0OptionsAndChecksReserved(t *testing.T) {
	k1, k2 := genKeys(t), genKeys(t)
	baseOpt := func() outbound.WireGuardOption {
		return outbound.WireGuardOption{
			Name:       "wg-check",
			Ip:         "10.0.0.2/24",
			PrivateKey: k1.privB64,
			UDP:        true,
			WireGuardPeerOption: outbound.WireGuardPeerOption{
				Server:    "127.0.0.1",
				Port:      51820,
				PublicKey: k2.pubB64,
			},
		}
	}

	unsupported := []struct {
		name   string
		mutate func(*outbound.WireGuardOption)
	}{
		{"amnezia-wg-option", func(o *outbound.WireGuardOption) { o.AmneziaWGOption = &outbound.AmneziaWGOption{JC: 3} }},
		{"remote-dns-resolve", func(o *outbound.WireGuardOption) { o.RemoteDnsResolve = true }},
		{"dns list", func(o *outbound.WireGuardOption) { o.Dns = []string{"1.1.1.1"} }},
		{"refresh-server-ip-interval", func(o *outbound.WireGuardOption) { o.RefreshServerIPInterval = 60 }},
		{"gvisor ip-stack", func(o *outbound.WireGuardOption) { o.IPStack.Mode = "gvisor" }},
		{"domain endpoint", func(o *outbound.WireGuardOption) { o.Server = "mo-mfm.prod.surfshark.com" }},
	}
	for _, tc := range unsupported {
		o := baseOpt()
		tc.mutate(&o)
		if _, err := NewSinglePeer(o); !errors.Is(err, wgcore.ErrUnsupportedOption) {
			t.Fatalf("%s: got err=%v, want ErrUnsupportedOption", tc.name, err)
		}
	}

	// Bad reserved length must fail explicitly.
	oBadRes := baseOpt()
	oBadRes.Reserved = []uint8{1, 2}
	if _, err := NewSinglePeer(oBadRes); err == nil {
		t.Fatal("expected error for reserved length 2")
	}

	// Peer-level Reserved overrides top-level Reserved cleanly.
	oPeerRes := baseOpt()
	oPeerRes.Reserved = []uint8{1, 2, 3}
	oPeerRes.Peers = []outbound.WireGuardPeerOption{{
		Server:     "127.0.0.1",
		Port:       51820,
		PublicKey:  k2.pubB64,
		AllowedIPs: []string{"10.0.0.0/24"},
		Reserved:   []uint8{4, 5, 6},
	}}
	br, err := NewSinglePeer(oPeerRes)
	if err != nil {
		t.Fatalf("peer reserved override failed: %v", err)
	}
	_ = br.Close()
}
