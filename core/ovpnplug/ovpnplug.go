// Package ovpnplug runs in-process userspace OpenVPN bridges: each OpenVPN node
// exposes a loopback-only SOCKS5 listener with random per-node credentials, and
// mihomo dials it as an ordinary socks5 proxy. Because the OpenVPN tunnel runs
// over a per-node userspace gVisor netstack (no OS TUN interface or routes), it
// works identically on Windows and Android and integrates cleanly with MimoX
// rules, policy groups, and dialer-proxy chains.
package ovpnplug

import (
	"bytes"
	"context"
	"crypto/subtle"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/gvisor/pkg/buffer"
	"github.com/metacubex/gvisor/pkg/tcpip"
	"github.com/metacubex/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/metacubex/gvisor/pkg/tcpip/header"
	"github.com/metacubex/gvisor/pkg/tcpip/link/channel"
	"github.com/metacubex/gvisor/pkg/tcpip/network/ipv4"
	"github.com/metacubex/gvisor/pkg/tcpip/stack"
	"github.com/metacubex/gvisor/pkg/tcpip/transport/tcp"
	"github.com/metacubex/gvisor/pkg/tcpip/transport/udp"
	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/log"
	ovpnconfig "github.com/ooni/minivpn/pkg/config"
	"github.com/ooni/minivpn/pkg/tunnel"
)

// Key is the top-level YAML key carrying app-owned OpenVPN bridge configs.
// Stripped from subscriptions and overrides by MimoX's managed layer.
const Key = "x-mimox-openvpn"

const (
	defaultMTU       = 1500
	nicID            = tcpip.NICID(1)
	tunnelDialTimout = 30 * time.Second
)

// Config is the JSON payload stored under [Key].
type Config struct {
	Nodes []NodeConfig `json:"nodes"`
}

// NodeConfig describes one OpenVPN node and its loopback SOCKS5 endpoint.
type NodeConfig struct {
	Name       string `json:"name"`
	Listen     string `json:"listen"`
	Port       int    `json:"port"`
	SocksUser  string `json:"socksUser"`
	SocksPass  string `json:"socksPass"`
	Remote     string `json:"remote"`
	RemotePort int    `json:"remotePort"`
	Proto      string `json:"proto"` // "udp" or "tcp"
	Username   string `json:"username,omitempty"`
	Password   string `json:"password,omitempty"`
	CA         string `json:"ca,omitempty"`
	Cert       string `json:"cert,omitempty"`
	Key        string `json:"key,omitempty"`
	Cipher     string `json:"cipher,omitempty"`
	Auth       string `json:"auth,omitempty"`
	Compress   string `json:"compress,omitempty"`
}

// Extract returns the OpenVPN plugin config from a mihomo YAML, or nil when
// the config has no OpenVPN nodes.
func Extract(configYAML []byte) (*Config, error) {
	if !bytes.Contains(configYAML, []byte(Key)) {
		return nil, nil
	}
	var raw map[string]any
	if err := yaml.Unmarshal(configYAML, &raw); err != nil {
		return nil, err
	}
	v, ok := raw[Key]
	if !ok || v == nil {
		return nil, nil
	}
	b, err := json.Marshal(v)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", Key, err)
	}
	var cfg Config
	if err := json.Unmarshal(b, &cfg); err != nil {
		return nil, fmt.Errorf("%s: %w", Key, err)
	}
	if len(cfg.Nodes) == 0 {
		return nil, nil
	}
	return &cfg, nil
}

// Validate checks every OpenVPN node configuration without opening sockets.
func Validate(cfg *Config) error {
	if cfg == nil || len(cfg.Nodes) == 0 {
		return nil
	}
	seenPorts := make(map[int]struct{}, len(cfg.Nodes))
	for _, n := range cfg.Nodes {
		ip := net.ParseIP(n.Listen)
		if ip == nil || !ip.IsLoopback() {
			return fmt.Errorf("openvpn inbound %q must listen on loopback, got %q", n.Name, n.Listen)
		}
		if n.Port <= 0 || n.Port > 65535 {
			return fmt.Errorf("openvpn inbound %q has invalid port %d", n.Name, n.Port)
		}
		if _, dup := seenPorts[n.Port]; dup {
			return fmt.Errorf("openvpn duplicate listen port %d", n.Port)
		}
		seenPorts[n.Port] = struct{}{}
		if _, err := toMinivpnOptions(n); err != nil {
			return fmt.Errorf("openvpn node %q: %w", n.Name, err)
		}
	}
	return nil
}

