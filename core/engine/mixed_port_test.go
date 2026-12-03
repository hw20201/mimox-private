package engine

import (
	"bufio"
	"errors"
	"fmt"
	"net"
	"os"
	"strings"
	"testing"
)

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

// startFakeProxyListener binds 127.0.0.1:0 and answers HTTP CONNECT with
// "HTTP/1.1 200 Connection established", mimicking an external process (or
// another proxy) occupying the port so TCP connect and HTTP 200 alone cannot
// distinguish it from this deployment's mihomo listener.
func startFakeProxyListener(t *testing.T) (net.Listener, int) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen fake occupant: %v", err)
	}
	go func() {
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
			}(c)
		}
	}()
	t.Cleanup(func() { _ = ln.Close() })
	return ln, ln.Addr().(*net.TCPAddr).Port
}

func mixedConfig(port int) []byte {
	return []byte(fmt.Sprintf("mixed-port: %d\nmode: rule\nlog-level: silent\nrules:\n  - MATCH,DIRECT\n", port))
}

func TestMixedPortStartFailsWhenOccupiedByExternalListener(t *testing.T) {
	defer Stop()
	_, occupied := startFakeProxyListener(t)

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
	_, occupiedB := startFakeProxyListener(t)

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
	_, externalPort := startFakeProxyListener(t)

	if err := Start(Options{HomeDir: mixedTempHome(t)}, mixedConfig(portA)); err != nil {
		t.Fatalf("Start failed: %v", err)
	}
	// Probing an external listener that even replies HTTP 200 to CONNECT must fail
	// because THIS mihomo process never observed the probe connection's SrcPort.
	if err := probeMixedPortOwner(externalPort, nil); err == nil {
		t.Fatalf("probeMixedPortOwner(%d) unexpectedly succeeded against external HTTP proxy", externalPort)
	}
	if err := probeMixedPortOwner(portA, nil); err != nil {
		t.Fatalf("probeMixedPortOwner(%d) failed against our own listener: %v", portA, err)
	}
}
