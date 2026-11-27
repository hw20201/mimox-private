package svc

import (
	"bufio"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/common/yaml"

	"github.com/seweratian/mimox/core/engine"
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

// TestChainWithoutTun runs the service's own config with the TUN replaced by
// a local mixed port (so nothing on this machine is rerouted), in front of a
// real user core with the listeners the app adds. A PROCESS-NAME rule for
// this test program decides which core listener — and so which policy
// group — its traffic reaches.
func TestChainWithoutTun(t *testing.T) {
	if testing.Short() {
		t.Skip("builds mimox-core")
	}
	dir, _ := os.MkdirTemp("", "mimox-chain-core-")
	defer os.RemoveAll(dir)
	coreExe := filepath.Join(dir, "mimox-core.exe")
	if out, err := exec.Command("go", "build", "-o", coreExe, "../cmd/mimox-core").CombinedOutput(); err != nil {
		t.Fatalf("build mimox-core: %v\n%s", err, out)
	}

	// The target.
	tl, _ := net.Listen("tcp", "127.0.0.1:0")
	go http.Serve(tl, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "chain-ok") }))
	defer tl.Close()
	target := "http://" + tl.Addr().String() + "/"

	// The user's core: rules send everything to "Open" (DIRECT); the listener
	// for the forced group "Blocked" (REJECT) is what the rule will pick.
	user, pass := "mxtest0001", "0123456789abcdef0123456789abcdef"
	mainPort, blockedPort := freePort(t), freePort(t)
	users := fmt.Sprintf(`[{username: %s, password: %s}]`, user, pass)
	coreCfg := fmt.Sprintf(`mixed-port: 0
mode: rule
log-level: warning
proxy-groups:
  - {name: Open, type: select, proxies: [DIRECT]}
  - {name: Blocked, type: select, proxies: [REJECT]}
rules:
  - MATCH,Open
listeners:
  - {name: mimox-tun, type: socks, listen: 127.0.0.1, port: %d, udp: true, users: %s}
  - {name: mimox-tun-g0, type: socks, listen: 127.0.0.1, port: %d, udp: true, users: %s, proxy: Blocked}
`, mainPort, users, blockedPort, users)
	cfgFile := filepath.Join(dir, "core.yaml")
	os.WriteFile(cfgFile, []byte(coreCfg), 0o600)
	core := exec.Command(coreExe, "run", "-home", dir, "-config", cfgFile, "-secret", "s")
	stdin, _ := core.StdinPipe()
	stdout, _ := core.StdoutPipe()
	core.Stderr = os.Stderr
	if err := core.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() { stdin.Close(); core.Wait() }()
	line, _ := bufio.NewReader(stdout).ReadString('\n')
	if !strings.HasPrefix(line, "READY") {
		t.Fatalf("core: %q", line)
	}

	// The service side: its real config, but a mixed port instead of a TUN.
	self := filepath.Base(os.Args[0])
	mixed := freePort(t)
	svcCfg := func(action string) []byte {
		req := TunRequest{CorePort: mainPort, User: user, Pass: pass, Rules: []Rule{
			{Kind: "name", Pattern: self, Action: action, Port: map[bool]int{true: blockedPort}[action == "listener"]},
		}}
		b, err := BuildTunConfig(req)
		if err != nil {
			t.Fatal(err)
		}
		var m map[string]any
		yaml.Unmarshal(b, &m)
		m["tun"] = map[string]any{"enable": false}
		m["mixed-port"] = mixed
		m["dns"] = map[string]any{"enable": false}
		out, _ := yaml.Marshal(m)
		return out
	}
	// Not t.TempDir: mihomo keeps its cache file open after Stop.
	home, _ := os.MkdirTemp("", "mimox-chain-")
	defer os.RemoveAll(home)
	if err := engine.Start(engine.Options{HomeDir: home}, svcCfg("listener")); err != nil {
		t.Fatal(err)
	}
	defer engine.Stop()

	proxyURL, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", mixed))
	get := func() (string, error) {
		c := &http.Client{Timeout: 5 * time.Second, Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL), DisableKeepAlives: true}}
		r, err := c.Get(target)
		if err != nil {
			return "", err
		}
		defer r.Body.Close()
		b, _ := io.ReadAll(r.Body)
		if r.StatusCode != 200 {
			return string(b), fmt.Errorf("status %d", r.StatusCode)
		}
		return string(b), nil
	}

	// This program is forced to "Blocked": it must not get through.
	if body, err := get(); err == nil {
		t.Fatalf("forced to the blocked group but got through: %q", body)
	}
	t.Log("force_group → Blocked (REJECT): refused")
	// Same program, rule "follow the core's rules": MATCH,Open → DIRECT.
	if err := engine.Reload(svcCfg("core")); err != nil {
		t.Fatal(err)
	}
	if body, err := get(); err != nil || body != "chain-ok" {
		t.Fatalf("follow_rules: %q %v", body, err)
	}
	t.Log("follow_rules → core MATCH,Open: ok")
	// "direct" goes out from the service side itself.
	if err := engine.Reload(svcCfg("direct")); err != nil {
		t.Fatal(err)
	}
	if body, err := get(); err != nil || body != "chain-ok" {
		t.Fatalf("direct: %q %v", body, err)
	}
	t.Log("direct: ok")
	// "reject".
	if err := engine.Reload(svcCfg("reject")); err != nil {
		t.Fatal(err)
	}
	if _, err := get(); err == nil {
		t.Fatal("reject got through")
	}
	t.Log("reject: refused")
}
