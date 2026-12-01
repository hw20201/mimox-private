package main

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// AUD-06: When -instance-id is supplied and the authenticated health endpoint
// fails to bind/listen, cmdRun MUST return an error and NEVER proceed to READY.
func TestAUD_06_HealthListenFailureRefusesReady(t *testing.T) {
	// Occupy a loopback port so -health-listen fails deterministically.
	occupied, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()

	dir := t.TempDir()
	home := filepath.Join(dir, "home")
	if err := os.MkdirAll(home, 0o755); err != nil {
		t.Fatal(err)
	}
	cfgPath := filepath.Join(dir, "config.yaml")
	cfg := "mixed-port: 0\nmode: rule\nproxies: []\nproxy-groups: []\nrules:\n  - MATCH,DIRECT\n"
	if err := os.WriteFile(cfgPath, []byte(cfg), 0o600); err != nil {
		t.Fatal(err)
	}

	err = cmdRun([]string{
		"-home", home,
		"-config", cfgPath,
		"-controller", "127.0.0.1:0",
		"-secret", "test-secret",
		"-instance-id", "inst-aud06-fail",
		"-health-listen", occupied.Addr().String(),
	})
	if err == nil {
		t.Fatal("expected cmdRun to fail when authenticated health endpoint cannot listen")
	}
	if !strings.Contains(err.Error(), "failed to start authenticated health endpoint") {
		t.Fatalf("unexpected error: %v", err)
	}
}
