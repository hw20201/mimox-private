package engine

// SPEC §6.4 acceptance: every sample in plugins/xray/acceptance/samples.json
// runs as a real Xray server on loopback. The app-side path is the real one:
// mihomo (this engine) → socks5 → Xray plugin (supervised child) → server →
// local targets. Each sample checks TCP (by domain), UDP and DNS, then kills
// the plugin process and checks that it comes back and carries traffic again.
//
//	go test ./engine -run TestXrayAcceptance -v
//
// Needs the plugin binary: XRAY_BIN, or build/core/xray.exe from
// plugins/xray/build.ps1. Nothing here touches the system proxy.

import (
	"bufio"
	"bytes"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/miekg/dns"

	"github.com/seweratian/mimox/core/xrayplug"
)

type xraySample struct {
	Name     string         `json:"name"`
	Link     string         `json:"link"`
	Server   map[string]any `json:"server"`
	Outbound map[string]any `json:"outbound"`
}

const samplePort = 10086

func xrayBin(t *testing.T) string {
	if b := os.Getenv("XRAY_BIN"); b != "" {
		return b
	}
	name := "xray"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	p, _ := filepath.Abs(filepath.Join("..", "..", "build", "core", name))
	if _, err := os.Stat(p); err != nil {
		t.Skip("no Xray plugin binary; run plugins/xray/build.ps1 or set XRAY_BIN")
	}
	return p
}

func loadSamples(t *testing.T) []xraySample {
	buf, err := os.ReadFile(filepath.Join("..", "..", "plugins", "xray", "acceptance", "samples.json"))
	if err != nil {
		t.Fatal(err)
	}
	var doc struct {
		Samples []xraySample `json:"samples"`
	}
	if err := json.Unmarshal(buf, &doc); err != nil {
		t.Fatal(err)
	}
	return doc.Samples
}

// withPort replaces the sample's placeholder server port in an outbound.
func withPort(v any, port int) any {
	switch x := v.(type) {
	case map[string]any:
		out := map[string]any{}
		for k, e := range x {
			if k == "port" {
				if f, ok := e.(float64); ok && int(f) == samplePort {
					out[k] = port
					continue
				}
			}
			out[k] = withPort(e, port)
		}
		return out
	case []any:
		out := make([]any, len(x))
		for i, e := range x {
			out[i] = withPort(e, port)
		}
		return out
	}
	return v
}

// pluginConfig has the same shape the app generates (lib/domain/xray_plugin.dart).
func pluginConfig(inPort int, user, pass string, outbound map[string]any) map[string]any {
	ob := map[string]any{"tag": "out-1"}
	for k, v := range outbound {
		ob[k] = v
	}
	return map[string]any{
		"log": map[string]any{"loglevel": "warning"},
		"inbounds": []any{map[string]any{
			"tag": "in-1", "listen": "127.0.0.1", "port": inPort, "protocol": "socks",
			"settings": map[string]any{
				"auth": "password", "udp": true, "ip": "127.0.0.1",
				"accounts": []any{map[string]any{"user": user, "pass": pass}},
			},
		}},
		"outbounds": []any{ob},
		"routing": map[string]any{"rules": []any{
			map[string]any{"type": "field", "inboundTag": []any{"in-1"}, "outboundTag": "out-1"},
		}},
	}
}

// ---------------------------------------------------------------- targets

type targets struct {
	httpPort, echoPort, dnsPort int
	// ip the targets listen on; tcpHost is how checkTCP names it ("localhost"
	// for loopback, so the name is resolved at the far end).
	ip, tcpHost string
	close       func()
}

func startTargets(t *testing.T) targets { return startTargetsOn(t, "127.0.0.1") }

