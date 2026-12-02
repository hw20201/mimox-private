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
// interleave, plus an in-process mutex per path for callers in one process.
// The OS releases the file lock when a process dies, so a crash never
// leaves it held. The app also runs its system proxy commands one at a
// time (AppState._sysProxySerial); this lock does not rely on that.

// lockTimeout bounds the wait for another operation on the same receipt.
var lockTimeout = 15 * time.Second

// ErrBusy: another MimoX operation on the system proxy held the lock for
// longer than [lockTimeout].
var ErrBusy = errors.New("system proxy: another MimoX operation is still running")

var (
	pathLocksMu sync.Mutex
	pathLocks   = map[string]*sync.Mutex{}
)

func pathLock(path string) *sync.Mutex {
	key, err := filepath.Abs(path)
	if err != nil {
		key = filepath.Clean(path)
	}
	pathLocksMu.Lock()
	defer pathLocksMu.Unlock()
	m := pathLocks[key]
	if m == nil {
		m = &sync.Mutex{}
		pathLocks[key] = m
	}
	return m
}

// lock takes the receipt's lock and returns the function that releases it.
func lock(receiptPath string) (func(), error) {
	m := pathLock(receiptPath)
	m.Lock()
	f, err := os.OpenFile(receiptPath+".lock", os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		m.Unlock()
		return nil, fmt.Errorf("system proxy: open the lock: %w", err)
	}
	deadline := time.Now().Add(lockTimeout)
	for {
		ok, err := tryLockFile(f)
		if err != nil {
			f.Close()
			m.Unlock()
			return nil, fmt.Errorf("system proxy: lock: %w", err)
		}
		if ok {
			break
		}
		if time.Now().After(deadline) {
			f.Close()
			m.Unlock()
			return nil, ErrBusy
		}
		time.Sleep(20 * time.Millisecond)
	}
	return func() {
		_ = unlockFile(f)
		f.Close()
		m.Unlock()
	}, nil
}
