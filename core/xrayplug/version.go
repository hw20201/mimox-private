package xrayplug

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// VersionStatus classifies the result of probing the Xray plugin binary's
// reported version (`xray version`).
type VersionStatus string

const (
	VersionCompatible   VersionStatus = "compatible"
	VersionIncompatible VersionStatus = "incompatible"
	VersionUnknown      VersionStatus = "unknown"
)

// Supported Xray-core CalVer window: >= 25.1.1 and < 27.0.0.
// Current packaged artifact (plugins/xray/go.mod v1.260327.0) prints:
//
//	Xray 26.3.27 (Xray, Penetrates Everything.) Custom (...)
var (
	minVersion = [3]int{25, 1, 1}
	maxVersion = [3]int{27, 0, 0} // exclusive
)

// RequiredVersionRange describes the supported version range for diagnostics.
const RequiredVersionRange = ">=25.1.1 <27.0.0"

// VersionTimeout bounds how long ProbeVersion waits for `xray version`.
var VersionTimeout = 3 * time.Second

// ErrPluginIncompatible means the plugin reported a version outside the
// supported range.
var ErrPluginIncompatible = errors.New("xray plugin version is incompatible")

// ErrPluginVersionUnknown means the plugin binary exists and passed the probe
// config check, but its version could not be identified (compatibility path).
var ErrPluginVersionUnknown = errors.New("xray plugin version could not be determined")

// VersionIncompatibleError carries the detected version and required range.
type VersionIncompatibleError struct {
	Found    string
	Required string
}

func (e *VersionIncompatibleError) Error() string {
	return fmt.Sprintf("%s: found %s, requires %s", ErrPluginIncompatible, e.Found, e.Required)
}

func (e *VersionIncompatibleError) Unwrap() error { return ErrPluginIncompatible }

// VersionProbe is the structured outcome of [ProbeVersion].
type VersionProbe struct {
	Status  VersionStatus
	Version string
	Reason  string
}

var xrayVersionBanner = regexp.MustCompile(`(?i)\bXray\s+v?(\d+)\.(\d+)\.(\d+)\b`)

// ParseVersionOutput classifies raw stdout/stderr output from `xray version`.
func ParseVersionOutput(out string) VersionProbe {
	m := xrayVersionBanner.FindStringSubmatch(out)
	if m == nil {
		return VersionProbe{
			Status: VersionUnknown,
			Reason: "unrecognized version output",
		}
	}
	maj, err1 := strconv.Atoi(m[1])
	min, err2 := strconv.Atoi(m[2])
	pat, err3 := strconv.Atoi(m[3])
	if err1 != nil || err2 != nil || err3 != nil {
		return VersionProbe{
			Status: VersionUnknown,
			Reason: "unparseable version numbers",
		}
	}
	ver := fmt.Sprintf("%d.%d.%d", maj, min, pat)
	got := [3]int{maj, min, pat}
	if compareVer(got, minVersion) < 0 || compareVer(got, maxVersion) >= 0 {
		return VersionProbe{
			Status:  VersionIncompatible,
			Version: ver,
			Reason:  fmt.Sprintf("version %s is outside %s", ver, RequiredVersionRange),
		}
	}
	return VersionProbe{
		Status:  VersionCompatible,
		Version: ver,
	}
}

func compareVer(a, b [3]int) int {
	for i := 0; i < 3; i++ {
		if a[i] < b[i] {
			return -1
		}
		if a[i] > b[i] {
			return 1
		}
	}
	return 0
}

// ProbeVersion runs `<bin> version` with a bounded timeout ([VersionTimeout])
// and classifies the binary as compatible, incompatible, or unknown.
// Returns [ErrNoBinary] if the binary does not exist, or
// [*VersionIncompatibleError] when a recognized version is out of range.
// An unknown version (missing/unrecognized output, non-zero exit, or timeout)
// returns nil error with Status == VersionUnknown so callers can keep the
// compatibility path while surfacing a warning.
func ProbeVersion(bin string) (VersionProbe, error) {
	if err := locate(bin); err != nil {
		return VersionProbe{Status: VersionUnknown, Reason: err.Error()}, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), VersionTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "version")
	cmd.Stdin = bytes.NewReader(nil)
	var out bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &out
	configureCmd(cmd)
	runErr := cmd.Run()
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return VersionProbe{
			Status: VersionUnknown,
			Reason: "version probe timed out",
		}, nil
	}
	probe := ParseVersionOutput(out.String())
	if probe.Status == VersionIncompatible {
		return probe, &VersionIncompatibleError{
			Found:    probe.Version,
			Required: RequiredVersionRange,
		}
	}
	if probe.Status == VersionCompatible {
		return probe, nil
	}
	if runErr != nil {
		msg := strings.TrimSpace(out.String())
		if msg == "" {
			msg = runErr.Error()
		}
		return VersionProbe{
			Status: VersionUnknown,
			Reason: msg,
		}, nil
	}
	return probe, nil
}
