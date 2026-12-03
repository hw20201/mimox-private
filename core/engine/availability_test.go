package engine

// M2-ENG-01 (DATA-05): the preflight reports a missing plugin with a stable
// code, only after the config itself passed, and never for a config without
// Xray nodes.

import (
	"errors"
	"fmt"
	"path/filepath"
	"strings"
	"testing"

	"github.com/seweratian/mimox/core/xrayplug"
	"github.com/seweratian/mimox/core/xrayplug/xraytest"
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
      settings:
        auth: password
        accounts:
          - {user: u, pass: p}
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
	// The outbound Xray names travels the same way; a rejection of the
	// config as a whole names none.
	for msg, want := range map[string]string{
		"main: failed to load config files: [stdin:] > infra/conf: failed to build outbound config with tag out-2 > infra/conf: invalid \"password\": x": "[" + CodeOutboundInvalid + " out-2] ",
		"main: failed to load config files: [stdin:] > infra/conf: failed to build routing configuration":                                                "[" + CodeOutboundInvalid + "] ",
	} {
		if err := coded(fmt.Errorf("%w: %s", xrayplug.ErrOutboundInvalid, msg)); !strings.HasPrefix(err.Error(), want) {
			t.Fatalf("error text %q, want prefix %q", err, want)
		}
	}
}

// The real Xray names the outbound it cannot build (skipped without the
// binary: CI has none).
func TestRealXrayNamesTheRejectedOutbound(t *testing.T) {
	bin := xrayBin(t)
	cfg := strings.Replace(withXray, `  outbounds:
    - tag: out-1
      protocol: freedom
`, `  outbounds:
    - tag: out-1
      protocol: freedom
    - tag: out-2
      protocol: vless
      settings: {vnext: [{address: a.example.com, port: 443, users: [{id: 11111111-2222-3333-4444-555555555555, encryption: none}]}]}
      streamSettings: {network: tcp, security: reality, realitySettings: {publicKey: not-a-key, serverName: a.example.com}}
`, 1)
	err := ValidateWithXray(t.TempDir(), bin, []byte(cfg))
	var ce *CodedError
	if !errors.As(err, &ce) || ce.Code != CodeOutboundInvalid || ce.Resource != "out-2" {
		t.Fatalf("got %v, want outbound_invalid naming out-2", err)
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

func TestPluginVersionProbeCodes(t *testing.T) {
	dir := t.TempDir()

	// Compatible plugin: probe and real config both pass.
	okBin := xraytest.Bin(t, "version-ok")
	if err := ValidateWithXray(dir, okBin, []byte(pluginProbe)); err != nil {
		t.Fatalf("compatible probe = %v, want nil", err)
	}
	if err := ValidateWithXray(dir, okBin, []byte(withXray)); err != nil {
		t.Fatalf("compatible config = %v, want nil", err)
	}

	// Incompatible plugin: probe and real config both fail closed with CodePluginIncompatible + version.
	oldBin := xraytest.Bin(t, "version-old")
	for name, cfg := range map[string]string{"probe": pluginProbe, "config": withXray} {
		err := ValidateWithXray(dir, oldBin, []byte(cfg))
		var ce *CodedError
		if !errors.As(err, &ce) || ce.Code != CodePluginIncompatible || ce.Resource != "1.8.24" {
			t.Fatalf("incompatible %s = %v, want CodePluginIncompatible(1.8.24)", name, err)
		}
		if !strings.HasPrefix(err.Error(), "["+CodePluginIncompatible+" 1.8.24] ") {
			t.Fatalf("incompatible %s text = %q", name, err.Error())
		}
	}

	// Unknown version plugin: probe signals CodePluginVersionUnknown (warning), real config passes (compat path).
	var ce *CodedError
	for _, mode := range []string{"version-garbage", "version-nonzero-old-banner"} {
		unkBin := xraytest.Bin(t, mode)
		err := ValidateWithXray(dir, unkBin, []byte(pluginProbe))
		if !errors.As(err, &ce) || ce.Code != CodePluginVersionUnknown {
			t.Fatalf("unknown(%s) probe = %v, want CodePluginVersionUnknown", mode, err)
		}
		if err := ValidateWithXray(dir, unkBin, []byte(withXray)); err != nil {
			t.Fatalf("unknown(%s) real config compatibility path failed: %v", mode, err)
		}
	}

	// Structural errors (mihomo or Xray outbound structure) still fail BEFORE
	// plugin incompatibility is reported, so subscription content checks never
	// accept broken configs even when the local plugin is incompatible.
	brokenMihomo := strings.Replace(withXray, "MATCH,DIRECT", "MATCH,NO-SUCH-TARGET", 1)
	if err := ValidateWithXray(dir, oldBin, []byte(brokenMihomo)); err == nil || errors.As(err, &ce) {
		t.Fatalf("broken mihomo config with incompatible plugin = %v, want structural error", err)
	}
	brokenXray := strings.Replace(withXray, "listen: 127.0.0.1", "listen: 0.0.0.0", 1)
	if err := ValidateWithXray(dir, oldBin, []byte(brokenXray)); err == nil || errors.As(err, &ce) {
		t.Fatalf("broken xray config with incompatible plugin = %v, want structural error", err)
	}
}
