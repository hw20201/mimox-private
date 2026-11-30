package ovpnplug

import (
	"context"
	"encoding/binary"
	"io"
	"net"
	"testing"
	"time"

	"github.com/metacubex/gvisor/pkg/buffer"
	"github.com/metacubex/gvisor/pkg/tcpip"
	"github.com/metacubex/gvisor/pkg/tcpip/adapters/gonet"
	"github.com/metacubex/gvisor/pkg/tcpip/header"
	"github.com/metacubex/gvisor/pkg/tcpip/link/channel"
	"github.com/metacubex/gvisor/pkg/tcpip/network/ipv4"
	"github.com/metacubex/gvisor/pkg/tcpip/stack"
	"github.com/metacubex/gvisor/pkg/tcpip/transport/tcp"
)

func TestExtractAndValidate(t *testing.T) {
	validYAML := []byte(`
mode: rule
x-mimox-openvpn:
  nodes:
    - name: HomeVPN
      listen: 127.0.0.1
      port: 23456
      socksUser: u1
      socksPass: p1
      remote: vpn.example.com
      remotePort: 1194
      proto: udp
      username: alice
      password: secret
      cipher: AES-256-GCM
      auth: SHA256
`)
	cfg, err := Extract(validYAML)
	if err != nil {
		t.Fatalf("Extract valid: %v", err)
	}
	if cfg == nil || len(cfg.Nodes) != 1 {
		t.Fatalf("expected 1 node, got %+v", cfg)
	}
	if err := Validate(cfg); err != nil {
		t.Fatalf("Validate valid: %v", err)
	}

	// Non-loopback listen must be rejected.
	badListen := *cfg
	badListen.Nodes = []NodeConfig{cfg.Nodes[0]}
	badListen.Nodes[0].Listen = "0.0.0.0"
	if err := Validate(&badListen); err == nil {
		t.Fatal("expected non-loopback listen to fail validation")
	}

	// Missing auth must be rejected.
	noAuth := *cfg
	noAuth.Nodes = []NodeConfig{cfg.Nodes[0]}
	noAuth.Nodes[0].Username = ""
	noAuth.Nodes[0].Password = ""
	if err := Validate(&noAuth); err == nil {
		t.Fatal("expected missing auth to fail validation")
	}
}

// packetPipe connects two in-memory L3 endpoints (client gVisor <-> mock server gVisor).
type packetPipe struct {
	rx     <-chan []byte
	tx     chan<- []byte
	closed chan struct{}
}

func (p *packetPipe) Read(b []byte) (int, error) {
	select {
	case pkt, ok := <-p.rx:
		if !ok {
			return 0, io.EOF
		}
		return copy(b, pkt), nil
	case <-p.closed:
		return 0, net.ErrClosed
	}
}

func (p *packetPipe) Write(b []byte) (int, error) {
	cp := append([]byte(nil), b...)
	select {
	case p.tx <- cp:
		return len(b), nil
	case <-p.closed:
		return 0, net.ErrClosed
	}
}

func (p *packetPipe) Close() error {
	select {
	case <-p.closed:
	default:
		close(p.closed)
	}
	return nil
}

