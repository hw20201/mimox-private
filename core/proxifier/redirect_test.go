package proxifier

import (
	"encoding/binary"
	"net/netip"
	"testing"
	"time"
)

// packet builds a minimal IPv4 / IPv6 TCP or UDP packet with valid checksums.
func packet(proto uint8, src, dst netip.AddrPort, flags uint8, payload string) []byte {
	v6 := src.Addr().Is6() && !src.Addr().Is4In6()
	th := 20
	if proto == ProtoUDP {
		th = 8
	}
	var b []byte
	if v6 {
		b = make([]byte, 40+th+len(payload))
		b[0] = 0x60
		binary.BigEndian.PutUint16(b[4:6], uint16(th+len(payload)))
		b[6] = proto
		b[7] = 64
	} else {
		b = make([]byte, 20+th+len(payload))
		b[0] = 0x45
		binary.BigEndian.PutUint16(b[2:4], uint16(len(b)))
		b[8] = 64
		b[9] = proto
	}
	hl := 20
	if v6 {
		hl = 40
	}
	t := b[hl:]
	if proto == ProtoTCP {
		t[12] = 5 << 4
		t[13] = flags
	} else {
		binary.BigEndian.PutUint16(t[4:6], uint16(th+len(payload)))
	}
	copy(t[th:], payload)
	p, err := Parse(b)
	if err != nil {
		panic(err)
	}
	p.Rewrite(src.Addr(), src.Port(), dst.Addr(), dst.Port())
	return b
}

var (
	app    = netip.MustParseAddrPort("192.168.1.5:50001")
	remote = netip.MustParseAddrPort("203.0.113.7:443")
	app6   = netip.MustParseAddrPort("[2001:db8::5]:50002")
	rem6   = netip.MustParseAddrPort("[2001:db8:1::7]:443")
)

func TestParseRewriteChecksum(t *testing.T) {
	for _, c := range []struct {
		proto    uint8
		src, dst netip.AddrPort
	}{{ProtoTCP, app, remote}, {ProtoUDP, app, remote}, {ProtoTCP, app6, rem6}, {ProtoUDP, app6, rem6}} {
		b := packet(c.proto, c.src, c.dst, FlagSYN, "hello")
		p, err := Parse(b)
		if err != nil {
			t.Fatal(err)
		}
		if p.Src != c.src.Addr() || p.SrcPort != c.src.Port() || p.Dst != c.dst.Addr() || p.DstPort != c.dst.Port() || !p.ChecksumOK() {
			t.Fatalf("parse %+v", p)
		}
		p.Rewrite(c.dst.Addr(), 61000, c.src.Addr(), 40000)
		q, _ := Parse(b)
		if q.Src != c.dst.Addr() || q.SrcPort != 61000 || q.DstPort != 40000 || !q.ChecksumOK() {
			t.Fatalf("rewrite %+v", q)
		}
	}
	// Fragments are not touched.
	b := packet(ProtoTCP, app, remote, FlagSYN, "x")
	binary.BigEndian.PutUint16(b[6:8], 0x2000)
	if _, err := Parse(b); err == nil {
		t.Fatal("fragment parsed")
	}
}

func TestMatch(t *testing.T) {
	rules := []Rule{
		{Kind: "name", Pattern: "Game.exe", Target: Target{Action: "listener", Port: 1}},
		{Kind: "path-wildcard", Pattern: `C:\Games\*\launcher.exe`, Target: Target{Action: "direct"}},
		{Kind: "name-wildcard", Pattern: "spy?.exe", Target: Target{Action: "reject"}},
	}
	cases := map[string]string{
		`D:\x\game.EXE`:                 "listener",
		`C:\Games\Foo\Launcher.exe`:     "direct",
		`C:\Games\Foo\Bar\launcher.exe`: "direct",
		`C:\t\spy1.exe`:                 "reject",
		`C:\t\spy12.exe`:                "",
		`C:\Program Files\other.exe`:    "",
	}
	for path, want := range cases {
		got := ""
		if r := Match(rules, path); r != nil {
			got = r.Target.Action
		}
		if got != want {
			t.Errorf("%s: %q want %q", path, got, want)
		}
	}
}

func newRedirector(rules []Rule) *Redirector {
	return &Redirector{
		NAT: NewNAT(61000, 61010), Owners: NewOwners(),
		Rules: func() []Rule { return rules }, TCPPort: 40000, UDPPort: 40001,
	}
}

