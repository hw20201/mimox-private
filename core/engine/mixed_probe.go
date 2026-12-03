package engine

import (
	"bufio"
	"encoding/base64"
	"errors"
	"fmt"
	"net"
	"strings"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/adapter/inbound"
	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/tunnel"
)

const mixedProbeTimeout = 2 * time.Second

type mixedProbe struct {
	port    uint16
	srcPort uint16
	hit     chan struct{}
}

// activeMixedProbe holds the single in-flight ownership probe (serialized by
// engine.mu). Lock-free atomic pointer: no global channel subscription, no
// blocking cleanup on shutdown or timeout.
var activeMixedProbe atomic.Pointer[mixedProbe]

// mixedProbeTunnel wraps tunnel.Tunnel solely for the default mixed listener.
// Every normal connection delegates directly to tunnel.Tunnel; only an active
// ownership probe matching our exact ephemeral SrcPort, InPort, and invalid
// target (:0) is intercepted, signalled non-blockingly, and closed immediately.
type mixedProbeTunnel struct{}

func (mixedProbeTunnel) HandleTCPConn(conn net.Conn, metadata *C.Metadata) {
	if p := activeMixedProbe.Load(); p != nil &&
		metadata != nil &&
		!metadata.Valid() &&
		metadata.InName == "DEFAULT-MIXED" &&
		metadata.InPort == p.port &&
		metadata.SrcPort == p.srcPort {
		select {
		case p.hit <- struct{}{}:
		default:
		}
		_ = conn.Close()
		return
	}
	tunnel.Tunnel.HandleTCPConn(conn, metadata)
}

func (mixedProbeTunnel) HandleUDPPacket(packet C.UDPPacket, metadata *C.Metadata) {
	tunnel.Tunnel.HandleUDPPacket(packet, metadata)
}

func (mixedProbeTunnel) NatTable() C.NatTable {
	return tunnel.Tunnel.NatTable()
}

// bindManagedMixedListener installs mihomo's default mixed listener using
// mixedProbeTunnel before ApplyConfig runs; ApplyConfig's ReCreateMixed sees
// the matching address already bound and keeps this listener intact.
func bindManagedMixedListener(cfg *config.Config) {
	if cfg.General.MixedPort <= 0 {
		return
	}
	listener.SetAllowLan(cfg.General.AllowLan)
	inbound.SetSkipAuthPrefixes(cfg.General.SkipAuthPrefixes)
	inbound.SetAllowedIPs(cfg.General.LanAllowedIPs)
	inbound.SetDisAllowedIPs(cfg.General.LanDisAllowedIPs)
	listener.SetBindAddress(cfg.General.BindAddress)
	listener.ReCreateMixed(cfg.General.MixedPort, mixedProbeTunnel{})
}

func portUnavailableError(port int, err error) error {
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	return &CodedError{
		Code:     CodePortUnavailable,
		Resource: addr,
		Err:      fmt.Errorf("mihomo mixed-port %s cannot listen: %w", addr, err),
	}
}

// checkMixedPortFree checks that 127.0.0.1:port can be bound before Reload
// tears down the running listeners when switching to a different mixed-port.
func checkMixedPortFree(port int) error {
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		return portUnavailableError(port, err)
	}
	_ = ln.Close()
	return nil
}

// verifyMixedPort proves that 127.0.0.1:port is both bound by mihomo's mixed
// listener and actually owned by this core instance (not an external process
// or another proxy sharing or occupying the port).
func verifyMixedPort(port int, auth []string) error {
	if got := listener.GetPorts().MixedPort; got != port {
		return portUnavailableError(port, fmt.Errorf("listener not bound (active mixed-port=%d)", got))
	}
	if err := probeMixedPortOwner(port, auth); err != nil {
		return portUnavailableError(port, err)
	}
	return nil
}

// probeMixedPortOwner dials 127.0.0.1:port, registers the kernel-assigned
// ephemeral SrcPort in activeMixedProbe, sends an HTTP CONNECT (:0) request,
// verifies the HTTP 200 proxy reply, and waits for mixedProbeTunnel to signal
// receipt of that exact connection in-process.
func probeMixedPortOwner(port int, auth []string) error {
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	conn, err := net.DialTimeout("tcp", addr, mixedProbeTimeout)
	if err != nil {
		return fmt.Errorf("connect probe failed: %w", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(mixedProbeTimeout))

	localAddr, ok := conn.LocalAddr().(*net.TCPAddr)
	if !ok {
		return errors.New("probe local address is not TCP")
	}

	probe := &mixedProbe{
		port:    uint16(port),
		srcPort: uint16(localAddr.Port),
		hit:     make(chan struct{}, 1),
	}
	activeMixedProbe.Store(probe)
	defer activeMixedProbe.Store(nil)

	var req strings.Builder
	req.WriteString("CONNECT :0 HTTP/1.1\r\nHost: :0\r\n")
	if len(auth) > 0 && auth[0] != "" {
		req.WriteString("Proxy-Authorization: Basic ")
		req.WriteString(base64.StdEncoding.EncodeToString([]byte(auth[0])))
		req.WriteString("\r\n")
	}
	req.WriteString("\r\n")
	if _, err := conn.Write([]byte(req.String())); err != nil {
		return fmt.Errorf("write probe failed: %w", err)
	}

	statusLine, err := bufio.NewReader(conn).ReadString('\n')
	if err != nil {
		return fmt.Errorf("read probe response failed: %w", err)
	}
	if !strings.HasPrefix(statusLine, "HTTP/1.1 200") && !strings.HasPrefix(statusLine, "HTTP/1.0 200") {
		return fmt.Errorf("unexpected probe response: %q", strings.TrimSpace(statusLine))
	}

	timer := time.NewTimer(mixedProbeTimeout)
	defer timer.Stop()
	select {
	case <-probe.hit:
		return nil
	case <-timer.C:
		return errors.New("listener did not match this core instance")
	}
}
