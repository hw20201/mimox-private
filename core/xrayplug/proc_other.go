//go:build !linux && !android && !windows

package xrayplug

import "os/exec"

func configureCmd(*exec.Cmd) {}

func afterStart(*exec.Cmd) {}