func TestSocksBridgeAuthAndEndToEndNetstackEcho(t *testing.T) {
	// Spin up a peer gVisor stack at 10.8.0.1:9000 echoing TCP data, connected to
	// our nodeBridge's netstack (10.8.0.2) via an in-memory L3 packet pipe.
	c2s := make(chan []byte, 256)
	s2c := make(chan []byte, 256)
	clientPipe := &packetPipe{rx: s2c, tx: c2s, closed: make(chan struct{})}

	srvStack := stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol},
	})
	defer srvStack.Close()
	srvEp := channel.New(256, defaultMTU, "")
	if err := srvStack.CreateNIC(nicID, srvEp); err != nil {
		t.Fatalf("srv CreateNIC: %s", err)
	}
	srvAddr := tcpip.AddrFrom4([4]byte{10, 8, 0, 1})
	if err := srvStack.AddProtocolAddress(nicID, tcpip.ProtocolAddress{
		Protocol:          ipv4.ProtocolNumber,
		AddressWithPrefix: srvAddr.WithPrefix(),
	}, stack.AddressProperties{}); err != nil {
		t.Fatalf("srv AddProtocolAddress: %s", err)
	}
	srvStack.SetRouteTable([]tcpip.Route{{Destination: header.IPv4EmptySubnet, NIC: nicID}})

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	// Pump packets between packetPipe and server gVisor stack.
	go func() {
		for {
			select {
			case pkt := <-c2s:
				pb := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(pkt)})
				srvEp.InjectInbound(ipv4.ProtocolNumber, pb)
				pb.DecRef()
			case <-ctx.Done():
				return
			}
		}
	}()
	go func() {
		for {
			pb := srvEp.ReadContext(ctx)
			if pb == nil {
				return
			}
			v := pb.ToView()
			pb.DecRef()
			raw := append([]byte(nil), v.AsSlice()...)
			v.Release()
			select {
			case s2c <- raw:
			case <-ctx.Done():
				return
			}
		}
	}()

	ln, err := gonet.ListenTCP(srvStack, tcpip.FullAddress{NIC: nicID, Addr: srvAddr, Port: 9000}, ipv4.ProtocolNumber)
	if err != nil {
		t.Fatalf("srv ListenTCP: %v", err)
	}
	defer ln.Close()
	go func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			go func(conn net.Conn) {
				defer conn.Close()
				_, _ = io.Copy(conn, conn)
			}(c)
		}
	}()

	// Pick a free loopback port.
	probe, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := probe.Addr().(*net.TCPAddr).Port
	_ = probe.Close()

	bridge, err := startNodeBridge(NodeConfig{
		Name:      "MockOVPN",
		Listen:    "127.0.0.1",
		Port:      port,
		SocksUser: "mimo",
		SocksPass: "pass123",
	}, func(_ context.Context, _ NodeConfig) (io.ReadWriteCloser, net.IP, error) {
		return clientPipe, net.IPv4(10, 8, 0, 2), nil
	})
	if err != nil {
		t.Fatalf("startNodeBridge: %v", err)
	}
	defer bridge.close()

	// 1. Wrong SOCKS5 password must be rejected.
	badConn, err := net.DialTimeout("tcp", bridge.ln.Addr().String(), 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer badConn.Close()
	_, _ = badConn.Write([]byte{0x05, 0x01, 0x02})
	var mrep [2]byte
	if _, err := io.ReadFull(badConn, mrep[:]); err != nil || mrep != [2]byte{0x05, 0x02} {
		t.Fatalf("unexpected method reply: %v %v", mrep, err)
	}
	_, _ = badConn.Write([]byte{0x01, 4, 'm', 'i', 'm', 'o', 5, 'w', 'r', 'o', 'n', 'g'})
	var arep [2]byte
	if _, err := io.ReadFull(badConn, arep[:]); err != nil || arep[1] == 0x00 {
		t.Fatalf("expected auth rejection, got %v %v", arep, err)
	}

	// 2. Valid SOCKS5 auth + CONNECT 10.8.0.1:9000 echoes through the gVisor tunnel.
	conn, err := net.DialTimeout("tcp", bridge.ln.Addr().String(), 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))

	_, _ = conn.Write([]byte{0x05, 0x01, 0x02})
	if _, err := io.ReadFull(conn, mrep[:]); err != nil || mrep != [2]byte{0x05, 0x02} {
		t.Fatalf("method reply: %v %v", mrep, err)
	}
	_, _ = conn.Write([]byte{0x01, 4, 'm', 'i', 'm', 'o', 7, 'p', 'a', 's', 's', '1', '2', '3'})
	if _, err := io.ReadFull(conn, arep[:]); err != nil || arep != [2]byte{0x01, 0x00} {
		t.Fatalf("auth reply: %v %v", arep, err)
	}

	req := []byte{0x05, 0x01, 0x00, 0x01, 10, 8, 0, 1, 0, 0}
	binary.BigEndian.PutUint16(req[8:10], 9000)
	_, _ = conn.Write(req)
	var crep [10]byte
	if _, err := io.ReadFull(conn, crep[:]); err != nil || crep[1] != 0x00 {
		t.Fatalf("connect reply: %v %v", crep, err)
	}

	msg := []byte("hello-openvpn-netstack")
	if _, err := conn.Write(msg); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len(msg))
	if _, err := io.ReadFull(conn, got); err != nil {
		t.Fatal(err)
	}
	if string(got) != string(msg) {
		t.Fatalf("echo mismatch: got %q, want %q", got, msg)
	}
}