func toMinivpnOptions(n NodeConfig) (*ovpnconfig.OpenVPNOptions, error) {
	remote := strings.TrimSpace(n.Remote)
	if remote == "" {
		return nil, errors.New("missing remote server")
	}
	if n.RemotePort <= 0 || n.RemotePort > 65535 {
		return nil, fmt.Errorf("invalid remote port %d", n.RemotePort)
	}
	protoStr := strings.ToLower(strings.TrimSpace(n.Proto))
	var proto ovpnconfig.Proto
	switch protoStr {
	case "", "udp", "udp4":
		proto = ovpnconfig.ProtoUDP
	case "tcp", "tcp4", "tcp-client":
		proto = ovpnconfig.ProtoTCP
	default:
		return nil, fmt.Errorf("unsupported proto %q (use udp or tcp)", n.Proto)
	}
	cipher := strings.ToUpper(strings.TrimSpace(n.Cipher))
	if cipher == "" {
		cipher = "AES-256-GCM"
	}
	if !containsStr(ovpnconfig.SupportedCiphers, cipher) {
		return nil, fmt.Errorf("unsupported cipher %q", cipher)
	}
	auth := strings.ToUpper(strings.TrimSpace(n.Auth))
	if auth == "" {
		auth = "SHA256"
	}
	if !containsStr(ovpnconfig.SupportedAuth, auth) {
		return nil, fmt.Errorf("unsupported auth %q", auth)
	}
	compress := ovpnconfig.CompressionEmpty
	switch strings.ToLower(strings.TrimSpace(n.Compress)) {
	case "", "empty", "none":
		compress = ovpnconfig.CompressionEmpty
	case "stub":
		compress = ovpnconfig.CompressionStub
	case "lzo-no", "no":
		compress = ovpnconfig.CompressionLZONo
	default:
		return nil, fmt.Errorf("unsupported compress %q", n.Compress)
	}

	opts := &ovpnconfig.OpenVPNOptions{
		Remote:   remote,
		Port:     strconv.Itoa(n.RemotePort),
		Proto:    proto,
		Username: n.Username,
		Password: n.Password,
		CA:       []byte(strings.TrimSpace(n.CA)),
		Cert:     []byte(strings.TrimSpace(n.Cert)),
		Key:      []byte(strings.TrimSpace(n.Key)),
		Cipher:   cipher,
		Auth:     auth,
		Compress: compress,
	}
	if !opts.HasAuthInfo() {
		return nil, errors.New("missing authentication (provide ca+cert+key or username+password)")
	}
	return opts, nil
}

func containsStr(list []string, v string) bool {
	for _, s := range list {
		if s == v {
			return true
		}
	}
	return false
}

// Supervisor owns all active OpenVPN loopback bridges.
type Supervisor struct {
	mu      sync.Mutex
	raw     []byte
	bridges []*nodeBridge
}

// Default is the process-wide supervisor used by engine.
var Default = &Supervisor{}

// Apply reconciles active loopback bridges to match cfg. An empty cfg stops all.
func (s *Supervisor) Apply(cfg *Config) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	if cfg == nil || len(cfg.Nodes) == 0 {
		s.stopLocked()
		s.raw = nil
		return nil
	}
	if err := Validate(cfg); err != nil {
		return err
	}
	raw, err := json.Marshal(cfg)
	if err != nil {
		return err
	}
	if bytes.Equal(raw, s.raw) && len(s.bridges) == len(cfg.Nodes) {
		return nil
	}
	prevRaw := s.raw
	s.stopLocked()

	started := make([]*nodeBridge, 0, len(cfg.Nodes))
	for _, n := range cfg.Nodes {
		b, err := startNodeBridge(n, nil)
		if err != nil {
			for _, x := range started {
				x.close()
			}
			// Restore previous config if one was running.
			if len(prevRaw) > 0 {
				var prev Config
				if json.Unmarshal(prevRaw, &prev) == nil {
					restored := make([]*nodeBridge, 0, len(prev.Nodes))
					ok := true
					for _, pn := range prev.Nodes {
						rb, rerr := startNodeBridge(pn, nil)
						if rerr != nil {
							ok = false
							break
						}
						restored = append(restored, rb)
					}
					if ok {
						s.bridges = restored
						s.raw = prevRaw
					} else {
						for _, x := range restored {
							x.close()
						}
						s.raw = nil
					}
				}
			}
			return fmt.Errorf("openvpn bridge %q: %w", n.Name, err)
		}
		started = append(started, b)
	}
	s.bridges = started
	s.raw = raw
	return nil
}

