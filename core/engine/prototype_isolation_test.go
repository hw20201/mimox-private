package engine

// M2-ENG-01 (DATA-05): the single-peer WireGuard prototype (core/wgbridge +
// core/wgcore) is experimental. It must not reach production silently:
// neither the desktop core nor the Android core may depend on it. The
// production WireGuard path is mihomo's own, wrapped by wg_dualstack.go.
// Promoting the prototype is a later, explicit step (data contract §3).

import (
	"os"
	"os/exec"
	"strings"
	"testing"
)

func TestPrototypeIsNotInTheProductionCores(t *testing.T) {
	for _, tc := range []struct {
		pkg string
		env []string
	}{
		{"../cmd/mimox-core", nil},
		{"../android", []string{"GOOS=android", "GOARCH=arm64", "CGO_ENABLED=1"}},
	} {
		cmd := exec.Command("go", "list", "-deps", tc.pkg)
		cmd.Env = append(os.Environ(), tc.env...)
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatalf("go list -deps %s: %v\n%s", tc.pkg, err, out)
		}
		deps := strings.Fields(string(out))
		if len(deps) < 10 {
			t.Fatalf("go list -deps %s listed too little: %q", tc.pkg, deps)
		}
		for _, dep := range deps {
			if strings.HasSuffix(dep, "/core/wgbridge") || strings.HasSuffix(dep, "/core/wgcore") {
				t.Fatalf("%s depends on the prototype %s", tc.pkg, dep)
			}
		}
	}
}
