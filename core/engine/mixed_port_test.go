package engine

import (
	"bufio"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/metacubex/mihomo/component/auth"
)

const fakeProxyOccupantEnv = "MIMOX_TEST_FAKE_PROXY_OCCUPANT"

// runFakeProxyOccupantHelper runs inside a separate child OS process (different
// PID from the test process), binds 127.0.0.1:0, prints its port on stdout, and
// answers HTTP CONNECT with "HTTP/1.1 200 Connection established" until stdin
// closes.
func runFakeProxyOccupantHelper() {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	defer ln.Close()
	fmt.Printf("PORT %d\n", ln.Addr().(*net.TCPAddr).Port)
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		_ = ln.Close()
		os.Exit(0)
	}()
	for {
		c, err := ln.Accept()
		if err != nil {
			return
		}
		go func(conn net.Conn) {
			defer conn.Close()
			r := bufio.NewReader(conn)
			for {
				line, err := r.ReadString('\n')
				if err != nil || strings.TrimSpace(line) == "" {
					break
				}
			}
			_, _ = conn.Write([]byte("HTTP/1.1 200 Connection established\r\n\r\n"))
			_, _ = io.Copy(io.Discard, r)
		}(c)
	}
}

// startExternalProxyProcess spawns a real separate OS process listening on a
// free 127.0.0.1 port and replying HTTP 200 to CONNECT requests, so neither TCP
// connect nor HTTP 200 alone can distinguish it from this core's listener.
func startExternalProxyProcess(t *testing.T) int {
	t.Helper()
	cmd := exec.Command(os.Args[0])
	cmd.Env = append(os.Environ(), fakeProxyOccupantEnv+"=1")
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatalf("stdin pipe: %v", err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatalf("stdout pipe: %v", err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatalf("start external proxy child: %v", err)
	}
	t.Cleanup(func() {
		_ = stdin.Close()
		done := make(chan struct{})
		go func() {
			_ = cmd.Wait()
			close(done)
		}()
		select {
		case <-done:
		case <-time.After(2 * time.Second):
			_ = cmd.Process.Kill()
			<-done
		}
	})

	line, err := bufio.NewReader(stdout).ReadString('\n')
	if err != nil {
		t.Fatalf("read external proxy port: %v", err)
	}
	rest, ok := strings.CutPrefix(strings.TrimSpace(line), "PORT ")
	if !ok {
		t.Fatalf("unexpected external proxy banner: %q", line)
	}
	port, err := strconv.Atoi(rest)
	if err != nil || port <= 0 {
		t.Fatalf("invalid external proxy port %q: %v", rest, err)
	}
	return port
}

func mixedTempHome(t *testing.T) string {
	t.Helper()
	// mihomo keeps cache.db open for the life of the process, so t.TempDir's
	// RemoveAll fails on Windows.
	home, err := os.MkdirTemp("", "mimox-mixed-test-")
	if err != nil {
		t.Fatalf("mkdirtemp: %v", err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(home) })
	return home
}

func mixedConfig(port int) []byte {
	return []byte(fmt.Sprintf("mixed-port: %d\nmode: rule\nlog-level: silent\nrules:\n  - MATCH,DIRECT\n", port))
}

func mixedAuthConfig(port int, allowLan bool, creds ...string) []byte {
	var b strings.Builder
	fmt.Fprintf(&b, "mixed-port: %d\nallow-lan: %v\n", port, allowLan)
	if allowLan {
		b.WriteString("bind-address: \"*\"\n")
	}
	if len(creds) > 0 {
		b.WriteString("authentication:\n")
		for _, c := range creds {
			fmt.Fprintf(&b, "  - %q\n", c)
		}
	}
	b.WriteString("mode: rule\nlog-level: silent\nrules:\n  - MATCH,DIRECT\n")
	return []byte(b.String())
}

// connectStatus dials 127.0.0.1:port and sends HTTP CONNECT :0 with optional
// Basic credentials ("user:pass"), returning the HTTP response status code.
func connectStatus(t *testing.T, port int, basicCred string) int {
	t.Helper()
	conn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", port), 2*time.Second)
	if err != nil {
		t.Fatalf("dial 127.0.0.1:%d: %v", port, err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(2 * time.Second))

	var req strings.Builder
	req.WriteString("CONNECT :0 HTTP/1.1\r\nHost: :0\r\n")
	if basicCred != "" {
		req.WriteString("Proxy-Authorization: Basic ")
		req.WriteString(base64.StdEncoding.EncodeToString([]byte(basicCred)))
		req.WriteString("\r\n")
	}
	req.WriteString("\r\n")
	if _, err := conn.Write([]byte(req.String())); err != nil {
		t.Fatalf("write CONNECT: %v", err)
	}
	line, err := bufio.NewReader(conn).ReadString('\n')
	if err != nil {
		t.Fatalf("read status line: %v", err)
	}
	parts := strings.Fields(line)
	if len(parts) < 2 {
		t.Fatalf("malformed status line: %q", line)
	}
	code, err := strconv.Atoi(parts[1])
	if err != nil {
		t.Fatalf("parse status code from %q: %v", line, err)
	}
	return code
}

func TestMixedPortStartFailsWhenOccupiedByExternalListener(t *testing.T) {
	defer Stop()
	occupied := startExternalProxyProcess(t)

	err := Start(Options{HomeDir: mixedTempHome(t)}, mixedConfig(occupied))
	if err == nil {
		t.Fatalf("Start succeeded on externally occupied mixed-port %d; want CodedError(%s)", occupied, CodePortUnavailable)
	}
	var ce *CodedError
	if !errors.As(err, &ce) || ce.Code != CodePortUnavailable || ce.Resource != fmt.Sprintf("127.0.0.1:%d", occupied) {
		t.Fatalf("Start error = %v, want CodedError(%s, 127.0.0.1:%d)", err, CodePortUnavailable, occupied)
	}
	if Running() {
		t.Fatalf("engine must not remain running after failed Start")
	}
}

func TestMixedPortStartNormalAndReloadRollbackToA(t *testing.T) {
	defer Stop()
	portA := freePort(t)
	occupiedB := startExternalProxyProcess(t)

	if err := Start(Options{HomeDir: mixedTempHome(t)}, mixedConfig(portA)); err != nil {
		t.Fatalf("Start on free mixed-port %d failed: %v", portA, err)
	}
	if err := verifyMixedPort(portA, nil); err != nil {
		t.Fatalf("verifyMixedPort(%d) after Start failed: %v", portA, err)
	}

	// Reload to B on an externally occupied port must fail with CodePortUnavailable.
	err := Reload(mixedConfig(occupiedB))
	if err == nil {
		t.Fatalf("Reload succeeded on externally occupied mixed-port %d", occupiedB)
	}
	var ce *CodedError
	if !errors.As(err, &ce) || ce.Code != CodePortUnavailable || ce.Resource != fmt.Sprintf("127.0.0.1:%d", occupiedB) {
		t.Fatalf("Reload error = %v, want CodedError(%s, 127.0.0.1:%d)", err, CodePortUnavailable, occupiedB)
	}

	// Roll back to A: Reload(A) must succeed and prove ownership of portA.
	if err := Reload(mixedConfig(portA)); err != nil {
		t.Fatalf("rollback Reload(A on %d) failed: %v", portA, err)
	}
	if err := verifyMixedPort(portA, nil); err != nil {
		t.Fatalf("verifyMixedPort(%d) after rollback failed: %v", portA, err)
	}
}

func TestMixedPortOwnershipProbeRejectsExternalHTTPProxy(t *testing.T) {
	defer Stop()
	portA := freePort(t)
	externalPort := startExternalProxyProcess(t)

	if err := Start(Options{HomeDir: mixedTempHome(t)}, mixedConfig(portA)); err != nil {
		t.Fatalf("Start failed: %v", err)
	}
	// Probing an external process that even replies HTTP 200 to CONNECT must
	// fail because the OS socket owner is the external child PID, not this core.
	if err := probeMixedPortOwner(externalPort, nil); err == nil {
		t.Fatalf("probeMixedPortOwner(%d) unexpectedly succeeded against external HTTP proxy process", externalPort)
	}
	if err := probeMixedPortOwner(portA, nil); err != nil {
		t.Fatalf("probeMixedPortOwner(%d) failed against our own listener: %v", portA, err)
	}
}

func TestMixedPortAuthConfigSwitching(t *testing.T) {
	defer Stop()
	port := freePort(t)

	// 1. Start without authentication.
	if err := Start(Options{HomeDir: mixedTempHome(t)}, mixedAuthConfig(port, false)); err != nil {
		t.Fatalf("Start(no auth) failed: %v", err)
	}
	if got := connectStatus(t, port, ""); got != 200 {
		t.Fatalf("no-auth CONNECT status = %d, want 200", got)
	}

	// 2. Reload to LAN + authentication enabled on the same port.
	if err := Reload(mixedAuthConfig(port, true, "alice:pass1")); err != nil {
		t.Fatalf("Reload(auth=alice:pass1, allow-lan=true) failed: %v", err)
	}
	if got := connectStatus(t, port, ""); got != 407 {
		t.Fatalf("unauthenticated CONNECT after enabling auth = %d, want 407", got)
	}
	if got := connectStatus(t, port, "alice:wrong"); got != 403 {
		t.Fatalf("wrong-credential CONNECT = %d, want 403", got)
	}
	if got := connectStatus(t, port, "alice:pass1"); got != 200 {
		t.Fatalf("valid-credential CONNECT = %d, want 200", got)
	}
	if err := verifyMixedPort(port, []auth.AuthUser{{User: "alice", Pass: "pass1"}}); err != nil {
		t.Fatalf("verifyMixedPort with alice:pass1 failed: %v", err)
	}

	// 3. Switch credentials on reload (alice -> bob).
	if err := Reload(mixedAuthConfig(port, true, "bob:pass2")); err != nil {
		t.Fatalf("Reload(auth=bob:pass2) failed: %v", err)
	}
	if got := connectStatus(t, port, "alice:pass1"); got != 403 {
		t.Fatalf("old credential CONNECT after switch = %d, want 403", got)
	}
	if got := connectStatus(t, port, "bob:pass2"); got != 200 {
		t.Fatalf("new credential CONNECT after switch = %d, want 200", got)
	}

	// 4. Failed reload to an externally occupied port while auth is active must
	// not clobber the active auth or listener; rollback to bob:pass2 succeeds.
	occupied := startExternalProxyProcess(t)
	if err := Reload(mixedAuthConfig(occupied, true, "carol:pass3")); err == nil {
		t.Fatalf("Reload to occupied port %d unexpectedly succeeded", occupied)
	}
	if got := connectStatus(t, port, "bob:pass2"); got != 200 {
		t.Fatalf("existing auth on port %d broken after refused reload: status=%d, want 200", port, got)
	}
	if got := connectStatus(t, port, "carol:pass3"); got != 403 {
		t.Fatalf("refused reload's credential leaked onto port %d: status=%d, want 403", port, got)
	}

	// 5. Disable authentication and return to loopback-only.
	if err := Reload(mixedAuthConfig(port, false)); err != nil {
		t.Fatalf("Reload(auth off) failed: %v", err)
	}
	if got := connectStatus(t, port, ""); got != 200 {
		t.Fatalf("unauthenticated CONNECT after disabling auth = %d, want 200", got)
	}
}

func TestMixedPortNormalReloadSameAndNewPort(t *testing.T) {
	defer Stop()
	portA := freePort(t)
	portB := freePort(t)

	if err := Start(Options{HomeDir: mixedTempHome(t)}, mixedConfig(portA)); err != nil {
		t.Fatalf("Start(portA=%d) failed: %v", portA, err)
	}
	// Normal reload keeping the same port with updated mode.
	samePortDirect := []byte(fmt.Sprintf("mixed-port: %d\nmode: direct\nlog-level: silent\nrules:\n  - MATCH,DIRECT\n", portA))
	if err := Reload(samePortDirect); err != nil {
		t.Fatalf("Reload(same port=%d) failed: %v", portA, err)
	}
	if err := verifyMixedPort(portA, nil); err != nil {
		t.Fatalf("verifyMixedPort(%d) after same-port reload failed: %v", portA, err)
	}

	// Normal reload switching to a new free port.
	if err := Reload(mixedConfig(portB)); err != nil {
		t.Fatalf("Reload(new port=%d) failed: %v", portB, err)
	}
	if err := verifyMixedPort(portB, nil); err != nil {
		t.Fatalf("verifyMixedPort(%d) after port-switch reload failed: %v", portB, err)
	}
	if !MixedPortOwnershipVerified() {
		t.Fatalf("MixedPortOwnershipVerified() = false after desktop Reload, want true")
	}
	Stop()
	if MixedPortOwnershipVerified() {
		t.Fatalf("MixedPortOwnershipVerified() = true after Stop, want false")
	}
}

func TestMixedPortOwnerBuildSelection(t *testing.T) {
	cases := []struct {
		name     string
		goos     string
		goarch   string
		tags     string
		wantFile string
		forbid   []string
	}{
		{
			name:     "windows_desktop",
			goos:     "windows",
			goarch:   "amd64",
			wantFile: "mixed_owner_windows.go",
			forbid:   []string{"mixed_owner_linux.go", "mixed_owner_other.go"},
		},
		{
			name:     "linux_desktop",
			goos:     "linux",
			goarch:   "amd64",
			wantFile: "mixed_owner_linux.go",
			forbid:   []string{"mixed_owner_windows.go", "mixed_owner_other.go"},
		},
		{
			name:     "android_arm64_cmfa",
			goos:     "android",
			goarch:   "arm64",
			tags:     "cmfa,with_gvisor,no_tailscale,no_easytier,no_zerotier,no_fake_tcp",
			wantFile: "mixed_owner_other.go",
			forbid:   []string{"mixed_owner_linux.go", "mixed_owner_windows.go"},
		},
		{
			name:     "android_amd64_default",
			goos:     "android",
			goarch:   "amd64",
			wantFile: "mixed_owner_other.go",
			forbid:   []string{"mixed_owner_linux.go", "mixed_owner_windows.go"},
		},
		{
			name:     "darwin",
			goos:     "darwin",
			goarch:   "arm64",
			wantFile: "mixed_owner_other.go",
			forbid:   []string{"mixed_owner_linux.go", "mixed_owner_windows.go"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			args := []string{"list"}
			if tc.tags != "" {
				args = append(args, "-tags", tc.tags)
			}
			args = append(args, "-f", "{{join .GoFiles \",\"}}", ".")
			cmd := exec.Command("go", args...)
			// Strip existing GOOS/GOARCH/CGO_ENABLED before applying target env.
			env := make([]string, 0, len(os.Environ())+3)
			for _, kv := range os.Environ() {
				if strings.HasPrefix(kv, "GOOS=") || strings.HasPrefix(kv, "GOARCH=") || strings.HasPrefix(kv, "CGO_ENABLED=") {
					continue
				}
				env = append(env, kv)
			}
			cmd.Env = append(env, "GOOS="+tc.goos, "GOARCH="+tc.goarch, "CGO_ENABLED=0")
			out, err := cmd.CombinedOutput()
			if err != nil {
				t.Fatalf("go list (GOOS=%s GOARCH=%s) failed: %v\n%s", tc.goos, tc.goarch, err, out)
			}
			files := strings.Split(strings.TrimSpace(string(out)), ",")
			has := func(name string) bool {
				for _, f := range files {
					if f == name {
						return true
					}
				}
				return false
			}
			if !has(tc.wantFile) {
				t.Fatalf("GOOS=%s GOARCH=%s selected files %v, missing %s", tc.goos, tc.goarch, files, tc.wantFile)
			}
			for _, bad := range tc.forbid {
				if has(bad) {
					t.Fatalf("GOOS=%s GOARCH=%s must not select %s (got %v)", tc.goos, tc.goarch, bad, files)
				}
			}
		})
	}
}

func TestMixedPortUnsupportedAndAndroidSemantics(t *testing.T) {
	defer Stop()

	// Even on supported desktop OSes, TunFd > 0 (Android VpnService) must not
	// invoke desktop loopback mixed-port ownership checks.
	if shouldVerifyDesktopMixedPort(Options{TunFd: 42}, 7890) {
		t.Fatalf("shouldVerifyDesktopMixedPort(TunFd=42, 7890) = true, want false")
	}
	if shouldVerifyDesktopMixedPort(Options{}, 0) {
		t.Fatalf("shouldVerifyDesktopMixedPort(port=0) = true, want false")
	}

	// Simulate an unsupported platform (such as Android or macOS):
	// - direct verification calls must return ErrMixedPortOwnerUnsupported (never nil);
	// - Start and Reload preserve original start/reload semantics without failing
	//   on the unsupported desktop check;
	// - MixedPortOwnershipVerified() stays false (unchecked is never reported verified).
	prev := mixedPortOwnerSupported
	mixedPortOwnerSupported = false
	t.Cleanup(func() { mixedPortOwnerSupported = prev })

	portA := freePort(t)
	portB := freePort(t)
	if err := verifyMixedPort(portA, nil); !errors.Is(err, ErrMixedPortOwnerUnsupported) {
		t.Fatalf("verifyMixedPort on unsupported platform = %v, want ErrMixedPortOwnerUnsupported", err)
	}
	if err := probeMixedPortOwner(portA, nil); !errors.Is(err, ErrMixedPortOwnerUnsupported) {
		t.Fatalf("probeMixedPortOwner on unsupported platform = %v, want ErrMixedPortOwnerUnsupported", err)
	}

	if err := Start(Options{HomeDir: mixedTempHome(t)}, mixedConfig(portA)); err != nil {
		t.Fatalf("Start on unsupported/Android platform failed: %v", err)
	}
	if MixedPortOwnershipVerified() {
		t.Fatalf("MixedPortOwnershipVerified() = true after unchecked Start, want false")
	}
	if err := Reload(mixedConfig(portB)); err != nil {
		t.Fatalf("Reload on unsupported/Android platform failed: %v", err)
	}
	if MixedPortOwnershipVerified() {
		t.Fatalf("MixedPortOwnershipVerified() = true after unchecked Reload, want false")
	}
	// Reload with auth enabled also succeeds without running desktop ownership lookup.
	if err := Reload(mixedAuthConfig(portB, false, "u:p")); err != nil {
		t.Fatalf("Reload(auth) on unsupported/Android platform failed: %v", err)
	}
	if MixedPortOwnershipVerified() {
		t.Fatalf("MixedPortOwnershipVerified() = true after unchecked auth Reload, want false")
	}
}
