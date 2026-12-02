package xrayplug

// M2-ENG-01 (DATA-05): a missing plugin, a taken port and a failed restore,
// against a fake Xray: this test binary run as a child (TestMain). It reads
// the config on stdin like Xray, listens on every inbound (answering the
// SOCKS5 password handshake with the inbound's account) and blocks; with an
// outbound tagged "boom", or MIMOX_FAKE_XRAY=exit, it exits at once instead;
// MIMOX_FAKE_XRAY=mute listens without ever answering the handshake. No real
// Xray is involved; TestXrayAcceptance (core/engine) is that check.

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestMain(m *testing.M) {
	if mode := os.Getenv("MIMOX_FAKE_XRAY"); mode != "" {
		fakeXray(mode)
		return
	}
	os.Exit(m.Run())
}

func fakeXray(mode string) {
	raw, _ := io.ReadAll(os.Stdin)
	var c struct {
		Inbounds  []inbound `json:"inbounds"`
		Outbounds []struct {
			Tag string `json:"tag"`
		} `json:"outbounds"`
	}
	_ = json.Unmarshal(raw, &c)
	for _, o := range c.Outbounds {
		if o.Tag == "boom" {
			mode = "exit"
		}
	}
	if mode == "exit" {
		fmt.Println("fake xray: boom")
		os.Exit(1)
	}
	for _, in := range c.Inbounds {
		l, err := net.Listen("tcp", net.JoinHostPort(in.Listen, fmt.Sprint(in.Port)))
		if err != nil {
			fmt.Println("fake xray:", err)
			os.Exit(1)
		}
		go func() {
			for {
				conn, err := l.Accept()
				if err != nil {
					return
				}
				if mode == "mute" {
					_ = conn.Close()
					continue
				}
				go socksAuth(conn, in)
			}
		}()
	}
	select {}
}

// socksAuth answers the RFC 1928/1929 password handshake for in's account.
func socksAuth(c net.Conn, in inbound) {
	defer c.Close()
	b := make([]byte, 3)
	if _, err := io.ReadFull(c, b); err != nil {
		return
	}
	_, _ = c.Write([]byte{5, 2})
	if _, err := io.ReadFull(c, b[:2]); err != nil {
		return
	}
	user := make([]byte, b[1])
	_, _ = io.ReadFull(c, user)
	if _, err := io.ReadFull(c, b[:1]); err != nil {
		return
	}
	pass := make([]byte, b[0])
	_, _ = io.ReadFull(c, pass)
	a := in.Settings.Accounts[0]
	ok := byte(1)
	if string(user) == a.User && string(pass) == a.Pass {
		ok = 0
	}
	_, _ = c.Write([]byte{1, ok})
}

// fakeBin is this test binary, run as the fake Xray.
func fakeBin(t *testing.T, mode string) string {
	t.Helper()
	t.Setenv("MIMOX_FAKE_XRAY", mode)
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	return exe
}

func freePort(t *testing.T) int {
	t.Helper()
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port
}

// pluginConfig is one inbound as the app writes it: socks with a password
// account (lib/domain/xray.dart xrayPluginConfigWithUdp).
func pluginConfig(port int, outboundTag string) []byte {
	return []byte(fmt.Sprintf(`{
		"inbounds": [{"tag":"in-1","listen":"127.0.0.1","port":%d,"protocol":"socks",
			"settings":{"auth":"password","accounts":[{"user":"u-1","pass":"p-secret"}]}}],
		"outbounds": [{"tag":%q,"protocol":"freedom"}]
	}`, port, outboundTag))
}

func newSupervisor(t *testing.T) *Supervisor {
	s := &Supervisor{}
	t.Cleanup(s.Stop)
	return s
}

