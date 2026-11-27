//go:build linux || android

package xrayplug

import (
	"os/exec"
	"syscall"
)

// The plugin dies with the core: on Android the core process can be killed
// at any time, and an orphaned Xray would hold its ports.
func configureCmd(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
}

func afterStart(*exec.Cmd) {}
