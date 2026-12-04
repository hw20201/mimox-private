package engine

import (
	"strconv"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	C "github.com/metacubex/mihomo/constant"
)

// freePort is a loopback port free for both TCP and UDP: mihomo's mixed
// listener binds both, and on Windows a port free for TCP may be held or
// reserved for UDP.
func freePort(t *testing.T) int {
	t.Helper()
	for i := 0; i < 50; i++ {
		l, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			t.Fatal(err)
		}
		port := l.Addr().(*net.TCPAddr).Port
		u, err := net.ListenPacket("udp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port)))
		l.Close()
		if err == nil {
			u.Close()
			return port
		}
	}
	t.Fatal("no loopback port free for both TCP and UDP")
	return 0
}

func get(url, secret string) (int, error) {
	req, _ := http.NewRequest("GET", url, nil)
	if secret != "" {
		req.Header.Set("Authorization", "Bearer "+secret)
	}
	c := http.Client{Timeout: 2 * time.Second}
	resp, err := c.Do(req)
	if err != nil {
		return 0, err
	}
	resp.Body.Close()
	return resp.StatusCode, nil
}

func TestValidate(t *testing.T) {
	home := t.TempDir()
	if err := Validate(home, []byte("mixed-port: 0\nmode: rule\nrules:\n  - MATCH,DIRECT\n")); err != nil {
		t.Fatalf("valid config rejected: %v", err)
	}
	bad := "proxy-groups:\n  - {name: g, type: select, proxies: [missing-node]}\nrules:\n  - MATCH,g\n"
	if err := Validate(home, []byte(bad)); err == nil {
		t.Fatal("config referencing a missing proxy was accepted")
	}
	if err := Validate(home, nil); err == nil {
		t.Fatal("empty config was accepted")
	}
}

// A subscription that tries to open its own controller must not get it
// (SPEC §3.9 ⑥): only the app's controller and secret are honoured.
func TestManagedControllerOverridesConfig(t *testing.T) {
	hostilePort := freePort(t)
	ourPort := freePort(t)
	cfg := fmt.Sprintf(`mixed-port: 0
external-controller: 127.0.0.1:%d
secret: ""
tun:
  enable: true
rules:
  - MATCH,DIRECT
`, hostilePort)

	ourAddr := fmt.Sprintf("127.0.0.1:%d", ourPort)
	// mihomo keeps cache.db open for the life of the process, so t.TempDir's
	// cleanup would fail on Windows; use a dir the OS cleans up instead.
	home, err := os.MkdirTemp("", "mimox-engine-test-")
	if err != nil {
		t.Fatal(err)
	}
	err = Start(Options{HomeDir: home, ControllerAddr: ourAddr, Secret: "s3cret"}, []byte(cfg))
	if err != nil {
		t.Fatal(err)
	}
	defer Stop()
	time.Sleep(300 * time.Millisecond) // controller starts asynchronously

	if _, err := get(fmt.Sprintf("http://127.0.0.1:%d/version", hostilePort), ""); err == nil {
		t.Fatal("controller from the config is listening; managed layer did not override it")
	}
	if code, err := get("http://"+ourAddr+"/version", ""); err != nil || code != 401 {
		t.Fatalf("app controller without secret: code=%d err=%v, want 401", code, err)
	}
	if code, err := get("http://"+ourAddr+"/version", "s3cret"); err != nil || code != 200 {
		t.Fatalf("app controller with secret: code=%d err=%v, want 200", code, err)
	}

	// Reload keeps the managed controller.
	if err := Reload([]byte(strings.Replace(cfg, "MATCH,DIRECT", "MATCH,REJECT", 1))); err != nil {
		t.Fatal(err)
	}
	time.Sleep(300 * time.Millisecond)
	if code, err := get("http://"+ourAddr+"/version", "s3cret"); err != nil || code != 200 {
		t.Fatalf("after reload: code=%d err=%v, want 200", code, err)
	}

	Stop()
	time.Sleep(300 * time.Millisecond)
	if _, err := get("http://"+ourAddr+"/version", "s3cret"); err == nil {
		t.Fatal("controller still listening after Stop")
	}
	if Running() {
		t.Fatal("Running() true after Stop")
	}
}

// Round 11: Start is a cold start. It starts a stopped engine; while that
// runs a second Start is refused and the engine keeps running; after Stop,
// Start works again.
func TestStartIsAColdStartOnly(t *testing.T) {
	home, err := os.MkdirTemp("", "mimox-start-")
	if err != nil {
		t.Fatal(err)
	}
	cfg := func() []byte {
		return []byte(fmt.Sprintf("mixed-port: %d\nmode: rule\nrules:\n  - MATCH,DIRECT\n", freePort(t)))
	}
	if err := Start(Options{HomeDir: home}, cfg()); err != nil {
		t.Fatalf("cold Start: %v", err)
	}
	defer Stop()
	if err := Start(Options{HomeDir: t.TempDir()}, cfg()); !errors.Is(err, ErrAlreadyRunning) {
		t.Fatalf("Start while running = %v, want ErrAlreadyRunning", err)
	}
	if !Running() || C.Path.HomeDir() != home {
		t.Fatalf("the refused Start changed the engine (running %v, home %s)", Running(), C.Path.HomeDir())
	}
	Stop()
	if err := Start(Options{HomeDir: home}, cfg()); err != nil {
		t.Fatalf("Start after Stop: %v", err)
	}
}

