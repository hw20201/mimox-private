package proxifier

import (
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"strconv"
	"sync"
	"sync/atomic"
	"time"

	"github.com/metacubex/mihomo/transport/socks5"
)

// Config of a running process proxy.
type Config struct {
	// The user core's socks listeners take over (as with the TUN, M5).
	CorePort int
	User     string
	Pass     string
	Rules    []Rule
	// How long a new flow of an unknown owner is held for its SOCKET event
	// (§6.5.2, 50 ms to start; tuned in M6a).
	HoldWait time.Duration
}

// Engine is a running process proxy (M6a prototype).
type Engine struct {
	d      *divert
	net    handle
	sock   handle
	redir  *Redirector
	procs  *procInfo
	rules  atomic.Value // []Rule
	cfg    Config
	tcpL   net.Listener
	udpL   *net.UDPConn
	done   chan struct{}
	wg     sync.WaitGroup
	udpMu  sync.Mutex
	udpSes map[uint16]*udpSession
}

// Start opens the WinDivert handles (needs administrator rights and the
// driver) and starts redirecting the matching programs.
func Start(cfg Config) (*Engine, error) {
	if cfg.HoldWait <= 0 {
		cfg.HoldWait = 50 * time.Millisecond
	}
	d, err := loadDivert()
	if err != nil {
		return nil, err
	}
	e := &Engine{d: d, cfg: cfg, procs: newProcInfo(), done: make(chan struct{}), udpSes: map[uint16]*udpSession{}}
	e.rules.Store(cfg.Rules)

	// Dual-stack listeners on every address: the reflected packets arrive on
	// the application's own interface address. Only reflected flows are
	// served (Original), anything else is closed.
	if e.tcpL, err = net.Listen("tcp", ":0"); err != nil {
		return nil, err
	}
	if e.udpL, err = net.ListenUDP("udp", &net.UDPAddr{}); err != nil {
		e.tcpL.Close()
		return nil, err
	}
	e.redir = &Redirector{
		NAT:      NewNAT(50000, 59999),
		Owners:   NewOwners(),
		Fallback: e.procs.Fallback,
		Rules:    func() []Rule { return e.rules.Load().([]Rule) },
		TCPPort:  uint16(e.tcpL.Addr().(*net.TCPAddr).Port),
		UDPPort:  uint16(e.udpL.LocalAddr().(*net.UDPAddr).Port),
	}

	self := os.Getpid()
	// SOCKET layer: who opens which flow (sniff only, never blocks).
	if e.sock, err = d.Open(fmt.Sprintf("processId != %d", self), layerSocket, 0, flagSniff|flagRecvOnly); err != nil {
		e.close()
		return nil, err
	}
	// NETWORK layer: outbound TCP / UDP off the loopback (§6.5.2 ①).
	if e.net, err = d.Open("outbound and !loopback and (tcp or udp)", layerNetwork, 0, 0); err != nil {
		e.close()
		return nil, err
	}
	e.wg.Add(4)
	go e.socketLoop()
	go e.networkLoop()
	go e.acceptTCP()
	go e.serveUDP()
	go e.expire()
	return e, nil
}

// SetRules swaps the rules (new flows only).
func (e *Engine) SetRules(r []Rule) { e.rules.Store(r) }

// Stats for the M6a report.
func (e *Engine) Stats() map[string]int64 {
	s := &e.redir.Stats
	return map[string]int64{
		"reflected_tcp": s.ReflectedTCP.Load(), "reflected_udp": s.ReflectedUDP.Load(),
		"passed": s.Passed.Load(), "dropped": s.Dropped.Load(),
		"owner_by_socket": s.BySocket.Load(), "owner_by_table": s.ByTable.Load(),
		"misses": s.Misses.Load(), "preexisting": s.Preexisting.Load(), "nat_full": s.NATFull.Load(),
		"flows": int64(e.redir.NAT.Len()),
	}
}

func (e *Engine) Stop() {
	select {
	case <-e.done:
		return
	default:
	}
	close(e.done)
	e.close()
	e.wg.Wait()
}

