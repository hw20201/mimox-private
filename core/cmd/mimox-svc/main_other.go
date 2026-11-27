//go:build !windows

// Command mimox-svc is Windows only for now (SPEC §6.5.8: macOS / Linux later).
package main

import (
	"fmt"
	"os"
)

func main() {
	fmt.Fprintln(os.Stderr, "mimox-svc: Windows only for now")
	os.Exit(1)
}
