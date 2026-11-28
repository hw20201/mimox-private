package proxifier

import (
	"encoding/binary"
	"net/netip"
	"testing"
	"time"
)

func eth(ethType uint16, ip []byte, pad int) []byte {
	f := make([]byte, etherHdrLen+len(ip)+pad)
	copy(f[0:6], []byte{1, 1, 1, 1, 1, 1})  // gateway
	copy(f[6:12], []byte{2, 2, 2, 2, 2, 2}) // us
	binary.BigEndian.PutUint16(f[12:14], ethType)
	copy(f[etherHdrLen:], ip)
	for i := etherHdrLen + len(ip); i < len(f); i++ {
		f[i] = 0xee // padding of a short frame
	}
	return f
}

func TestEthPacket(t *testing.T) {
	// A short frame with padding: the packet stops at the IP length, so the
	// checksums stay right after a rewrite.
	ip := packet(ProtoTCP, app, remote, FlagSYN, "")
	f := eth(etherIPv4, ip, 6)
	p := ethPacket(f)
	if p == nil || len(p.Raw) != len(ip) || p.Dst != remote.Addr() {
		t.Fatalf("v4: %+v", p)
	}
	p.Rewrite(remote.Addr(), 50000, app.Addr(), 7000)
	if q := ethPacket(f); q == nil || !q.ChecksumOK() || q.DstPort != 7000 {
		t.Fatalf("rewritten: %+v", q)
	}
	if f[len(f)-1] != 0xee {
		t.Fatal("padding touched")
	}
	ip6 := packet(ProtoUDP, app6, rem6, 0, "dns?")
	if p := ethPacket(eth(etherIPv6, ip6, 0)); p == nil || p.Proto != ProtoUDP || p.Src != app6.Addr() {
		t.Fatalf("v6: %+v", p)
	}
	// Not IP, a mislabelled frame, an IP length beyond the frame (offload).
	if ethPacket(eth(0x0806, ip, 0)) != nil || ethPacket(eth(etherIPv6, ip, 0)) != nil {
		t.Fatal("non-IP parsed")
	}
	big := append([]byte(nil), ip...)
	binary.BigEndian.PutUint16(big[2:4], 9000)
	if ethPacket(eth(etherIPv4, big, 0)) != nil {
		t.Fatal("oversize parsed")
	}
}

func TestReflectFrame(t *testing.T) {
	f := eth(etherIPv4, packet(ProtoTCP, app, remote, FlagSYN, ""), 0)
	reflectFrame(f)
	if f[0] != 2 || f[6] != 1 {
		t.Fatalf("macs %v", f[:12])
	}
}

func TestDecideByTable(t *testing.T) {
	game := Owner{PID: 10, Created: 1, Path: `E:\Game\game.exe`}
	lookups := 0
	owners := map[uint16]Owner{app.Port(): game}
	r := &Redirector{
		NAT:        NewNAT(50000, 50010),
		Owners:     NewOwners(),
		TableFirst: true,
		Rules: func() []Rule {
			return []Rule{
				{Kind: "name", Pattern: "game.exe", Target: Target{Action: "core"}},
				{Kind: "name", Pattern: "blocked.exe", Target: Target{Action: "reject"}},
			}
		},
		Fallback: func(k FlowKey) (Owner, bool) {
			lookups++
			o, ok := owners[k.Local.Port()]
			return o, ok
		},
		TCPPort: 7000,
		UDPPort: 7001,
	}
	decide := func(b []byte, final bool) Action {
		p, err := Parse(b)
		if err != nil {
			t.Fatal(err)
		}
		return r.Decide(p, final)
	}
	// TCP SYN of the game: looked up, reflected.
	if a := decide(packet(ProtoTCP, app, remote, FlagSYN, ""), false); a != Reflect || lookups != 1 {
		t.Fatalf("syn: %v, lookups %d", a, lookups)
	}
	// Established TCP of someone else: passes without a lookup.
	other := netip.MustParseAddrPort("192.168.1.5:40000")
	if a := decide(packet(ProtoTCP, other, remote, FlagACK, "x"), false); a != Pass || lookups != 1 {
		t.Fatalf("ack: %v, lookups %d", a, lookups)
	}
	// A SYN whose owner is not in the table yet: held, then passed.
	if a := decide(packet(ProtoTCP, other, remote, FlagSYN, ""), false); a != Hold {
		t.Fatalf("unknown syn: %v", a)
	}
	if a := decide(packet(ProtoTCP, other, remote, FlagSYN, ""), true); a != Pass || r.Stats.Misses.Load() != 1 {
		t.Fatalf("final: %v", a)
	}
	// UDP of an unchosen program: one lookup, then remembered.
	browser := netip.MustParseAddrPort("192.168.1.5:55555")
	owners[browser.Port()] = Owner{PID: 20, Path: `C:\B\browser.exe`}
	n := lookups
	for i := 0; i < 5; i++ {
		if a := decide(packet(ProtoUDP, browser, remote, 0, "q"), false); a != Pass {
			t.Fatalf("udp pass: %v", a)
		}
	}
	if lookups != n+1 || r.SeenLen() != 1 {
		t.Fatalf("udp lookups %d (was %d), seen %d", lookups, n, r.SeenLen())
	}
	// Rejected UDP stays dropped.
	blocked := netip.MustParseAddrPort("192.168.1.5:56666")
	owners[blocked.Port()] = Owner{PID: 30, Path: `C:\X\blocked.exe`}
	for i := 0; i < 2; i++ {
		if a := decide(packet(ProtoUDP, blocked, remote, 0, "q"), false); a != Drop {
			t.Fatalf("udp reject: %v", a)
		}
	}
	// The game's UDP is reflected (a NAT flow, not the seen cache).
	gameUDP := netip.MustParseAddrPort("192.168.1.5:50001")
	if a := decide(packet(ProtoUDP, gameUDP, remote, 0, "q"), false); a != Reflect {
		t.Fatalf("game udp: %v", a)
	}
	// Idle flows are forgotten.
	r.expireSeen(-time.Second)
	if r.SeenLen() != 0 {
		t.Fatal("seen not expired")
	}
}

// A flow that must be proxied is dropped when no NAT port is left, never
// passed straight out (review 0.7.5 #5).
func TestNATFullDropsProxiedFlow(t *testing.T) {
	game := Owner{PID: 10, Path: `E:\Game\game.exe`}
	r := &Redirector{
		NAT:        NewNAT(50000, 50000), // one port
		Owners:     NewOwners(),
		TableFirst: true,
		Rules:      func() []Rule { return []Rule{{Kind: "name", Pattern: "game.exe", Target: Target{Action: "core"}}} },
		Fallback:   func(FlowKey) (Owner, bool) { return game, true },
		TCPPort:    7000, UDPPort: 7001,
	}
	first := netip.MustParseAddrPort("192.168.1.5:50001")
	second := netip.MustParseAddrPort("192.168.1.5:50002")
	p1, _ := Parse(packet(ProtoTCP, first, remote, FlagSYN, ""))
	if a := r.Decide(p1, false); a != Reflect {
		t.Fatalf("first: %v", a)
	}
	p2, _ := Parse(packet(ProtoTCP, second, remote, FlagSYN, ""))
	if a := r.Decide(p2, false); a != Drop || r.Stats.NATFull.Load() != 1 {
		t.Fatalf("second: %v, nat_full %d", a, r.Stats.NATFull.Load())
	}
}