func (e *Engine) close() {
	if e.net != 0 {
		e.d.Close(e.net)
	}
	if e.sock != 0 {
		e.d.Close(e.sock)
	}
	if e.tcpL != nil {
		e.tcpL.Close()
	}
	if e.udpL != nil {
		e.udpL.Close()
	}
	e.udpMu.Lock()
	for _, s := range e.udpSes {
		s.close()
	}
	e.udpMu.Unlock()
}

func (e *Engine) socketLoop() {
	defer e.wg.Done()
	var a address
	for {
		if _, err := e.d.Recv(e.sock, nil, &a); err != nil {
			return
		}
		proto := a.SocketProto()
		if proto != ProtoTCP && proto != ProtoUDP {
			continue
		}
		k := FlowKey{
			Proto:  proto,
			Local:  netip.AddrPortFrom(addrFromWords(a.SocketLocal(), a.IPv6()), a.SocketLocalPort()),
			Remote: netip.AddrPortFrom(addrFromWords(a.SocketRemote(), a.IPv6()), a.SocketRemotePort()),
		}
		switch a.Event() {
		case eventSocketBind, eventSocketConnect:
			if o, ok := e.procs.Owner(a.SocketPID()); ok {
				e.redir.Owners.Add(k, o)
			}
		case eventSocketClose:
			e.redir.Owners.Remove(k)
		}
	}
}

type held struct {
	pkt      []byte
	addr     address
	deadline time.Time
}

func (e *Engine) networkLoop() {
	defer e.wg.Done()
	var mu sync.Mutex
	var queue []held
	// Held packets are retried every few milliseconds until their owner is
	// known or the wait runs out (§6.5.2 ②).
	go func() {
		t := time.NewTicker(3 * time.Millisecond)
		defer t.Stop()
		for {
			select {
			case <-e.done:
				return
			case <-t.C:
			}
			mu.Lock()
			q := queue
			queue = nil
			mu.Unlock()
			now := time.Now()
			var keep []held
			for _, h := range q {
				p, err := Parse(h.pkt)
				if err != nil {
					e.d.Send(e.net, h.pkt, &h.addr)
					continue
				}
				a := e.redir.Decide(p, now.After(h.deadline))
				if a == Hold {
					keep = append(keep, h)
					continue
				}
				e.emit(a, h.pkt, &h.addr)
			}
			if len(keep) > 0 {
				mu.Lock()
				queue = append(keep, queue...)
				mu.Unlock()
			}
		}
	}()
	buf := make([]byte, 65535)
	var a address
	for {
		n, err := e.d.Recv(e.net, buf, &a)
		if err != nil {
			if err != errClosed {
				log.Println("proxifier recv:", err)
			}
			return
		}
		pkt := buf[:n]
		p, err := Parse(pkt)
		if err != nil {
			e.d.Send(e.net, pkt, &a)
			continue
		}
		act := e.redir.Decide(p, false)
		if act == Hold {
			mu.Lock()
			queue = append(queue, held{pkt: append([]byte(nil), pkt...), addr: a, deadline: time.Now().Add(e.cfg.HoldWait)})
			mu.Unlock()
			continue
		}
		e.emit(act, pkt, &a)
	}
}

func (e *Engine) emit(act Action, pkt []byte, a *address) {
	switch act {
	case Pass:
		e.d.Send(e.net, pkt, a)
	case Reflect:
		// Reflected towards our listener or back to the application: it
		// arrives as an inbound packet on the same interface.
		a.SetOutbound(false)
		e.d.Send(e.net, pkt, a)
	}
}

func (e *Engine) expire() {
	t := time.NewTicker(30 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-e.done:
			return
		case <-t.C:
			e.redir.NAT.Expire(5 * time.Minute)
		}
	}
}

func unmap(ap netip.AddrPort) netip.AddrPort { return netip.AddrPortFrom(ap.Addr().Unmap(), ap.Port()) }

func (e *Engine) corePort(t Target) int {
	if t.Action == "listener" && t.Port > 0 {
		return t.Port
	}
	return e.cfg.CorePort
}

func (e *Engine) acceptTCP() {
	defer e.wg.Done()
	for {
		c, err := e.tcpL.Accept()
		if err != nil {
			return
		}
		go e.handleTCP(c)
	}
}