// startTargetsOn listens on [ip]. A userspace WireGuard stack drops packets
// for 127.0.0.1 that arrive through the tunnel, so the WireGuard test uses a
// LAN address instead.
func startTargetsOn(t *testing.T, ip string) targets {
	hl, err := net.Listen("tcp", net.JoinHostPort(ip, "0"))
	if err != nil {
		t.Fatal(err)
	}
	hs := &http.Server{Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, "mimox-ok "+r.Host)
	})}
	go hs.Serve(hl)

	ec, err := net.ListenPacket("udp", net.JoinHostPort(ip, "0"))
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		buf := make([]byte, 2048)
		for {
			n, addr, err := ec.ReadFrom(buf)
			if err != nil {
				return
			}
			ec.WriteTo(append([]byte("echo:"), buf[:n]...), addr)
		}
	}()

	dc, err := net.ListenPacket("udp", net.JoinHostPort(ip, "0"))
	if err != nil {
		t.Fatal(err)
	}
	ds := &dns.Server{PacketConn: dc, Handler: dns.HandlerFunc(func(w dns.ResponseWriter, q *dns.Msg) {
		m := new(dns.Msg)
		m.SetReply(q)
		if len(q.Question) == 1 && q.Question[0].Qtype == dns.TypeA {
			rr, _ := dns.NewRR(q.Question[0].Name + " 60 IN A 10.9.8.7")
			m.Answer = append(m.Answer, rr)
		}
		w.WriteMsg(m)
	})}
	go ds.ActivateAndServe()

	tcpHost := ip
	if ip == "127.0.0.1" {
		tcpHost = "localhost"
	}
	return targets{
		ip:       ip,
		tcpHost:  tcpHost,
		httpPort: hl.Addr().(*net.TCPAddr).Port,
		echoPort: ec.LocalAddr().(*net.UDPAddr).Port,
		dnsPort:  dc.LocalAddr().(*net.UDPAddr).Port,
		close: func() {
			hs.Close()
			ec.Close()
			ds.Shutdown()
		},
	}
}

// ---------------------------------------------------------------- socks5 client (no auth)

func socksHandshake(c net.Conn, cmd byte, host string, port int) (net.Addr, error) {
	c.SetDeadline(time.Now().Add(8 * time.Second))
	if _, err := c.Write([]byte{5, 1, 0}); err != nil {
		return nil, err
	}
	r := make([]byte, 2)
	if _, err := io.ReadFull(c, r); err != nil || r[1] != 0 {
		return nil, fmt.Errorf("socks auth: %v %v", r, err)
	}
	req := []byte{5, cmd, 0}
	req = append(req, socksAddr(host, port)...)
	if _, err := c.Write(req); err != nil {
		return nil, err
	}
	h := make([]byte, 4)
	if _, err := io.ReadFull(c, h); err != nil {
		return nil, err
	}
	if h[1] != 0 {
		return nil, fmt.Errorf("socks reply %d", h[1])
	}
	var ip net.IP
	switch h[3] {
	case 1:
		ip = make(net.IP, 4)
	case 4:
		ip = make(net.IP, 16)
	default:
		return nil, fmt.Errorf("socks bind atyp %d", h[3])
	}
	if _, err := io.ReadFull(c, ip); err != nil {
		return nil, err
	}
	p := make([]byte, 2)
	if _, err := io.ReadFull(c, p); err != nil {
		return nil, err
	}
	c.SetDeadline(time.Time{})
	return &net.UDPAddr{IP: ip, Port: int(binary.BigEndian.Uint16(p))}, nil
}

func socksAddr(host string, port int) []byte {
	var b []byte
	if ip := net.ParseIP(host); ip != nil && ip.To4() != nil {
		b = append([]byte{1}, ip.To4()...)
	} else {
		b = append([]byte{3, byte(len(host))}, host...)
	}
	return binary.BigEndian.AppendUint16(b, uint16(port))
}

func checkTCP(mixed int, tg targets) error {
	c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", mixed), 3*time.Second)
	if err != nil {
		return err
	}
	defer c.Close()
	// By domain: the name travels mihomo → Xray → server, which resolves it.
	if _, err := socksHandshake(c, 1, tg.tcpHost, tg.httpPort); err != nil {
		return err
	}
	c.SetDeadline(time.Now().Add(8 * time.Second))
	fmt.Fprintf(c, "GET / HTTP/1.1\r\nHost: acceptance.test\r\nConnection: close\r\n\r\n")
	resp, err := http.ReadResponse(bufio.NewReader(c), nil)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	if !strings.Contains(string(body), "mimox-ok acceptance.test") {
		return fmt.Errorf("unexpected body %q", body)
	}
	return nil
}

// udpExchange sends one datagram through a socks5 UDP association.
func udpExchange(mixed int, host string, port int, payload []byte) ([]byte, error) {
	ctl, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", mixed), 3*time.Second)
	if err != nil {
		return nil, err
	}
	defer ctl.Close()
	relay, err := socksHandshake(ctl, 3, "0.0.0.0", 0)
	if err != nil {
		return nil, err
	}
	ra := relay.(*net.UDPAddr)
	if ra.IP.IsUnspecified() {
		ra.IP = net.IPv4(127, 0, 0, 1)
	}
	uc, err := net.DialUDP("udp", nil, ra)
	if err != nil {
		return nil, err
	}
	defer uc.Close()
	pkt := append([]byte{0, 0, 0}, socksAddr(host, port)...)
	pkt = append(pkt, payload...)
	buf := make([]byte, 4096)
	// UDP can drop the first datagram while the chain warms up: retry.
	for i := 0; i < 5; i++ {
		uc.Write(pkt)
		uc.SetReadDeadline(time.Now().Add(1500 * time.Millisecond))
		n, err := uc.Read(buf)
		if err != nil {
			continue
		}
		if n < 10 || buf[3] != 1 {
			return nil, fmt.Errorf("bad udp reply header")
		}
		return append([]byte(nil), buf[10:n]...), nil
	}
	return nil, errors.New("no udp reply")
}

