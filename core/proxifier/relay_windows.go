package proxifier

import (
	"errors"
	"io"
	"net"
	"net/netip"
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
	// How long a new flow of an unknown owner is held for its owner to show
	// up (§6.5.2, 50 ms to start; tuned in M6a).
	HoldWait time.Duration
}

// Runner is a running process proxy, whichever driver captures for it.
type Runner interface {
	SetRules(r []Rule)
	Stats() map[string]int64
	Stop()
}

// relay is the half of a process proxy that does not depend on the
// capture driver: the redirector (NAT, owners, rules) and the listeners the
// reflected flows land on, handed to the user core over socks5.
type relay struct {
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
	once   sync.Once
}

func newRelay(cfg Config) (*relay, error) {
	if cfg.HoldWait <= 0 {
		cfg.HoldWait = 50 * time.Millisecond
	}
	r := &relay{cfg: cfg, procs: newProcInfo(), done: make(chan struct{}), udpSes: map[uint16]*udpSession{}}
	r.rules.Store(cfg.Rules)
	var err error
	// Dual-stack listeners on every address: the reflected packets arrive on
	// the application's own interface address. Only reflected flows are
	// served (Original), anything else is closed.
	if r.tcpL, err = net.Listen("tcp", ":0"); err != nil {
		return nil, err
	}
	if r.udpL, err = net.ListenUDP("udp", &net.UDPAddr{}); err != nil {
		r.tcpL.Close()
		return nil, err
	}
	r.redir = &Redirector{
		NAT:      NewNAT(50000, 59999),
		Owners:   NewOwners(),
		Fallback: r.procs.Fallback,
		Rules:    func() []Rule { return r.rules.Load().([]Rule) },
		TCPPort:  uint16(r.tcpL.Addr().(*net.TCPAddr).Port),
		UDPPort:  uint16(r.udpL.LocalAddr().(*net.UDPAddr).Port),
	}
	return r, nil
}

// serve starts the listeners and the expiry; call once the driver is open.
func (r *relay) serve() {
	r.wg.Add(2)
	go r.acceptTCP()
	go r.serveUDP()
	go r.expire()
}

// SetRules swaps the rules (new flows only) and clears cached UDP decisions so
// updated rules or newly spawned child processes take effect immediately.
func (r *relay) SetRules(rs []Rule) {
	r.rules.Store(rs)
	r.redir.ClearSeen()
}

// Stats for the M6a report.
func (r *relay) Stats() map[string]int64 {
	s := &r.redir.Stats
	return map[string]int64{
		"reflected_tcp": s.ReflectedTCP.Load(), "reflected_udp": s.ReflectedUDP.Load(),
		"passed": s.Passed.Load(), "dropped": s.Dropped.Load(),
		"owner_by_socket": s.BySocket.Load(), "owner_by_table": s.ByTable.Load(),
		"misses": s.Misses.Load(), "preexisting": s.Preexisting.Load(), "nat_full": s.NATFull.Load(),
		"flows": int64(r.redir.NAT.Len()),
	}
}

// stopping reports whether Stop already ran, and marks it.
func (r *relay) stopping() bool {
	first := false
	r.once.Do(func() {
		first = true
		close(r.done)
	})
	return !first
}

func (r *relay) closeListeners() {
	if r.tcpL != nil {
		r.tcpL.Close()
	}
	if r.udpL != nil {
		r.udpL.Close()
	}
	r.udpMu.Lock()
	for _, s := range r.udpSes {
		s.close()
	}
	r.udpMu.Unlock()
}

func (r *relay) expire() {
	t := time.NewTicker(30 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-r.done:
			return
		case <-t.C:
			r.redir.NAT.Expire(5 * time.Minute)
			r.redir.expireSeen(2 * time.Minute)
		}
	}
}

func unmap(ap netip.AddrPort) netip.AddrPort { return netip.AddrPortFrom(ap.Addr().Unmap(), ap.Port()) }

func (r *relay) corePort(t Target) int {
	if t.Action == "listener" && t.Port > 0 {
		return t.Port
	}
	return r.cfg.CorePort
}

func (r *relay) acceptTCP() {
	defer r.wg.Done()
	for {
		c, err := r.tcpL.Accept()
		if err != nil {
			return
		}
		go r.handleTCP(c)
	}
}

