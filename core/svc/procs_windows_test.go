//go:build windows

package svc

import (
	"os"
	"testing"
)

func TestWindowsSnapshotFindsSelf(t *testing.T) {
	ps, err := WindowsSnapshot()
	if err != nil {
		t.Fatal(err)
	}
	for _, p := range ps {
		if p.PID == uint32(os.Getpid()) {
			if p.Path == "" || p.PPID == 0 || p.Created == 0 {
				t.Fatalf("self: %+v", p)
			}
			return
		}
	}
	t.Fatalf("self not in %d processes", len(ps))
}