func (e *Engine) handleTCP(c net.Conn) {
	defer c.Close()
	peer := unmap(c.RemoteAddr().(*net.TCPAddr).AddrPort())
	k, t, _, ok := e.redir.Original(ProtoTCP, peer)
	if !ok {
		return // not a reflected flow (someone on the LAN, or expired)
	}
	up, err := net.DialTimeout("tcp", "127.0.0.1:"+strconv.Itoa(e.corePort(t)), 5*time.Second)
	if err != nil {
		return
	}
	defer up.Close()
	up.SetDeadline(time.Now().Add(10 * time.Second))
	if _, err := socks5.ClientHandshake(up, socks5.ParseAddr(k.Remote.String()), socks5.CmdConnect, &socks5.User{Username: e.cfg.User, Password: e.cfg.Pass}); err != nil {
		return
	}
	up.SetDeadline(time.Time{})
	go func() { io.Copy(up, c); up.(*net.TCPConn).CloseWrite() }()
	io.Copy(c, up)
}

// udpSession is one reflected UDP flow (its NAT port) and its socks5 UDP
// association with the user core.
type udpSession struct {
	ctl   net.Conn
	relay *net.UDPConn
	once  sync.Once
	seen  atomic.Int64
}

func (s *udpSession) close() {
	s.once.Do(func() {
		s.ctl.Close()
		s.relay.Close()
	})
}

func (e *Engine) serveUDP() {
	defer e.wg.Done()
	buf := make([]byte, 65535)
	for {
		n, from, err := e.udpL.ReadFromUDPAddrPort(buf)
		if err != nil {
			return
		}
		peer := unmap(from)
		k, t, _, ok := e.redir.Original(ProtoUDP, peer)
		if !ok {
			continue
		}
		s, err := e.session(peer, k, t)
		if err != nil {
			continue
		}
		s.seen.Store(time.Now().UnixNano())
		pkt, err := socks5.EncodeUDPPacket(socks5.ParseAddr(k.Remote.String()), buf[:n])
		if err == nil {
			s.relay.Write(pkt)
		}
	}
}

func (e *Engine) session(peer netip.AddrPort, k FlowKey, t Target) (*udpSession, error) {
	e.udpMu.Lock()
	defer e.udpMu.Unlock()
	if s := e.udpSes[peer.Port()]; s != nil {
		return s, nil
	}
	ctl, err := net.DialTimeout("tcp", "127.0.0.1:"+strconv.Itoa(e.corePort(t)), 5*time.Second)
	if err != nil {
		return nil, err
	}
	ctl.SetDeadline(time.Now().Add(10 * time.Second))
	bind, err := socks5.ClientHandshake(ctl, socks5.ParseAddr("0.0.0.0:0"), socks5.CmdUDPAssociate, &socks5.User{Username: e.cfg.User, Password: e.cfg.Pass})
	if err != nil {
		ctl.Close()
		return nil, err
	}
	ctl.SetDeadline(time.Time{})
	ra := bind.UDPAddr()
	if ra == nil || ra.IP.IsUnspecified() {
		ra = &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: ra.Port}
	}
	relay, err := net.DialUDP("udp", nil, ra)
	if err != nil {
		ctl.Close()
		return nil, err
	}
	s := &udpSession{ctl: ctl, relay: relay}
	e.udpSes[peer.Port()] = s
	// Replies from the core go back to the application through the
	// listener (reflected by the network loop).
	go func() {
		defer func() {
			s.close()
			e.udpMu.Lock()
			if e.udpSes[peer.Port()] == s {
				delete(e.udpSes, peer.Port())
			}
			e.udpMu.Unlock()
		}()
		b := make([]byte, 65535)
		for {
			s.relay.SetReadDeadline(time.Now().Add(2 * time.Minute))
			n, err := s.relay.Read(b)
			if err != nil {
				return
			}
			_, payload, err := socks5.DecodeUDPPacket(b[:n])
			if err != nil {
				continue
			}
			e.udpL.WriteToUDPAddrPort(payload, netip.AddrPortFrom(k.Remote.Addr(), peer.Port()))
		}
	}()
	// The association lives as long as its control connection.
	go func() { io.Copy(io.Discard, ctl); s.close() }()
	return s, nil
}