// Stop closes all active OpenVPN bridges and tunnels.
func (s *Supervisor) Stop() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopLocked()
	s.raw = nil
}

func (s *Supervisor) stopLocked() {
	for _, b := range s.bridges {
		b.close()
	}
	s.bridges = nil
}

// ------------------------------------------------------------------ per-node bridge

// tunFactory allows tests to inject a mock packet tunnel without a live OpenVPN server.
type tunFactory func(ctx context.Context, n NodeConfig) (io.ReadWriteCloser, net.IP, error)

type nodeBridge struct {
	cfg        NodeConfig
	ln         net.Listener
	ctx        context.Context
	cancel     context.CancelFunc
	tunFactory tunFactory

	sessMu sync.Mutex
	sess   *netstackSession
}

func startNodeBridge(cfg NodeConfig, factory tunFactory) (*nodeBridge, error) {
	addr := net.JoinHostPort(cfg.Listen, strconv.Itoa(cfg.Port))
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return nil, err
	}
	if factory == nil {
		factory = dialRealOpenVPN
	}
	ctx, cancel := context.WithCancel(context.Background())
	b := &nodeBridge{
		cfg:        cfg,
		ln:         ln,
		ctx:        ctx,
		cancel:     cancel,
		tunFactory: factory,
	}
	go b.acceptLoop()
	return b, nil
}

func (b *nodeBridge) close() {
	b.cancel()
	_ = b.ln.Close()
	b.sessMu.Lock()
	sess := b.sess
	b.sess = nil
	b.sessMu.Unlock()
	if sess != nil {
		sess.close()
	}
}

func (b *nodeBridge) acceptLoop() {
	for {
		c, err := b.ln.Accept()
		if err != nil {
			return
		}
		go b.handleSocks(c)
	}
}

func (b *nodeBridge) ensureSession(ctx context.Context) (*netstackSession, error) {
	b.sessMu.Lock()
	defer b.sessMu.Unlock()

	if b.sess != nil && !b.sess.isClosed() {
		return b.sess, nil
	}
	dialCtx, cancel := context.WithTimeout(ctx, tunnelDialTimout)
	defer cancel()
	// Also tie to bridge lifecycle.
	stopWatch := context.AfterFunc(b.ctx, cancel)
	defer stopWatch()

	rwc, localIP, err := b.tunFactory(dialCtx, b.cfg)
	if err != nil {
		return nil, err
	}
	sess, err := newNetstackSession(b.ctx, rwc, localIP)
	if err != nil {
		_ = rwc.Close()
		return nil, err
	}
	b.sess = sess
	return sess, nil
}

// ------------------------------------------------------------------ minivpn dialer

type mihomoDialer struct{}

func (mihomoDialer) DialContext(ctx context.Context, network, endpoint string) (net.Conn, error) {
	return dialer.DialContext(ctx, network, endpoint)
}

type mihomoLogger struct{ prefix string }

func (l mihomoLogger) Debug(msg string)              { log.Debugln("[ovpn:%s] %s", l.prefix, msg) }
func (l mihomoLogger) Debugf(f string, v ...any)     { log.Debugln("[ovpn:%s] "+f, append([]any{l.prefix}, v...)...) }
func (l mihomoLogger) Info(msg string)               { log.Infoln("[ovpn:%s] %s", l.prefix, msg) }
func (l mihomoLogger) Infof(f string, v ...any)      { log.Infoln("[ovpn:%s] "+f, append([]any{l.prefix}, v...)...) }
func (l mihomoLogger) Warn(msg string)               { log.Warnln("[ovpn:%s] %s", l.prefix, msg) }
func (l mihomoLogger) Warnf(f string, v ...any)      { log.Warnln("[ovpn:%s] "+f, append([]any{l.prefix}, v...)...) }

func dialRealOpenVPN(ctx context.Context, n NodeConfig) (io.ReadWriteCloser, net.IP, error) {
	opts, err := toMinivpnOptions(n)
	if err != nil {
		return nil, nil, err
	}
	// minivpn expects Remote as an IP or hostname; resolve hostname upfront if needed.
	cfg := ovpnconfig.NewConfig(
		ovpnconfig.WithOpenVPNOptions(opts),
		ovpnconfig.WithLogger(mihomoLogger{prefix: n.Name}),
	)
	tun, err := tunnel.Start(ctx, mihomoDialer{}, cfg)
	if err != nil {
		return nil, nil, err
	}
	ip := net.ParseIP(tun.LocalAddr().String()).To4()
	if ip == nil {
		_ = tun.Close()
		return nil, nil, fmt.Errorf("openvpn server did not assign a valid IPv4 address (%q)", tun.LocalAddr().String())
	}
	return tun, ip, nil
}