// A chosen program's TCP flow goes to the listener and back.
func TestReflectTCP(t *testing.T) {
	r := newRedirector([]Rule{{Kind: "name", Pattern: "game.exe", Target: Target{Action: "listener", Port: 7001}}})
	k := FlowKey{ProtoTCP, app, remote}
	owner := Owner{PID: 42, Created: 1, Path: `C:\g\Game.exe`}

	syn, _ := Parse(packet(ProtoTCP, app, remote, FlagSYN, ""))
	// Owner unknown yet: hold (wait for the SOCKET event).
	if a := r.Decide(syn, false); a != Hold {
		t.Fatalf("unknown owner: %v", a)
	}
	r.Owners.Add(k, owner)
	if a := r.Decide(syn, false); a != Reflect {
		t.Fatalf("syn: %v", a)
	}
	// To the listener: remote IP as source with the flow's NAT port.
	if syn.Src != remote.Addr() || syn.Dst != app.Addr() || syn.DstPort != 40000 || syn.SrcPort != 61000 || !syn.ChecksumOK() {
		t.Fatalf("reflected %+v", syn)
	}
	gotKey, tgt, own, ok := r.Original(ProtoTCP, netip.AddrPortFrom(remote.Addr(), 61000))
	if !ok || gotKey != k || tgt.Port != 7001 || own.PID != 42 {
		t.Fatalf("original %v %v %v %v", gotKey, tgt, own, ok)
	}
	// The listener's reply goes back as if from the remote.
	rep, _ := Parse(packet(ProtoTCP, netip.AddrPortFrom(app.Addr(), 40000), netip.AddrPortFrom(remote.Addr(), 61000), FlagSYN|FlagACK, ""))
	if a := r.Decide(rep, false); a != Reflect || rep.Src != remote.Addr() || rep.SrcPort != 443 || rep.Dst != app.Addr() || rep.DstPort != 50001 || !rep.ChecksumOK() {
		t.Fatalf("reply %v %+v", a, rep)
	}
	// Later packets of the flow follow the NAT entry.
	ack, _ := Parse(packet(ProtoTCP, app, remote, FlagACK, "data"))
	if a := r.Decide(ack, false); a != Reflect || ack.SrcPort != 61000 {
		t.Fatalf("ack %v", a)
	}
	// A reply for a port nobody holds is dropped.
	stray, _ := Parse(packet(ProtoTCP, netip.AddrPortFrom(app.Addr(), 40000), netip.AddrPortFrom(remote.Addr(), 61005), FlagACK, ""))
	if r.Decide(stray, false) != Drop {
		t.Fatal("stray reply not dropped")
	}
}

// One UDP socket, two remotes on the same IP: two NAT ports, replies apart.
func TestReflectUDPManyRemotes(t *testing.T) {
	r := newRedirector([]Rule{{Kind: "name", Pattern: "game.exe", Target: Target{Action: "core"}}})
	r.Owners.Add(FlowKey{Proto: ProtoUDP, Local: app}, Owner{PID: 7, Path: `C:\g\game.exe`})
	r2 := netip.MustParseAddrPort("203.0.113.7:3478")
	a1, _ := Parse(packet(ProtoUDP, app, remote, 0, "to-443"))
	a2, _ := Parse(packet(ProtoUDP, app, r2, 0, "to-3478"))
	if r.Decide(a1, false) != Reflect || r.Decide(a2, false) != Reflect {
		t.Fatal("udp not reflected")
	}
	if a1.SrcPort == a2.SrcPort || a1.DstPort != 40001 {
		t.Fatalf("same NAT port for two remotes: %d %d", a1.SrcPort, a2.SrcPort)
	}
	back, _ := Parse(packet(ProtoUDP, netip.AddrPortFrom(app.Addr(), 40001), netip.AddrPortFrom(remote.Addr(), a2.SrcPort), 0, "from-3478"))
	if r.Decide(back, false) != Reflect || back.SrcPort != 3478 || back.DstPort != app.Port() {
		t.Fatalf("reply went to the wrong flow: %+v", back)
	}
}

