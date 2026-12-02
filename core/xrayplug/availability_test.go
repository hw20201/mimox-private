package xrayplug

// M2-ENG-01 (DATA-05): a missing plugin, a taken port and a failed restore,
// against a fake Xray: this test binary run as a child (TestMain). It reads
// the config on stdin like Xray, listens on every inbound and blocks; with an
// outbound tagged "boom", or MIMOX_FAKE_XRAY=exit, it exits at once instead.
// No real Xray is involved; TestXrayAcceptance (core/engine) is that check.

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"testing"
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
				_ = conn.Close()
			}
		}()
	}
	select {}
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

func pluginConfig(port int, outboundTag string) []byte {
	return []byte(fmt.Sprintf(`{
		"inbounds": [{"tag":"in-1","listen":"127.0.0.1","port":%d,"protocol":"socks"}],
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