// ------------------------------------------------------------------ gVisor userspace netstack

type netstackSession struct {
	stack  *stack.Stack
	ep     *channel.Endpoint
	rwc    io.ReadWriteCloser
	ctx    context.Context
	cancel context.CancelFunc

	closeOnce sync.Once
	closed    chan struct{}
}

func newNetstackSession(parent context.Context, rwc io.ReadWriteCloser, localIP net.IP) (*netstackSession, error) {
	ip4 := localIP.To4()
	if ip4 == nil {
		return nil, fmt.Errorf("invalid IPv4 address: %v", localIP)
	}
	st := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol, udp.NewProtocol},
	})
	ep := channel.New(512, defaultMTU, "")
	if tcpipErr := st.CreateNIC(nicID, ep); tcpipErr != nil {
		st.Close()
		return nil, fmt.Errorf("gvisor CreateNIC: %s", tcpipErr)
	}
	addr := tcpip.AddrFrom4Slice(ip4)
	protoAddr := tcpip.ProtocolAddress{
		Protocol:          ipv4.ProtocolNumber,
		AddressWithPrefix: addr.WithPrefix(),
	}
	if tcpipErr := st.AddProtocolAddress(nicID, protoAddr, stack.AddressProperties{}); tcpipErr != nil {
		st.Close()
		return nil, fmt.Errorf("gvisor AddProtocolAddress: %s", tcpipErr)
	}
	st.SetRouteTable([]tcpip.Route{
		{
			Destination: header.IPv4EmptySubnet,
			NIC:         nicID,
		},
	})

	ctx, cancel := context.WithCancel(parent)
	sess := &netstackSession{
		stack:  st,
		ep:     ep,
		rwc:    rwc,
		ctx:    ctx,
		cancel: cancel,
		closed: make(chan struct{}),
	}
	go sess.pumpInbound()
	go sess.pumpOutbound()
	return sess, nil
}

func (s *netstackSession) isClosed() bool {
	select {
	case <-s.closed:
		return true
	default:
		return false
	}
}

func (s *netstackSession) close() {
	s.closeOnce.Do(func() {
		close(s.closed)
		s.cancel()
		_ = s.rwc.Close()
		s.ep.Close()
		s.stack.Close()
	})
}

func (s *netstackSession) pumpInbound() {
	defer s.close()
	buf := make([]byte, 65536)
	for {
		n, err := s.rwc.Read(buf)
		if err != nil {
			return
		}
		if n < header.IPv4MinimumSize {
			continue
		}
		if header.IPVersion(buf[:n]) != header.IPv4Version {
			continue
		}
		data := make([]byte, n)
		copy(data, buf[:n])
		pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{
			Payload: buffer.MakeWithData(data),
		})
		s.ep.InjectInbound(ipv4.ProtocolNumber, pkt)
		pkt.DecRef()
	}
}

func (s *netstackSession) pumpOutbound() {
	defer s.close()
	for {
		pkt := s.ep.ReadContext(s.ctx)
		if pkt == nil {
			return
		}
		view := pkt.ToView()
		pkt.DecRef()
		raw := view.AsSlice()
		if len(raw) > 0 {
			if _, err := s.rwc.Write(raw); err != nil {
				view.Release()
				return
			}
		}
		view.Release()
	}
}

func (s *netstackSession) dialTCP(ctx context.Context, ip net.IP, port uint16) (net.Conn, error) {
	ip4 := ip.To4()
	if ip4 == nil {
		return nil, fmt.Errorf("openvpn tunnel supports IPv4 targets, got %v", ip)
	}
	fa := tcpip.FullAddress{
		NIC:  nicID,
		Addr: tcpip.AddrFrom4Slice(ip4),
		Port: port,
	}
	return gonet.DialContextTCP(ctx, s.stack, fa, ipv4.ProtocolNumber)
}

// ------------------------------------------------------------------ loopback SOCKS5 server

