//go:build !windows && !unix

package sysproxy

import "os"

// No OS file lock here; the in-process mutex still serializes callers.
func tryLockFile(*os.File) (bool, error) { return true, nil }

func unlockFile(*os.File) error { return nil }