func TestPassMissesPreexistingReject(t *testing.T) {
	r := newRedirector([]Rule{
		{Kind: "name", Pattern: "game.exe", Target: Target{Action: "core"}},
		{Kind: "name", Pattern: "bad.exe", Target: Target{Action: "reject"}},
	})
	// Unknown even after the system table: passes and counts as a miss.
	p, _ := Parse(packet(ProtoTCP, app, remote, FlagSYN, ""))
	if r.Decide(p, true) != Pass || r.Stats.Misses.Load() != 1 {
		t.Fatal("miss not counted")
	}
	// Found through the system table.
	r.Fallback = func(FlowKey) (Owner, bool) { return Owner{PID: 9, Path: `C:\other.exe`}, true }
	p2, _ := Parse(packet(ProtoTCP, netip.MustParseAddrPort("192.168.1.5:50003"), remote, FlagSYN, ""))
	if r.Decide(p2, true) != Pass || r.Stats.ByTable.Load() != 1 {
		t.Fatal("table fallback")
	}
	// A chosen program's connection from before: not taken over, counted.
	pre := netip.MustParseAddrPort("192.168.1.5:50004")
	r.Owners.Add(FlowKey{ProtoTCP, pre, remote}, Owner{PID: 3, Path: `C:\game.exe`})
	p3, _ := Parse(packet(ProtoTCP, pre, remote, FlagACK, "old"))
	if r.Decide(p3, false) != Pass || r.Stats.Preexisting.Load() != 1 {
		t.Fatal("preexisting")
	}
	// reject: dropped.
	bad := netip.MustParseAddrPort("192.168.1.5:50005")
	r.Owners.Add(FlowKey{ProtoTCP, bad, remote}, Owner{PID: 4, Path: `C:\bad.exe`})
	p4, _ := Parse(packet(ProtoTCP, bad, remote, FlagSYN, ""))
	if r.Decide(p4, false) != Drop {
		t.Fatal("reject")
	}
}

func TestNATFullAndExpire(t *testing.T) {
	n := NewNAT(100, 101)
	for i := 0; i < 2; i++ {
		if _, err := n.Alloc(FlowKey{ProtoUDP, app, netip.AddrPortFrom(remote.Addr(), uint16(1000+i))}, Target{}, Owner{}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := n.Alloc(FlowKey{ProtoUDP, app, netip.AddrPortFrom(remote.Addr(), 2000)}, Target{}, Owner{}); err != ErrNATFull {
		t.Fatalf("want full, got %v", err)
	}
	if d := n.Expire(-1); d != 2 || n.Len() != 0 {
		t.Fatalf("expire %d", d)
	}
}

func TestTCPTranslationFollowsStreamLifetime(t *testing.T) {
	n := NewNAT(50000, 50001)
	k := FlowKey{Proto: ProtoTCP, Local: netip.MustParseAddrPort("192.0.2.1:2048"), Remote: netip.MustParseAddrPort("192.0.2.2:443")}
	e, err := n.Alloc(k, Target{Action: "core"}, Owner{})
	if err != nil {
		t.Fatal(err)
	}
	e.tcpState.Store(tcpActive)
	e.seen.Store(time.Now().Add(-time.Hour).UnixNano())
	if n.Expire(time.Minute) != 0 {
		t.Fatal("removed an idle but connected TCP stream")
	}
	if live := n.Snapshot(); len(live) != 1 || live[0].Started != e.started {
		t.Fatal("wrong live stream or start time")
	}
	e.tcpState.Store(tcpFinished)
	if len(n.Snapshot()) != 0 {
		t.Fatal("closed stream is still listed as live")
	}
	if n.forPacket(k, false) != e {
		t.Fatal("lost translation for final TCP packets")
	}
	if n.forPacket(k, true) != nil || n.ByPort(ProtoTCP, e.Port) != nil {
		t.Fatal("new connection inherited closed stream's routing")
	}
}

func TestSelfAndNonRoutableExcluded(t *testing.T) {
	rules := []Rule{{Kind: "name-wildcard", Pattern: "*.exe", Target: Target{Action: "core"}}}
	for _, self := range []string{`C:\MimoX\mimox.exe`, `C:\MimoX\mimox-core.exe`, `C:\MimoX\xray.exe`, `C:\Program Files\MimoX\mimox-svc.exe`} {
		if Match(rules, self) != nil {
			t.Fatalf("self program %s should never match", self)
		}
	}
	r := newRedirector(rules)
	r.TableFirst = true
	r.Fallback = func(FlowKey) (Owner, bool) { return Owner{PID: 5, Path: `C:\app\game.exe`}, true }
	for _, dst := range []string{"127.0.0.1:443", "224.0.0.251:5353", "255.255.255.255:9999"} {
		p, _ := Parse(packet(ProtoUDP, app, netip.MustParseAddrPort(dst), 0, "x"))
		if a := r.Decide(p, true); a != Pass {
			t.Fatalf("non-routable dst %s got action %v, want Pass", dst, a)
		}
	}
	// ClearSeen allows rule updates to take effect on active UDP 5-tuples.
	p, _ := Parse(packet(ProtoUDP, app, remote, 0, "u"))
	r.Rules = func() []Rule { return nil }
	if r.Decide(p, true) != Pass {
		t.Fatal("expected initial Pass")
	}
	r.Rules = func() []Rule { return rules }
	r.ClearSeen()
	p2, _ := Parse(packet(ProtoUDP, app, remote, 0, "u2"))
	if r.Decide(p2, true) != Reflect {
		t.Fatal("expected Reflect after ClearSeen")
	}
}
