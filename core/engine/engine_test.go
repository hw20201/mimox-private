package engine

import (
	"fmt"
	"net"
	"net/http"
	"os"
	"strings"
	"testing"
	"time"
)

func freePort(t *testing.T) int {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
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
