package proxifier

import (
	"net"
	"net/netip"
	"os"
	"strings"
	"testing"
)

// The system-table fallback finds this test's own TCP and UDP sockets (no
// driver needed).
func TestOwnerFromSystemTables(t *testing.T) {
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	c, err := net.Dial("tcp4", l.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	local := c.LocalAddr().(*net.TCPAddr).AddrPort()
	remote := c.RemoteAddr().(*net.TCPAddr).AddrPort()
	pi := newProcInfo()
	o, ok := pi.Fallback(FlowKey{ProtoTCP, local, remote})
	if !ok || o.PID != uint32(os.Getpid()) {
		t.Fatalf("tcp owner %+v %v", o, ok)
	}
	self, _ := os.Executable()
	if !strings.EqualFold(o.Path, self) || o.Created == 0 {
		t.Fatalf("path %q want %q", o.Path, self)
	}

	u, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer u.Close()
	ul := u.LocalAddr().(*net.UDPAddr).AddrPort()
	o, ok = pi.Fallback(FlowKey{ProtoUDP, ul, netip.MustParseAddrPort("203.0.113.1:53")})
	if !ok || o.PID != uint32(os.Getpid()) {
		t.Fatalf("udp owner %+v %v", o, ok)
	}

	if _, ok := pi.Fallback(FlowKey{ProtoTCP, netip.MustParseAddrPort("127.0.0.1:1"), remote}); ok {
		t.Fatal("found an owner for a port nobody uses")
	}
}

func TestAddrFromWords(t *testing.T) {
	// 192.168.1.5 as WinDivert gives it: ::ffff:c0a8:0105, low word first.
	if a := addrFromWords([4]uint32{0xc0a80105, 0x0000ffff, 0, 0}, true); a != netip.MustParseAddr("192.168.1.5") {
		t.Fatal(a)
	}
	// 2001:db8::5
	if a := addrFromWords([4]uint32{0x00000005, 0, 0x00000000, 0x20010db8}, true); a != netip.MustParseAddr("2001:db8::5") {
		t.Fatal(a)
	}
}