func TestPreflightNeedsThePluginOnlyForXrayNodes(t *testing.T) {
	cfg := pluginConfig(20001, "out-1")
	missing := filepath.Join(t.TempDir(), "xray-not-here")
	for _, bin := range []string{"", missing} {
		if err := ValidateWithBinary(bin, cfg); !errors.Is(err, ErrNoBinary) {
			t.Fatalf("ValidateWithBinary(%q) = %v, want ErrNoBinary", bin, err)
		}
	}
	if err := ValidateWithBinary(missing, nil); err != nil {
		t.Fatalf("a config without Xray nodes needs no plugin, got %v", err)
	}
	// A static fault is reported as itself, not as a missing plugin.
	bad := []byte(`{"inbounds":[{"listen":"0.0.0.0","port":20001}],"outbounds":[{"tag":"o","protocol":"freedom"}]}`)
	if err := ValidateWithBinary(missing, bad); err == nil || errors.Is(err, ErrNoBinary) {
		t.Fatalf("static fault: got %v", err)
	}
	if err := newSupervisor(t).Apply(missing, cfg); !errors.Is(err, ErrNoBinary) {
		t.Fatalf("Apply with a missing plugin = %v, want ErrNoBinary (the same rule)", err)
	}
}

func TestApplyKeepsTheRunningProcessWhenANewPortIsTaken(t *testing.T) {
	s := newSupervisor(t)
	bin := fakeBin(t, "listen")
	if err := s.Apply(bin, pluginConfig(freePort(t), "out-1")); err != nil {
		t.Fatal(err)
	}
	pid := s.Pid()

	taken, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer taken.Close()
	port := taken.Addr().(*net.TCPAddr).Port
	err = s.Apply(bin, pluginConfig(port, "out-2"))
	var pe *PortUnavailableError
	if !errors.As(err, &pe) || pe.Addr != taken.Addr().String() {
		t.Fatalf("Apply on a taken port = %v, want PortUnavailableError for %s", err, taken.Addr())
	}
	if !s.Running() || s.Pid() != pid {
		t.Fatalf("the running process must be left alone (running=%v pid %d→%d)", s.Running(), pid, s.Pid())
	}
}

func TestApplyKeepsItsOwnPortsAcrossAReload(t *testing.T) {
	s := newSupervisor(t)
	bin := fakeBin(t, "listen")
	port := freePort(t)
	if err := s.Apply(bin, pluginConfig(port, "out-1")); err != nil {
		t.Fatal(err)
	}
	// Same endpoint, another outbound: the port is the running process's own.
	if err := s.Apply(bin, pluginConfig(port, "out-2")); err != nil {
		t.Fatalf("reload on its own port: %v", err)
	}
}

func TestApplyRestoresThePreviousConfigWhenTheNewOneFails(t *testing.T) {
	s := newSupervisor(t)
	bin := fakeBin(t, "listen")
	prev := pluginConfig(freePort(t), "out-1")
	if err := s.Apply(bin, prev); err != nil {
		t.Fatal(err)
	}
	err := s.Apply(bin, pluginConfig(freePort(t), "boom"))
	var re *RestoreError
	if err == nil || errors.As(err, &re) {
		t.Fatalf("got %v, want the start failure alone", err)
	}
	if !s.Running() || string(s.cfg) != string(prev) {
		t.Fatal("the previous config must be running again")
	}
}

func TestApplyReportsTheStartAndTheRestoreFailure(t *testing.T) {
	s := newSupervisor(t)
	if err := s.Apply(fakeBin(t, "listen"), pluginConfig(freePort(t), "out-1")); err != nil {
		t.Fatal(err)
	}
	err := s.Apply(fakeBin(t, "exit"), pluginConfig(freePort(t), "out-2"))
	joined, ok := err.(interface{ Unwrap() []error })
	if !ok {
		t.Fatalf("got %v, want both failures", err)
	}
	parts := joined.Unwrap()
	var re *RestoreError
	if len(parts) != 2 || errors.As(parts[0], &re) || !errors.As(parts[1], &re) {
		t.Fatalf("want [start failure, RestoreError], got %v", parts)
	}
	if s.Running() || s.cfg != nil {
		t.Fatal("nothing runs; the supervisor must not claim the old config")
	}
}

// The old process has exited (and stays down: its restart fails) and another
// program took its port: that port is no longer the supervisor's own, so it
// is reported before anything is started.
func TestApplyDoesNotClaimThePortsOfAnExitedProcess(t *testing.T) {
	s := newSupervisor(t)
	bin := fakeBin(t, "listen")
	port := freePort(t)
	if err := s.Apply(bin, pluginConfig(port, "out-1")); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	old := s.proc
	_ = old.cmd.Process.Kill()
	s.mu.Unlock()
	<-old.done
	thief, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		t.Fatalf("take the old port: %v", err)
	}
	defer thief.Close()

	err = s.Apply(bin, pluginConfig(port, "out-2"))
	var pe *PortUnavailableError
	if !errors.As(err, &pe) || pe.Addr != thief.Addr().String() {
		t.Fatalf("got %v, want PortUnavailableError for %s", err, thief.Addr())
	}
	if strings.Contains(err.Error(), "fake xray") {
		t.Fatalf("found before anything was started, got a start failure too: %v", err)
	}
}

