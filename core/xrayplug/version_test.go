package xrayplug

import (
	"errors"
	"strings"
	"testing"
	"time"
)

func TestParseVersionOutput(t *testing.T) {
	cases := []struct {
		name   string
		out    string
		status VersionStatus
		ver    string
	}{
		{
			name:   "packaged_26_3_27",
			out:    "Xray 26.3.27 (Xray, Penetrates Everything.) Custom (go1.27.4 windows/amd64)\nA unified platform for anti-censorship.\n",
			status: VersionCompatible,
			ver:    "26.3.27",
		},
		{
			name:   "min_supported",
			out:    "Xray 25.1.1 (Xray, Penetrates Everything.) Custom",
			status: VersionCompatible,
			ver:    "25.1.1",
		},
		{
			name:   "legacy_1_8_24",
			out:    "Xray 1.8.24 (Xray, Penetrates Everything.) Custom",
			status: VersionIncompatible,
			ver:    "1.8.24",
		},
		{
			name:   "older_calver_24",
			out:    "Xray 24.12.31 (Xray, Penetrates Everything.) Custom",
			status: VersionIncompatible,
			ver:    "24.12.31",
		},
		{
			name:   "future_major_27",
			out:    "Xray 27.0.0 (Xray, Penetrates Everything.) Custom",
			status: VersionIncompatible,
			ver:    "27.0.0",
		},
		{
			name:   "unrecognized",
			out:    "custom-xray-wrapper build 42\n",
			status: VersionUnknown,
			ver:    "",
		},
		{
			name:   "empty",
			out:    "",
			status: VersionUnknown,
			ver:    "",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := ParseVersionOutput(tc.out)
			if got.Status != tc.status || got.Version != tc.ver {
				t.Fatalf("ParseVersionOutput(%q) = %+v, want status=%s ver=%q", tc.out, got, tc.status, tc.ver)
			}
		})
	}
}

func TestVersionHandshakeOutcomes(t *testing.T) {
	cfg := pluginConfig(20001, "out-1")
	emptyProbe := []byte(`{}`)

	t.Run("compatible", func(t *testing.T) {
		bin := fakeBin(t, "version-ok")
		p, err := ProbeVersion(bin)
		if err != nil || p.Status != VersionCompatible || p.Version != "26.3.27" {
			t.Fatalf("ProbeVersion = (%+v, %v), want compatible 26.3.27", p, err)
		}
		if err := ValidateWithBinary(bin, emptyProbe); err != nil {
			t.Fatalf("empty probe with compatible plugin: %v", err)
		}
		if err := ValidateWithBinary(bin, cfg); err != nil {
			t.Fatalf("real config with compatible plugin: %v", err)
		}
	})

	t.Run("incompatible_too_old", func(t *testing.T) {
		bin := fakeBin(t, "version-old")
		p, err := ProbeVersion(bin)
		var ie *VersionIncompatibleError
		if !errors.As(err, &ie) || !errors.Is(err, ErrPluginIncompatible) || ie.Found != "1.8.24" || p.Status != VersionIncompatible {
			t.Fatalf("ProbeVersion = (%+v, %v), want VersionIncompatibleError(1.8.24)", p, err)
		}
		if err := ValidateWithBinary(bin, emptyProbe); !errors.Is(err, ErrPluginIncompatible) {
			t.Fatalf("empty probe = %v, want ErrPluginIncompatible", err)
		}
		if err := ValidateWithBinary(bin, cfg); !errors.Is(err, ErrPluginIncompatible) {
			t.Fatalf("real config = %v, want ErrPluginIncompatible", err)
		}
		if err := newSupervisor(t).Apply(bin, cfg); !errors.Is(err, ErrPluginIncompatible) {
			t.Fatalf("Apply = %v, want ErrPluginIncompatible", err)
		}
	})

	t.Run("incompatible_future_major", func(t *testing.T) {
		bin := fakeBin(t, "version-future")
		if err := ValidateWithBinary(bin, cfg); !errors.Is(err, ErrPluginIncompatible) {
			t.Fatalf("real config = %v, want ErrPluginIncompatible", err)
		}
	})

	t.Run("unknown_unrecognized_keeps_compat_path", func(t *testing.T) {
		bin := fakeBin(t, "version-garbage")
		p, err := ProbeVersion(bin)
		if err != nil || p.Status != VersionUnknown {
			t.Fatalf("ProbeVersion = (%+v, %v), want (unknown, nil)", p, err)
		}
		// Empty probe reports ErrPluginVersionUnknown so the app can warn the user.
		if err := ValidateWithBinary(bin, emptyProbe); !errors.Is(err, ErrPluginVersionUnknown) {
			t.Fatalf("empty probe = %v, want ErrPluginVersionUnknown", err)
		}
		// Real config proceeds through xray run -test compatibility path.
		if err := ValidateWithBinary(bin, cfg); err != nil {
			t.Fatalf("real config compatibility path failed: %v", err)
		}
	})

	t.Run("unknown_legacy_no_version_subcommand_keeps_compat_path", func(t *testing.T) {
		bin := fakeBin(t, "listen")
		p, err := ProbeVersion(bin)
		if err != nil || p.Status != VersionUnknown {
			t.Fatalf("ProbeVersion = (%+v, %v), want (unknown, nil)", p, err)
		}
		if err := ValidateWithBinary(bin, emptyProbe); !errors.Is(err, ErrPluginVersionUnknown) {
			t.Fatalf("empty probe = %v, want ErrPluginVersionUnknown", err)
		}
		if err := ValidateWithBinary(bin, cfg); err != nil {
			t.Fatalf("real config compatibility path failed: %v", err)
		}
	})

	t.Run("unknown_nonzero_exit_with_banner_still_unknown_and_preflights", func(t *testing.T) {
		for _, mode := range []string{"version-nonzero-old-banner", "version-nonzero-ok-banner"} {
			t.Run(mode, func(t *testing.T) {
				bin := fakeBin(t, mode)
				p, err := ProbeVersion(bin)
				if err != nil || p.Status != VersionUnknown {
					t.Fatalf("ProbeVersion(%s) = (%+v, %v), want (unknown, nil)", mode, p, err)
				}
				if err := ValidateWithBinary(bin, emptyProbe); !errors.Is(err, ErrPluginVersionUnknown) {
					t.Fatalf("empty probe(%s) = %v, want ErrPluginVersionUnknown", mode, err)
				}
				if err := ValidateWithBinary(bin, cfg); err != nil {
					t.Fatalf("real config(%s) preflight failed: %v", mode, err)
				}
			})
		}
	})

	t.Run("unknown_timeout_is_bounded", func(t *testing.T) {
		prev := VersionTimeout
		VersionTimeout = 150 * time.Millisecond
		t.Cleanup(func() { VersionTimeout = prev })

		bin := fakeBin(t, "version-hang")
		start := time.Now()
		p, err := ProbeVersion(bin)
		elapsed := time.Since(start)
		if err != nil || p.Status != VersionUnknown || !strings.Contains(p.Reason, "timed out") {
			t.Fatalf("ProbeVersion = (%+v, %v), want timed out unknown", p, err)
		}
		if elapsed > 2*time.Second {
			t.Fatalf("ProbeVersion took %v, expected bounded timeout near 150ms", elapsed)
		}
	})
}