func (r *relay) handleTCP(c net.Conn) {
	defer c.Close()
	peer := unmap(c.RemoteAddr().(*net.TCPAddr).AddrPort())
	e := r.redir.NAT.ByPort(ProtoTCP, peer.Port())
	if e == nil || e.Key.Remote.Addr() != peer.Addr() || !e.tcpState.CompareAndSwap(tcpPending, tcpActive) {
		return // not a reflected flow (someone on the LAN, or expired)
	}
	defer e.tcpState.Store(tcpFinished)
	k := e.Key
	up, err := net.DialTimeout("tcp", "127.0.0.1:"+strconv.Itoa(r.corePort(e.Target)), 5*time.Second)
	if err != nil {
		return
	}
	defer up.Close()
	up.SetDeadline(time.Now().Add(10 * time.Second))
	if _, err := socks5.ClientHandshake(up, socks5.ParseAddr(k.Remote.String()), socks5.CmdConnect, &socks5.User{Username: r.cfg.User, Password: r.cfg.Pass}); err != nil {
		return
	}
	up.SetDeadline(time.Time{})
	go func() { io.Copy(counting{up, &e.up}, c); up.(*net.TCPConn).CloseWrite() }()
	io.Copy(counting{c, &e.down}, up)
}

// counting adds what passes through to n (when set).
type counting struct {
	w io.Writer
	n *atomic.Int64
}

func (c counting) Write(b []byte) (int, error) {
	n, err := c.w.Write(b)
	if c.n != nil {
		c.n.Add(int64(n))
	}
	return n, err
}

// Flows: what the process proxy has taken over, for the connections page.
func (r *relay) Flows() []FlowInfo { return r.redir.NAT.Snapshot() }

// udpSession is one reflected UDP flow (its NAT port) and its socks5 UDP
// association with the user core.
type udpSession struct {
	key   FlowKey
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

func (r *relay) serveUDP() {
	defer r.wg.Done()
	buf := make([]byte, 65535)
	for {
		n, from, err := r.udpL.ReadFromUDPAddrPort(buf)
		if err != nil {
			return
		}
		peer := unmap(from)
		k, t, _, ok := r.redir.Original(ProtoUDP, peer)
		if !ok {
			continue
		}
		s, err := r.session(peer, k, t)
		if err != nil {
			continue
		}
		s.seen.Store(time.Now().UnixNano())
		pkt, err := socks5.EncodeUDPPacket(socks5.ParseAddr(k.Remote.String()), buf[:n])
		if err == nil {
			s.relay.Write(pkt)
			if e := r.redir.NAT.ByPort(ProtoUDP, peer.Port()); e != nil {
				e.up.Add(int64(n))
			}
		}
	}
}

func (r *relay) session(peer netip.AddrPort, k FlowKey, t Target) (*udpSession, error) {
	r.udpMu.Lock()
	if s := r.udpSes[peer.Port()]; s != nil {
		if s.key == k {
			r.udpMu.Unlock()
			return s, nil
		}
		delete(r.udpSes, peer.Port())
		r.udpMu.Unlock()
		s.close()
	} else {
		r.udpMu.Unlock()
	}
	ctl, err := net.DialTimeout("tcp", "127.0.0.1:"+strconv.Itoa(r.corePort(t)), 5*time.Second)
	if err != nil {
		return nil, err
	}
	ctl.SetDeadline(time.Now().Add(10 * time.Second))
	bind, err := socks5.ClientHandshake(ctl, socks5.ParseAddr("0.0.0.0:0"), socks5.CmdUDPAssociate, &socks5.User{Username: r.cfg.User, Password: r.cfg.Pass})
	if err != nil {
		ctl.Close()
		return nil, err
	}
	ctl.SetDeadline(time.Time{})
	ra := bind.UDPAddr()
	if ra == nil {
		ctl.Close()
		return nil, errors.New("socks5 udp associate returned no bind address")
	}
	if ra.IP == nil || ra.IP.IsUnspecified() {
		ra = &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: ra.Port}
	}
	conn, err := net.DialUDP("udp", nil, ra)
	if err != nil {
		ctl.Close()
		return nil, err
	}
	s := &udpSession{key: k, ctl: ctl, relay: conn}
	r.udpMu.Lock()
	select {
	case <-r.done:
		r.udpMu.Unlock()
		s.close()
		return nil, errors.New("proxifier stopped")
	default:
	}
	if prev := r.udpSes[peer.Port()]; prev != nil {
		if prev.key == k {
			r.udpMu.Unlock()
			s.close()
			return prev, nil
		}
		prev.close()
	}
	r.udpSes[peer.Port()] = s
	r.udpMu.Unlock()
	// Replies from the core go back to the application through the
	// listener (reflected by the capture loop).
	go func() {
		defer func() {
			s.close()
			r.udpMu.Lock()
			if r.udpSes[peer.Port()] == s {
				delete(r.udpSes, peer.Port())
			}
			r.udpMu.Unlock()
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
			r.udpL.WriteToUDPAddrPort(payload, netip.AddrPortFrom(k.Remote.Addr(), peer.Port()))
			if e := r.redir.NAT.ByPort(ProtoUDP, peer.Port()); e != nil {
				e.down.Add(int64(len(payload)))
			}
		}
	}()
	// The association lives as long as its control connection.
	go func() { io.Copy(io.Discard, ctl); s.close() }()
	return s, nil
}