// The port was free when checked and taken before Xray bound it (the check
// cannot close that window): the start failure is a port failure, the start
// error is kept, and the old process is back.
func TestApplyReportsAPortTakenBetweenTheCheckAndTheStart(t *testing.T) {
	s := newSupervisor(t)
	bin := fakeBin(t, "listen")
	prev := pluginConfig(freePort(t), "out-1")
	if err := s.Apply(bin, prev); err != nil {
		t.Fatal(err)
	}
	port := freePort(t)
	beforeSpawn = func() { takePortAt(t, port) }
	t.Cleanup(func() { beforeSpawn = func() {} })

	err := s.Apply(bin, pluginConfig(port, "out-2"))
	var pe *PortUnavailableError
	if !errors.As(err, &pe) || pe.Addr != fmt.Sprintf("127.0.0.1:%d", port) {
		t.Fatalf("got %v, want PortUnavailableError for port %d", err, port)
	}
	if !strings.Contains(err.Error(), "fake xray:") {
		t.Fatalf("the start failure must be kept: %v", err)
	}
	var re *RestoreError
	if errors.As(err, &re) || !s.Running() || string(s.cfg) != string(prev) {
		t.Fatalf("the previous config must be running again (err %v)", err)
	}
}

// Another program on the port answering connections is not Xray: without the
// inbound's password handshake the start is not taken as ready.
func TestApplyNeedsXrayItselfToAnswer(t *testing.T) {
	old := ReadyTimeout
	ReadyTimeout = 700 * time.Millisecond
	t.Cleanup(func() { ReadyTimeout = old })
	s := newSupervisor(t)
	err := s.Apply(fakeBin(t, "mute"), pluginConfig(freePort(t), "out-1"))
	if err == nil || !strings.Contains(err.Error(), "did not open") {
		t.Fatalf("a listener that does not answer the handshake must not count as ready, got %v", err)
	}
	if s.Running() {
		t.Fatal("nothing may be left running")
	}
}

// With a port taken between check and start and the restore failing too,
// every failure stays in the chain.
func TestApplyKeepsThePortTheStartAndTheRestoreFailure(t *testing.T) {
	s := newSupervisor(t)
	if err := s.Apply(fakeBin(t, "listen"), pluginConfig(freePort(t), "out-1")); err != nil {
		t.Fatal(err)
	}
	port := freePort(t)
	beforeSpawn = func() { takePortAt(t, port) }
	t.Cleanup(func() { beforeSpawn = func() {} })

	err := s.Apply(fakeBin(t, "exit"), pluginConfig(port, "out-2"))
	var pe *PortUnavailableError
	var re *RestoreError
	if !errors.As(err, &pe) || !errors.As(err, &re) || !strings.Contains(err.Error(), "fake xray: boom") {
		t.Fatalf("want the port, the start and the restore failure, got %v", err)
	}
	if s.Running() || s.cfg != nil {
		t.Fatal("nothing runs; the supervisor must not claim the old config")
	}
}

// takePortAt listens on port as another program would, until the test ends.
func takePortAt(t *testing.T, port int) net.Listener {
	t.Helper()
	l, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		t.Fatalf("take port %d: %v", port, err)
	}
	t.Cleanup(func() { l.Close() })
	return l
}

// serveSocks answers every connection on l with the password handshake for
// the first inbound of cfg, as the fake Xray does.
func serveSocks(t *testing.T, l net.Listener, cfg []byte) {
	t.Helper()
	var c struct {
		Inbounds []inbound `json:"inbounds"`
	}
	if err := json.Unmarshal(cfg, &c); err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			conn, err := l.Accept()
			if err != nil {
				return
			}
			go socksAuth(conn, c.Inbounds[0])
		}
	}()
}

