package engine

// M2-ENG-01 rounds 10 and 11 (runtime contract: nothing that runs changes
// before a refusal): a reload whose Android TUN topology differs, and a
// Start while running, are refused before the Xray plugin, mihomo, WireGuard
// or the TUN change. The plugin is this test binary run as a fake Xray
// (TestMain, core/xrayplug/xraytest) under the engine's own supervisor.

import (
	"errors"
	"fmt"
	"net"
	"os"
	"reflect"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
	LC "github.com/metacubex/mihomo/listener/config"
	"github.com/metacubex/mihomo/tunnel"

	"github.com/seweratian/mimox/core/xrayplug"
	"github.com/seweratian/mimox/core/xrayplug/xraytest"
)

func TestMain(m *testing.M) {
	if mode := os.Getenv(xraytest.Env); mode != "" {
		xraytest.Main(mode)
		return
	}
	if os.Getenv(fakeProxyOccupantEnv) == "1" {
		runFakeProxyOccupantHelper()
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

// androidRunning makes the engine run on an Android VPN (TunFd 42, IPv6 in
// its TUN, ipv6 as given) with the old plugin config under the engine's
// supervisor and a sentinel WireGuard list; the test restores the engine.
func androidRunning(t *testing.T, bin string, oldPort int, ipv6 bool) (old []byte, pid int, wgs []*dualStackWG) {
	t.Helper()
	oldX, err := xrayplug.Extract([]byte(xrayPart(oldPort, "u-old", "out-1")))
	if err != nil {
		t.Fatal(err)
	}
	if err := xrayplug.Default.Apply(bin, oldX); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(xrayplug.Default.Stop)
	cfg, err := parse([]byte(fmt.Sprintf("mixed-port: 0\nipv6: %v\nmode: rule\nrules:\n  - MATCH,DIRECT\n", ipv6)))
	if err != nil {
		t.Fatal(err)
	}
	applyManaged(cfg, Options{TunFd: 42})
	wgs = []*dualStackWG{nil}
	mu.Lock()
	prevRunning, prevCurrent, prevTun, prevWGs := running, current, currentTun, activeWGs
	running = true
	current = Options{HomeDir: t.TempDir(), TunFd: 42, XrayBin: bin}
	currentTun = cfg.General.Tun
	activeWGs = wgs
	mu.Unlock()
	t.Cleanup(func() {
		mu.Lock()
		running, current, currentTun, activeWGs = prevRunning, prevCurrent, prevTun, prevWGs
		mu.Unlock()
	})
	return oldX, xrayplug.Default.Pid(), wgs
}

// newConfig is a config with ipv6 as given, a new plugin inbound on port
// and outbound, a new node through it (X-new) and a WireGuard node (WG-new).
func newConfig(port int, ipv6 bool) string {
	return fmt.Sprintf(`mixed-port: 0
ipv6: %v
mode: rule
proxies:
  - {name: X-new, type: socks5, server: 127.0.0.1, port: %d, username: u-new, password: p}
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
`, ipv6, port) + xrayPart(port, "u-new", "out-2")
}

// unchanged fails t unless the engine still runs what androidRunning set
// up: the same plugin process with its old config, nothing listening on
// newPort, no new node in mihomo, the same WireGuard list and TUN.
func unchanged(t *testing.T, bin string, oldX []byte, pid, newPort int, wgs []*dualStackWG, tun LC.Tun) {
	t.Helper()
	if got := xrayplug.Default.Pid(); got != pid || got == 0 {
		t.Fatalf("plugin pid %d after the refusal, want the old %d still running", got, pid)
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
	defer mu.Unlock()
	if len(activeWGs) != 1 || &activeWGs[0] != &wgs[0] {
		t.Fatal("the active WireGuard devices changed")
	}
	if !reflect.DeepEqual(currentTun, tun) {
		t.Fatal("the running TUN changed")
	}
	if !running {
		t.Fatal("the engine no longer runs")
	}
}

func TestReloadRefusesAnAndroidTunChangeBeforeTouchingXrayMihomoOrWireGuard(t *testing.T) {
	bin := xraytest.Bin(t, "listen")
	oldPort, newPort := freePort(t), freePort(t)
	oldX, pid, wgs := androidRunning(t, bin, oldPort, true)
	tun := currentTun
	newYAML := newConfig(newPort, false)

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
	unchanged(t, bin, oldX, pid, newPort, wgs, tun)
	if len(currentTun.Inet6Address) == 0 {
		t.Fatal("the running TUN lost its IPv6")
	}
}

// Round 11: Start is a cold start only. While the engine runs (here on an
// Android VPN), Start with other options and a new config is refused before
// C.Path, the plugin, WireGuard, mihomo or the TUN change, whether or not
// the TUN topology would differ.
func TestStartWhileRunningIsRefusedBeforeChangingAnything(t *testing.T) {
	bin := xraytest.Bin(t, "listen")
	for _, ipv6 := range []bool{true, false} {
		t.Run(fmt.Sprintf("ipv6=%v", ipv6), func(t *testing.T) {
			oldPort, newPort := freePort(t), freePort(t)
			oldX, pid, wgs := androidRunning(t, bin, oldPort, true)
			tun := currentTun
			prevHome, prevCfg := C.Path.HomeDir(), C.Path.Config()
			t.Cleanup(func() { C.SetHomeDir(prevHome); C.SetConfig(prevCfg) })
			C.SetHomeDir(current.HomeDir)
			homeA, cfgA, optsA := C.Path.HomeDir(), C.Path.Config(), current

			err := Start(Options{HomeDir: t.TempDir(), TunFd: 43, XrayBin: bin}, []byte(newConfig(newPort, ipv6)))
			if !errors.Is(err, ErrAlreadyRunning) {
				t.Fatalf("Start = %v, want ErrAlreadyRunning", err)
			}
			unchanged(t, bin, oldX, pid, newPort, wgs, tun)
			if C.Path.HomeDir() != homeA || C.Path.Config() != cfgA {
				t.Fatalf("C.Path moved to %s, %s", C.Path.HomeDir(), C.Path.Config())
			}
			mu.Lock()
			same := current == optsA
			mu.Unlock()
			if !same {
				t.Fatal("the options of the running engine changed")
			}
		})
	}
}