func checkUDP(mixed int, tg targets) error {
	got, err := udpExchange(mixed, tg.ip, tg.echoPort, []byte("ping-mimox"))
	if err != nil {
		return err
	}
	if string(got) != "echo:ping-mimox" {
		return fmt.Errorf("udp echo %q", got)
	}
	return nil
}

func checkDNS(mixed int, tg targets) error {
	q := new(dns.Msg)
	q.SetQuestion("node.acceptance.test.", dns.TypeA)
	wire, _ := q.Pack()
	got, err := udpExchange(mixed, tg.ip, tg.dnsPort, wire)
	if err != nil {
		return err
	}
	m := new(dns.Msg)
	if err := m.Unpack(got); err != nil {
		return err
	}
	if len(m.Answer) != 1 || !strings.Contains(m.Answer[0].String(), "10.9.8.7") {
		return fmt.Errorf("dns answer %v", m.Answer)
	}
	return nil
}

// ---------------------------------------------------------------- servers

func startXrayServer(t *testing.T, bin string, s xraySample) (int, func()) {
	port := freePort(t)
	in := map[string]any{"listen": "127.0.0.1", "port": port}
	for k, v := range s.Server {
		in[k] = v
	}
	cfg, _ := json.Marshal(map[string]any{
		"log":       map[string]any{"loglevel": "warning"},
		"inbounds":  []any{in},
		"outbounds": []any{map[string]any{"protocol": "freedom", "settings": map[string]any{"domainStrategy": "UseIPv4"}}},
	})
	cmd := exec.Command(bin, "run", "-config", "stdin:")
	cmd.Stdin = bytes.NewReader(cfg)
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(8 * time.Second)
	if ss, _ := s.Server["streamSettings"].(map[string]any); ss["network"] == "hysteria" || s.Server["protocol"] == "wireguard" {
		// QUIC listens on UDP: there is no TCP port to dial, and on Windows a
		// probe bind succeeds even while Xray holds the port. Give it a moment
		// and make sure it is still running.
		time.Sleep(1500 * time.Millisecond)
		if cmd.ProcessState != nil {
			t.Fatalf("%s server exited: %s", s.Name, out.String())
		}
		return port, func() { cmd.Process.Kill(); cmd.Wait() }
	}
	for {
		c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 200*time.Millisecond)
		if err == nil {
			c.Close()
			break
		}
		if time.Now().After(deadline) {
			cmd.Process.Kill()
			t.Fatalf("%s server did not start: %s", s.Name, out.String())
		}
		time.Sleep(50 * time.Millisecond)
	}
	return port, func() { cmd.Process.Kill(); cmd.Wait() }
}

