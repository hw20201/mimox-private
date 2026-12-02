package sysproxy

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// Every operation on a receipt (Set, Restore, Repair, Status, Observe)
// holds an exclusive lock for that receipt path: an OS file lock on
// "<receipt>.lock" so two mimox-core processes (each command is one) never
// interleave, plus an in-process lock per path for callers in one process.
// The OS releases the file lock when a process dies, so a crash never
// leaves it held. The app also runs its system proxy commands one at a
// time (AppState._sysProxySerial); this lock does not rely on that.
//
// Both waits share one deadline, lockTimeout from the call: past it the
// operation returns ErrBusy having touched neither the registry nor the
// receipt, and holds nothing.

// lockTimeout bounds the whole wait for another operation on the receipt.
var lockTimeout = 15 * time.Second

// lockPoll is how often a held OS file lock is tried again.
const lockPoll = 20 * time.Millisecond

// ErrBusy: another MimoX operation on the system proxy held the lock for
// longer than [lockTimeout].
var ErrBusy = errors.New("system proxy: another MimoX operation is still running")

var (
	pathLocksMu sync.Mutex
	// One-slot channels: a send takes the lock, a receive releases it. A
	// send can wait in a select with a timer, which sync.Mutex cannot.
	pathLocks = map[string]chan struct{}{}
)

func pathLock(path string) chan struct{} {
	key, err := filepath.Abs(path)
	if err != nil {
		key = filepath.Clean(path)
	}
	pathLocksMu.Lock()
	defer pathLocksMu.Unlock()
	l := pathLocks[key]
	if l == nil {
		l = make(chan struct{}, 1)
		pathLocks[key] = l
	}
	return l
}

// lock takes the receipt's lock and returns the function that releases it.
func lock(receiptPath string) (func(), error) {
	deadline := time.Now().Add(lockTimeout)

	// In this process: wait at most until the deadline.
	l := pathLock(receiptPath)
	wait := time.NewTimer(time.Until(deadline))
	select {
	case l <- struct{}{}:
		wait.Stop()
	case <-wait.C:
		return nil, ErrBusy
	}
	release := func() { <-l }

	// Across processes: the OS file lock, tried until the same deadline.
	f, err := os.OpenFile(receiptPath+".lock", os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		release()
		return nil, fmt.Errorf("system proxy: open the lock: %w", err)
	}
	for {
		ok, err := tryLockFile(f)
		if err != nil {
			f.Close()
			release()
			return nil, fmt.Errorf("system proxy: lock: %w", err)
		}
		if ok {
			break
		}
		left := time.Until(deadline)
		if left <= 0 {
			f.Close()
			release()
			return nil, ErrBusy
		}
		time.Sleep(min(lockPoll, left))
	}
	return func() {
		_ = unlockFile(f)
		f.Close()
		release()
	}, nil
}
