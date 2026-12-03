package engine

// M2-ENG-01 round 10 (runtime contract: the Android VPN topology is checked
// before any change to what runs): a reload whose Android TUN topology
// differs is refused before the Xray plugin, mihomo or WireGuard change.
// The plugin is this test binary run as a fake Xray (TestMain,
// core/xrayplug/xraytest) under the engine's own supervisor.

import (
	"errors"
	"fmt"
	"net"
	"os"
	"testing"
	"time"

	"github.com/metacubex/mihomo/tunnel"

	"github.com/seweratian/mimox/core/xrayplug"
	"github.com/seweratian/mimox/core/xrayplug/xraytest"
)

func TestMain(m *testing.M) {
	if mode := os.Getenv(xraytest.Env); mode != "" {
		xraytest.Main(mode)
		return
	}
	os.Exit(m.Run())
}

// xrayPart is the plugin section of a config: one socks inbound on port
// with its account, one outbound tagged out.
func xrayPart(port int, user, out string) string {
	return fmt.Sprintf(`x-mimox-xray:
  inbounds:
    - tag: in-1
      listen: 127.0.0.1
      port: %d
      protocol: socks
      settings:
        auth: password
        accounts:
          - {user: %s, pass: p}
  outbounds:
    - tag: %s
      protocol: freedom
`, port, user, out)
}

func TestReloadRefusesAnAndroidTunChangeBeforeTouchingXrayMihomoOrWireGuard(t *testing.T) {
	bin := xraytest.Bin(t, "listen")
	oldPort, newPort := freePort(t), freePort(t)

	// What runs: the old plugin config under the engine's supervisor, on an
	// Android VPN with IPv6 in its TUN.
	oldX, err := xrayplug.Extract([]byte(xrayPart(oldPort, "u-old", "out-1")))
	if err != nil {
		t.Fatal(err)
	}
	if err := xrayplug.Default.Apply(bin, oldX); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(xrayplug.Default.Stop)
	pid := xrayplug.Default.Pid()
	cfgV6On, err := parse([]byte("mixed-port: 0\nipv6: true\nmode: rule\nrules:\n  - MATCH,DIRECT\n"))
	if err != nil {
		t.Fatal(err)
	}
	applyManaged(cfgV6On, Options{TunFd: 42})
	wgsBefore := []*dualStackWG{nil}
	mu.Lock()
	prevRunning, prevCurrent, prevTun, prevWGs := running, current, currentTun, activeWGs
	running = true
	current = Options{HomeDir: t.TempDir(), TunFd: 42, XrayBin: bin}
	currentTun = cfgV6On.General.Tun
	activeWGs = wgsBefore
	mu.Unlock()
	t.Cleanup(func() {
		mu.Lock()
		running, current, currentTun, activeWGs = prevRunning, prevCurrent, prevTun, prevWGs
		mu.Unlock()
	})

	// The new config: IPv6 off (another TUN topology), a new plugin inbound
	// and outbound, a new node through it and a WireGuard node.
	newYAML := `mixed-port: 0
ipv6: false
mode: rule
proxies:
  - {name: X-new, type: socks5, server: 127.0.0.1, port: ` + fmt.Sprint(newPort) + `, username: u-new, password: p}
  - name: WG-new
    type: wireguard
    server: 127.0.0.1
    port: 51820
    ip: 10.14.0.2/16
    private-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
    public-key: BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
    udp: true
rules:
  - MATCH,X-new
` + xrayPart(newPort, "u-new", "out-2")

	// The new plugin config starts on its own: only the topology refuses it.
	newX, err := xrayplug.Extract([]byte(newYAML))
	if err != nil {
		t.Fatal(err)
	}
	probe := &xrayplug.Supervisor{}
	if err := probe.Apply(bin, newX); err != nil {
		t.Fatalf("the new plugin config must be startable: %v", err)
	}
	probe.Stop()

	if err := Reload([]byte(newYAML)); !errors.Is(err, ErrTunRestartRequired) {
		t.Fatalf("Reload = %v, want ErrTunRestartRequired", err)
	}

	if got := xrayplug.Default.Pid(); got != pid || got == 0 {
		t.Fatalf("plugin pid %d after the refused reload, want the old %d still running", got, pid)
	}
	if xrayplug.Default.Restarts() != 0 {
		t.Fatal("the old plugin was restarted")
	}
	// Same live process and the supervisor's config unchanged: applying the
	// old config again is a no-op that keeps the pid.
	if err := xrayplug.Default.Apply(bin, oldX); err != nil || xrayplug.Default.Pid() != pid {
		t.Fatalf("the supervisor no longer holds the old config (err %v, pid %d)", err, xrayplug.Default.Pid())
	}
	if c, err := net.DialTimeout("tcp", fmt.Sprintf("127.0.0.1:%d", newPort), 300*time.Millisecond); err == nil {
		c.Close()
		t.Fatal("a plugin listens on the new inbound: a new Xray was started")
	}
	if _, ok := tunnel.Proxies()["X-new"]; ok {
		t.Fatal("mihomo took the new config")
	}
	if _, ok := tunnel.Proxies()["WG-new"]; ok {
		t.Fatal("mihomo took the new WireGuard node")
	}
	mu.Lock()
	same := len(activeWGs) == 1 && &activeWGs[0] == &wgsBefore[0]
	mu.Unlock()
	if !same {
		t.Fatal("the active WireGuard devices changed")
	}
	if currentTun.Inet6Address == nil || len(currentTun.Inet6Address) == 0 {
		t.Fatal("the running TUN topology changed")
	}
}
