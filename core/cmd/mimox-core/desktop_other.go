//go:build !windows

package main

import "errors"

var errWindowsOnly = errors.New("windows only for now")

func cmdSvc([]string) error { return errWindowsOnly }
func cmdWhoami() error      { return errWindowsOnly }
func cmdProcs() error       { return errWindowsOnly }
