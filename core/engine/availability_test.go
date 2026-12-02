package engine

// M2-ENG-01 (DATA-05): the preflight reports a missing plugin with a stable
// code, only after the config itself passed, and never for a config without
// Xray nodes.

import (
	"errors"
	"path/filepath"
	"strings"
	"testing"

	"github.com/seweratian/mimox/core/xrayplug"
)

const mihomoOnly = `mixed-port: 0
mode: rule
rules:
  - MATCH,DIRECT
`

const withXray = mihomoOnly + `x-mimox-xray:
  inbounds:
    - tag: in-1
      listen: 127.0.0.1
      port: 20001
      protocol: socks
  outbounds:
    - tag: out-1
      protocol: freedom
`

func TestPreflightReportsAMissingPluginWithItsCode(t *testing.T) {
	dir := t.TempDir()
	missing := filepath.Join(dir, "xray-not-here")

	err := ValidateWithXray(dir, missing, []byte(withXray))
	var ce *CodedError
	if !errors.As(err, &ce) || ce.Code != CodePluginMissing || !errors.Is(err, xrayplug.ErrNoBinary) {
		t.Fatalf("got %v, want CodePluginMissing wrapping ErrNoBinary", err)
	}
	// The app reads the code from the text the CLI and JNI pass on.
	if !strings.HasPrefix(err.Error(), "["+CodePluginMissing+"] ") {
		t.Fatalf("error text %q does not start with the code", err)
	}

	if err := ValidateWithXray(dir, missing, []byte(mihomoOnly)); err != nil {
		t.Fatalf("a config without Xray nodes must pass without the plugin, got %v", err)
	}

	// A broken config is reported as such, even with the plugin missing.
	broken := strings.Replace(withXray, "MATCH,DIRECT", "MATCH,NO-SUCH-TARGET", 1)
	err = ValidateWithXray(dir, missing, []byte(broken))
	if err == nil || errors.As(err, &ce) {
		t.Fatalf("broken config with the plugin missing: got %v, want the config error", err)
	}
}

func TestCodedFailures(t *testing.T) {
	for _, tc := range []struct {
		err  error
		code string
	}{
		{xrayplug.ErrNoBinary, CodePluginMissing},
		{&xrayplug.PortUnavailableError{Addr: "127.0.0.1:1", Err: errors.New("in use")}, CodePortUnavailable},
		{xrayplug.ErrOutboundInvalid, CodeOutboundInvalid},
	} {
		var ce *CodedError
		if err := coded(tc.err); !errors.As(err, &ce) || ce.Code != tc.code || !errors.Is(err, tc.err) {
			t.Fatalf("coded(%v) = %v, want %s", tc.err, err, tc.code)
		}
	}
	// The port travels as the code's parameter, not inside free text.
	err := coded(&xrayplug.PortUnavailableError{Addr: "127.0.0.1:20001", Err: errors.New("in use")})
	if !strings.HasPrefix(err.Error(), "["+CodePortUnavailable+" 127.0.0.1:20001] ") {
		t.Fatalf("error text %q", err)
	}
	plain := errors.New("other")
	if coded(plain) != plain {
		t.Fatal("an unknown failure keeps no code")
	}
}

// The app asks whether the plugin is there with this config (Dart
// xrayPluginProbe in lib/domain/engine_capability.dart, the same text): it
// must pass every other check, so the only answer it can get without the
// plugin is CodePluginMissing, and with the plugin none.
const pluginProbe = "mode: rule\nrules:\n  - MATCH,DIRECT\nx-mimox-xray: {}\n"

func TestPluginProbe(t *testing.T) {
	dir := t.TempDir()
	err := ValidateWithXray(dir, filepath.Join(dir, "xray-not-here"), []byte(pluginProbe))
	var ce *CodedError
	if !errors.As(err, &ce) || ce.Code != CodePluginMissing {
		t.Fatalf("probe without the plugin: got %v, want CodePluginMissing", err)
	}
	bin := xrayBin(t) // the real binary from here on
	if err := ValidateWithXray(dir, bin, []byte(pluginProbe)); err != nil {
		t.Fatalf("probe with the plugin: %v", err)
	}
}