// Readiness is the inbound's own account: the right one passes, a wrong
// password does not.
func TestEndpointAnswersOnlyToItsAccount(t *testing.T) {
	l := takePortAt(t, freePort(t))
	cfg := pluginConfig(l.Addr().(*net.TCPAddr).Port, "out-1")
	serveSocks(t, l, cfg)
	eps, err := endpoints(cfg)
	if err != nil {
		t.Fatal(err)
	}
	if !eps[0].answers() {
		t.Fatal("the inbound's own account must pass the handshake")
	}
	wrong := eps[0]
	wrong.Pass = "not-the-password"
	if wrong.answers() {
		t.Fatal("a wrong password must not pass")
	}
}

// Another program that accepts connections on the port (and answers with
// something else, or nothing) is not this Xray.
func TestEndpointDoesNotTakeAnotherProgramForXray(t *testing.T) {
	for name, answer := range map[string]func(net.Conn){
		"http server": func(c net.Conn) { _, _ = c.Write([]byte("HTTP/1.1 400 Bad Request\r\n\r\n")) },
		"closes":      func(net.Conn) {},
		"silent":      func(net.Conn) { time.Sleep(2 * time.Second) },
	} {
		t.Run(name, func(t *testing.T) {
			l := takePortAt(t, freePort(t))
			go func() {
				for {
					c, err := l.Accept()
					if err != nil {
						return
					}
					go func() {
						defer c.Close()
						answer(c)
					}()
				}
			}()
			eps, err := endpoints(pluginConfig(l.Addr().(*net.TCPAddr).Port, "out-1"))
			if err != nil {
				t.Fatal(err)
			}
			if eps[0].answers() {
				t.Fatal("a TCP connection alone must not count as Xray")
			}
		})
	}
}

// Every inbound is a socks inbound with one account with a user and a
// password: without it readiness would fall back to a bare TCP connection.
// The check runs before anything starts.
func TestEveryInboundNeedsASocksAccount(t *testing.T) {
	for name, in := range map[string]string{
		"no account":     `{"listen":"127.0.0.1","port":%d,"protocol":"socks"}`,
		"empty user":     `{"listen":"127.0.0.1","port":%d,"protocol":"socks","settings":{"accounts":[{"user":"","pass":"p"}]}}`,
		"empty password": `{"listen":"127.0.0.1","port":%d,"protocol":"socks","settings":{"accounts":[{"user":"u","pass":""}]}}`,
		"no protocol":    `{"listen":"127.0.0.1","port":%d,"settings":{"accounts":[{"user":"u","pass":"p"}]}}`,
		"http":           `{"listen":"127.0.0.1","port":%d,"protocol":"http","settings":{"accounts":[{"user":"u","pass":"p"}]}}`,
	} {
		t.Run(name, func(t *testing.T) {
			cfg := []byte(fmt.Sprintf(`{"inbounds":[`+in+`],"outbounds":[{"tag":"o","protocol":"freedom"}]}`, freePort(t)))
			if err := Validate(cfg); err == nil || !strings.Contains(err.Error(), "xray inbound") {
				t.Fatalf("Validate: got %v, want an inbound error", err)
			}
			s := newSupervisor(t)
			if err := s.Apply(fakeBin(t, "listen"), cfg); err == nil || s.Running() {
				t.Fatalf("Apply must refuse it before starting anything, got %v", err)
			}
		})
	}
}

// Several nodes: each inbound is proven by its own account.
func TestApplyWaitsForEveryInboundsAccount(t *testing.T) {
	cfg := []byte(fmt.Sprintf(`{
		"inbounds": [
			{"tag":"in-1","listen":"127.0.0.1","port":%d,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u-1","pass":"p-1"}]}},
			{"tag":"in-2","listen":"127.0.0.1","port":%d,"protocol":"socks","settings":{"auth":"password","accounts":[{"user":"u-2","pass":"p-2"}]}}
		],
		"outbounds": [{"tag":"out-1","protocol":"freedom"},{"tag":"out-2","protocol":"freedom"}]
	}`, freePort(t), freePort(t)))
	s := newSupervisor(t)
	if err := s.Apply(fakeBin(t, "listen"), cfg); err != nil {
		t.Fatal(err)
	}
	eps, _ := endpoints(cfg)
	for _, e := range eps {
		if !e.answers() {
			t.Fatalf("%s does not answer to its account", e.Addr)
		}
	}
	other := eps[1]
	other.User, other.Pass = eps[0].User, eps[0].Pass
	if other.answers() {
		t.Fatal("an inbound must not accept another inbound's account")
	}
}