func (b *nodeBridge) handleSocks(c net.Conn) {
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(15 * time.Second))

	// 1. Greeting: VER | NMETHODS | METHODS...
	var hdr [2]byte
	if _, err := io.ReadFull(c, hdr[:]); err != nil || hdr[0] != 0x05 {
		return
	}
	methods := make([]byte, hdr[1])
	if _, err := io.ReadFull(c, methods); err != nil {
		return
	}
	needAuth := b.cfg.SocksUser != "" || b.cfg.SocksPass != ""
	wantMethod := byte(0x00)
	if needAuth {
		wantMethod = 0x02
	}
	if !bytes.Contains(methods, []byte{wantMethod}) {
		_, _ = c.Write([]byte{0x05, 0xFF})
		return
	}
	if _, err := c.Write([]byte{0x05, wantMethod}); err != nil {
		return
	}

	// 2. RFC 1929 Username/Password Auth
	if needAuth {
		var ver [2]byte
		if _, err := io.ReadFull(c, ver[:]); err != nil || ver[0] != 0x01 {
			return
		}
		u := make([]byte, ver[1])
		if _, err := io.ReadFull(c, u); err != nil {
			return
		}
		var plen [1]byte
		if _, err := io.ReadFull(c, plen[:]); err != nil {
			return
		}
		p := make([]byte, plen[0])
		if _, err := io.ReadFull(c, p); err != nil {
			return
		}
		uOk := subtle.ConstantTimeCompare(u, []byte(b.cfg.SocksUser)) == 1
		pOk := subtle.ConstantTimeCompare(p, []byte(b.cfg.SocksPass)) == 1
		if !uOk || !pOk {
			_, _ = c.Write([]byte{0x01, 0x01})
			return
		}
		if _, err := c.Write([]byte{0x01, 0x00}); err != nil {
			return
		}
	}

	// 3. Request: VER | CMD | RSV | ATYP | DST.ADDR | DST.PORT
	var req [4]byte
	if _, err := io.ReadFull(c, req[:]); err != nil || req[0] != 0x05 {
		return
	}
	cmd := req[1]
	atyp := req[3]
	var dstHost string
	var dstIP net.IP
	switch atyp {
	case 0x01: // IPv4
		var b4 [4]byte
		if _, err := io.ReadFull(c, b4[:]); err != nil {
			return
		}
		dstIP = net.IP(b4[:])
	case 0x03: // Domain
		var dlen [1]byte
		if _, err := io.ReadFull(c, dlen[:]); err != nil {
			return
		}
		dom := make([]byte, dlen[0])
		if _, err := io.ReadFull(c, dom); err != nil {
			return
		}
		dstHost = string(dom)
	case 0x04: // IPv6
		var b16 [16]byte
		if _, err := io.ReadFull(c, b16[:]); err != nil {
			return
		}
		dstIP = net.IP(b16[:])
	default:
		writeSocksReply(c, 0x08) // Address type not supported
		return
	}
	var portBuf [2]byte
	if _, err := io.ReadFull(c, portBuf[:]); err != nil {
		return
	}
	dstPort := binary.BigEndian.Uint16(portBuf[:])

	if cmd != 0x01 { // Only CONNECT supported; reject cleanly
		writeSocksReply(c, 0x07)
		return
	}

	_ = c.SetDeadline(time.Time{})

	if dstIP == nil && dstHost != "" {
		resCtx, cancel := context.WithTimeout(b.ctx, 10*time.Second)
		ips, err := net.DefaultResolver.LookupIP(resCtx, "ip4", dstHost)
		cancel()
		if err != nil || len(ips) == 0 {
			writeSocksReply(c, 0x04) // Host unreachable
			return
		}
		dstIP = ips[0]
	}

	sess, err := b.ensureSession(b.ctx)
	if err != nil {
		log.Warnln("[ovpn:%s] tunnel connect failed: %v", b.cfg.Name, err)
		writeSocksReply(c, 0x01)
		return
	}

	dialCtx, cancel := context.WithTimeout(b.ctx, 15*time.Second)
	remote, err := sess.dialTCP(dialCtx, dstIP, dstPort)
	cancel()
	if err != nil {
		writeSocksReply(c, 0x05)
		return
	}
	defer remote.Close()

	writeSocksReply(c, 0x00)

	done := make(chan struct{}, 2)
	go func() {
		_, _ = io.Copy(remote, c)
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(c, remote)
		done <- struct{}{}
	}()
	<-done
}

func writeSocksReply(c net.Conn, rep byte) {
	_, _ = c.Write([]byte{0x05, rep, 0x00, 0x01, 0, 0, 0, 0, 0, 0})
}