func TestXrayAcceptance(t *testing.T) {
	bin := xrayBin(t)
	samples := loadSamples(t)
	tg := startTargets(t)
	defer tg.close()

	home, err := os.MkdirTemp("", "mimox-xray-acceptance-")
	if err != nil {
		t.Fatal(err)
	}
	ctl := fmt.Sprintf("127.0.0.1:%d", freePort(t))
	defer Stop()

	type row struct{ name, tcp, udp, dns, recover string }
	var rows []row
	mark := func(err error) string {
		if err != nil {
			return "FAIL"
		}
		return "ok"
	}
	for _, s := range samples {
		t.Run(s.Name, func(t *testing.T) {
			srvPort, stopSrv := startXrayServer(t, bin, s)
			defer stopSrv()

			mixed, inPort := freePort(t), freePort(t)
			plug := pluginConfig(inPort, "u-"+s.Name, "p-secret", withPort(s.Outbound, srvPort).(map[string]any))
			plugJSON, _ := json.Marshal(plug)
			cfg := fmt.Sprintf(`mixed-port: %d
mode: rule
log-level: warning
ipv6: false
proxies:
  - {name: node, type: socks5, server: 127.0.0.1, port: %d, username: "u-%s", password: p-secret, udp: true}
rules:
  - MATCH,node
%s: %s
`, mixed, inPort, s.Name, xrayplug.Key, plugJSON)

			if err := ValidateWithXray(home, bin, []byte(cfg)); err != nil {
				t.Fatalf("validate: %v", err)
			}
			// The first sample starts the engine; the next ones reload it, as
			// mimox-svc does (Start is a cold start only).
			apply := func() error { return Reload([]byte(cfg)) }
			if !Running() {
				apply = func() error {
					return Start(Options{HomeDir: home, ControllerAddr: ctl, Secret: "s", XrayBin: bin}, []byte(cfg))
				}
			}
			if err := apply(); err != nil {
				t.Fatalf("start: %v", err)
			}
			waitListen(t, mixed)

			r := row{name: s.Name}
			eTCP, eUDP, eDNS := checkTCP(mixed, tg), checkUDP(mixed, tg), checkDNS(mixed, tg)
			r.tcp, r.udp, r.dns = mark(eTCP), mark(eUDP), mark(eDNS)
			for _, e := range []error{eTCP, eUDP, eDNS} {
				if e != nil {
					t.Error(e)
				}
			}

			// Kill the plugin; the supervisor must bring it back.
			pid := xrayplug.Default.Pid()
			if pid == 0 {
				t.Fatal("plugin is not running")
			}
			before := xrayplug.Default.Restarts()
			p, _ := os.FindProcess(pid)
			p.Kill()
			var eRec error = errors.New("plugin did not come back")
			for deadline := time.Now().Add(12 * time.Second); time.Now().Before(deadline); time.Sleep(200 * time.Millisecond) {
				if xrayplug.Default.Restarts() > before && xrayplug.Default.Running() && xrayplug.Default.Pid() != pid {
					eRec = checkTCP(mixed, tg)
					if eRec == nil {
						break
					}
				}
			}
			r.recover = mark(eRec)
			if eRec != nil {
				t.Error(eRec)
			}
			rows = append(rows, r)
		})
	}

	// Stop takes the plugin down too.
	Stop()
	if xrayplug.Default.Running() {
		t.Error("plugin still running after Stop")
	}

	var b strings.Builder
	fmt.Fprintf(&b, "\n%-16s %-5s %-5s %-5s %s\n", "sample", "TCP", "UDP", "DNS", "kill→recover")
	for _, r := range rows {
		fmt.Fprintf(&b, "%-16s %-5s %-5s %-5s %s\n", r.name, r.tcp, r.udp, r.dns, r.recover)
	}
	t.Log(b.String())
}

func waitListen(t *testing.T, port int) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
		c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", port), 200*time.Millisecond)
		if err == nil {
			c.Close()
			return
		}
	}
	t.Fatalf("port %d not listening", port)
}