func TestReloadBeforeStart(t *testing.T) {
	if err := Reload([]byte("mode: rule\n")); err != ErrNotRunning {
		t.Fatalf("got %v, want ErrNotRunning", err)
	}
}

func TestValidateChecksXrayInboundsAndApplyManaged(t *testing.T) {
	home := t.TempDir()
	badXray := `mixed-port: 0
mode: rule
rules:
  - MATCH,DIRECT
x-mimox-xray:
  inbounds:
    - listen: 0.0.0.0
      port: 20001
`
	if err := Validate(home, []byte(badXray)); err == nil {
		t.Fatal("Validate accepted non-loopback xray inbound")
	}
	cfg, err := parse([]byte("mixed-port: 0\nmode: rule\ntun:\n  stack: mixed\ntunnels:\n  - tcp,127.0.0.1:12345,127.0.0.1:80,DIRECT\nrules:\n  - MATCH,DIRECT\n"))
	if err != nil {
		t.Fatal(err)
	}
	applyManaged(cfg, Options{TunFd: 42})
	if len(cfg.Tunnels) != 0 {
		t.Fatalf("tunnels not stripped: %v", cfg.Tunnels)
	}
	if cfg.General.Tun.Stack.String() != "gVisor" {
		t.Fatalf("android stack=%v, want gVisor", cfg.General.Tun.Stack)
	}
}

func TestReloadRejectsAndroidTunIPv6Change(t *testing.T) {
	cfgV6On, err := parse([]byte("mixed-port: 0\nipv6: true\nmode: rule\nrules:\n  - MATCH,DIRECT\n"))
	if err != nil {
		t.Fatal(err)
	}
	cfgV6Off, err := parse([]byte("mixed-port: 0\nipv6: false\nmode: rule\nrules:\n  - MATCH,DIRECT\n"))
	if err != nil {
		t.Fatal(err)
	}
	applyManaged(cfgV6On, Options{TunFd: 42})
	applyManaged(cfgV6Off, Options{TunFd: 42})

	if !tunIPv6Changed(cfgV6On.General.Tun.Inet6Address, cfgV6Off.General.Tun.Inet6Address) {
		t.Fatal("expected tunIPv6Changed=true when Android TUN IPv6 flips true -> false")
	}
	if !tunIPv6Changed(cfgV6Off.General.Tun.Inet6Address, cfgV6On.General.Tun.Inet6Address) {
		t.Fatal("expected tunIPv6Changed=true when Android TUN IPv6 flips false -> true")
	}
	if tunIPv6Changed(cfgV6On.General.Tun.Inet6Address, cfgV6On.General.Tun.Inet6Address) {
		t.Fatal("expected tunIPv6Changed=false when Android TUN IPv6 is unchanged")
	}

	// Simulate an active Android VpnService state and confirm Reload rejects IPv6 flip.
	mu.Lock()
	prevRunning, prevCurrent, prevTun := running, current, currentTun
	running = true
	current = Options{HomeDir: t.TempDir(), TunFd: 42}
	currentTun = cfgV6On.General.Tun
	mu.Unlock()
	defer func() {
		mu.Lock()
		running, current, currentTun = prevRunning, prevCurrent, prevTun
		mu.Unlock()
	}()

	err = Reload([]byte("mixed-port: 0\nipv6: false\nmode: rule\nrules:\n  - MATCH,DIRECT\n"))
	if err != ErrTunRestartRequired {
		t.Fatalf("Reload with flipped Android TUN ipv6 got err=%v, want ErrTunRestartRequired", err)
	}
}

func TestValidateWithXrayExplicitBinary(t *testing.T) {
	dir := t.TempDir()
	var fakeBin string
	if runtime.GOOS == "windows" {
		fakeBin = filepath.Join(dir, "fake-xray.cmd")
		if err := os.WriteFile(fakeBin, []byte("@echo off\r\necho fake xray rejection\r\nexit /b 1\r\n"), 0o700); err != nil {
			t.Fatal(err)
		}
	} else {
		fakeBin = filepath.Join(dir, "fake-xray.sh")
		if err := os.WriteFile(fakeBin, []byte("#!/bin/sh\necho fake xray rejection\nexit 1\n"), 0o700); err != nil {
			t.Fatal(err)
		}
	}

	// Structurally valid Xray config that passes xrayplug.Validate(), so only
	// running the explicitly provided binary can reject it.
	cfg := `mixed-port: 0
mode: rule
rules:
  - MATCH,DIRECT
x-mimox-xray:
  inbounds:
    - tag: in-1
      listen: 127.0.0.1
      port: 20001
      protocol: socks
      settings:
        auth: password
        accounts:
          - {user: u, pass: p}
  outbounds:
    - tag: out-1
      protocol: freedom
`
	err := ValidateWithXray(dir, fakeBin, []byte(cfg))
	if err == nil || !strings.Contains(err.Error(), "fake xray rejection") {
		t.Fatalf("ValidateWithXray(explicit bin) got err=%v, want fake xray rejection", err)
	}
}