// TestHysteria2OnMihomo runs the hy2 sample's server with mihomo's own
// Hysteria2 client (no plugin): the node form offers both engines for
// Hysteria2, so both must reach the same server (salamander + pinned cert).
func TestHysteria2OnMihomo(t *testing.T) {
	bin := xrayBin(t)
	var s xraySample
	for _, x := range loadSamples(t) {
		if x.Name == "hy2-salamander" {
			s = x
		}
	}
	if s.Name == "" {
		t.Fatal("no hy2-salamander sample")
	}
	tls := s.Outbound["streamSettings"].(map[string]any)["tlsSettings"].(map[string]any)
	pin := tls["pinnedPeerCertSha256"].(string)

	tg := startTargets(t)
	defer tg.close()
	srvPort, stopSrv := startXrayServer(t, bin, s)
	defer stopSrv()
	home, err := os.MkdirTemp("", "mimox-hy2-mihomo-")
	if err != nil {
		t.Fatal(err)
	}
	mixed := freePort(t)
	cfg := fmt.Sprintf(`mixed-port: %d
mode: rule
log-level: warning
ipv6: false
proxies:
  - {name: node, type: hysteria2, server: 127.0.0.1, port: %d, password: mimox-test, sni: hy2.mimox.test, obfs: salamander, obfs-password: mimox-obfs, fingerprint: %s, udp: true}
rules:
  - MATCH,node
`, mixed, srvPort, pin)
	if err := Start(Options{HomeDir: home, ControllerAddr: fmt.Sprintf("127.0.0.1:%d", freePort(t)), Secret: "s"}, []byte(cfg)); err != nil {
		t.Fatalf("start: %v", err)
	}
	defer Stop()
	waitListen(t, mixed)
	for name, check := range map[string]func(int, targets) error{"tcp": checkTCP, "udp": checkUDP, "dns": checkDNS} {
		if err := check(mixed, tg); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
}

// TestWireGuardBothCores: the node form offers WireGuard on both engines
// (lib/domain/node_builder.dart). One Xray WireGuard server; the Xray plugin
// with the outbound the form builds, then mihomo's own client, must both
// carry TCP, UDP and DNS. Keys are test-only (xray wg).
func TestWireGuardBothCores(t *testing.T) {
	const (
		srvPriv = "mMDj+/uLa818YBxmI1aIjwHVa1976YjvOr1jLb6YXHc="
		srvPub  = "GNKdkNOL4AoN6tbmVVEpBxOeaYe3cW3rwgjlNzCwgyQ="
		cliPriv = "oDSaMOgOrTmOv+bGxy5dddTEDyuv7YbpgLDhF6S773I="
		cliPub  = "htfztEepGDv6rGfZRNBXy5YKiEmtz/oIFffq2FKKVmU="
	)
	bin := xrayBin(t)
	lan := lanIPv4(t)
	tg := startTargetsOn(t, lan)
	defer tg.close()
	srv := xraySample{Name: "wireguard", Server: map[string]any{
		"protocol": "wireguard",
		"settings": map[string]any{
			"secretKey": srvPriv,
			"peers":     []any{map[string]any{"publicKey": cliPub, "allowedIPs": []any{"10.0.0.2/32"}}},
		},
	}}
	srvPort, stopSrv := startXrayServer(t, bin, srv)
	defer stopSrv()

	run := func(t *testing.T, name, proxies, plugin string) {
		home, err := os.MkdirTemp("", "mimox-wg-")
		if err != nil {
			t.Fatal(err)
		}
		mixed := freePort(t)
		cfg := fmt.Sprintf(`mixed-port: %d
mode: rule
log-level: warning
ipv6: false
proxies:
%s
rules:
  - MATCH,node
%s`, mixed, proxies, plugin)
		if err := Start(Options{HomeDir: home, ControllerAddr: fmt.Sprintf("127.0.0.1:%d", freePort(t)), Secret: "s", XrayBin: bin}, []byte(cfg)); err != nil {
			t.Fatalf("%s start: %v", name, err)
		}
		defer Stop()
		waitListen(t, mixed)
		for n, check := range map[string]func(int, targets) error{"tcp": checkTCP, "udp": checkUDP, "dns": checkDNS} {
			// The first packets can race the WireGuard handshake (UDP checks
			// retry by themselves): allow a few attempts, and log them.
			var err error
			for try := 1; try <= 3; try++ {
				if err = check(mixed, tg); err == nil {
					if try > 1 {
						t.Logf("%s %s: ok on attempt %d", name, n, try)
					}
					break
				}
				time.Sleep(500 * time.Millisecond)
			}
			if err != nil {
				t.Errorf("%s %s: %v", name, n, err)
			}
		}
	}

	t.Run("xray", func(t *testing.T) {
		inPort := freePort(t)
		ob := map[string]any{
			"protocol": "wireguard",
			"settings": map[string]any{
				"secretKey":   cliPriv,
				"address":     []any{"10.0.0.2/32"},
				"peers":       []any{map[string]any{"publicKey": srvPub, "endpoint": fmt.Sprintf("127.0.0.1:%d", srvPort), "allowedIPs": []any{"0.0.0.0/0", "::/0"}}},
				"noKernelTun": true,
			},
		}
		plug, _ := json.Marshal(pluginConfig(inPort, "u-wg", "p-secret", ob))
		run(t, "xray",
			fmt.Sprintf(`  - {name: node, type: socks5, server: 127.0.0.1, port: %d, username: u-wg, password: p-secret, udp: true}`, inPort),
			fmt.Sprintf("%s: %s", xrayplug.Key, plug))
	})
	t.Run("mihomo", func(t *testing.T) {
		run(t, "mihomo",
			fmt.Sprintf(`  - {name: node, type: wireguard, server: 127.0.0.1, port: %d, private-key: "%s", public-key: "%s", ip: 10.0.0.2, allowed-ips: ["0.0.0.0/0", "::/0"], udp: true}`, srvPort, cliPriv, srvPub),
			"")
	})
}

// lanIPv4 is a non-loopback IPv4 address of this machine (skips the test
// when there is none).
func lanIPv4(t *testing.T) string {
	addrs, _ := net.InterfaceAddrs()
	for _, a := range addrs {
		if n, ok := a.(*net.IPNet); ok && !n.IP.IsLoopback() && n.IP.To4() != nil && !n.IP.IsLinkLocalUnicast() {
			return n.IP.String()
		}
	}
	t.Skip("no LAN IPv4 address")
	return ""
}
