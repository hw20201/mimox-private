package sysproxy

// Operations on one receipt are serialized (lock.go). Run with -race: the
// fake registry and the receipt are shared without any synchronization of
// their own, so an operation running into another is a reported race, and
// the store also flags two calls in flight at once.

import (
	"errors"
	"fmt"
	"os"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// sharedStore is the fake registry seen by several goroutines (several
// mimox-core processes). It flags overlapping calls.
type sharedStore struct {
	*fakeStore
	busy    atomic.Int32
	overlap atomic.Bool
}

func (s *sharedStore) enter() func() {
	if !s.busy.CompareAndSwap(0, 1) {
		s.overlap.Store(true)
		return func() {}
	}
	time.Sleep(50 * time.Microsecond) // widen the window for a second caller
	return func() { s.busy.Store(0) }
}

func (s *sharedStore) Read() (Snapshot, error) {
	defer s.enter()()
	return s.fakeStore.Read()
}

func (s *sharedStore) Write(name string, v Value) error {
	defer s.enter()()
	return s.fakeStore.Write(name, v)
}

func TestConcurrentOperationsOnOneReceiptAreSerialized(t *testing.T) {
	st, p := &sharedStore{fakeStore: newStore(pacUser)}, receiptPath(t)
	var wg sync.WaitGroup
	errs := make(chan error, 64)
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			for j := 0; j < 5; j++ {
				if err := Set(st, fmt.Sprintf("127.0.0.1:%d", 7890+i), "", p); err != nil {
					errs <- fmt.Errorf("set %d: %w", i, err)
					return
				}
				if _, err := Observe(st, p); err != nil {
					errs <- err
					return
				}
				if _, err := Status(st, p); err != nil {
					errs <- err
					return
				}
				if res, err := Restore(st, p); err != nil || (res.Outcome != OutcomeRestored && res.Outcome != OutcomeNothing) {
					errs <- fmt.Errorf("restore %d: %+v %v", i, res, err)
					return
				}
			}
		}(i)
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Error(err)
	}
	if st.overlap.Load() {
		t.Fatal("two operations used the registry at the same time")
	}
	// Each Restore saw either its own takeover or another's, always with
	// the earliest original: the user's settings are back exactly.
	mustEqual(t, st.vals, pacUser)
	if exists(p) {
		t.Fatal("receipt left")
	}
}

// A second handle on the lock file in this process holds the OS lock (the
// separate-process case is sysproxy_lockproc_test.go): the operation
// waits, and gives up with ErrBusy without touching anything.
func TestLockHeldByAnotherHandleBlocks(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	other, err := os.OpenFile(p+".lock", os.O_RDWR|os.O_CREATE, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer other.Close()
	if ok, err := tryLockFile(other); !ok || err != nil {
		t.Fatalf("%v %v", ok, err)
	}
	t.Cleanup(func() { lockTimeout = 15 * time.Second })
	lockTimeout = 100 * time.Millisecond

	if err := Set(st, "127.0.0.1:7897", "", p); !errors.Is(err, ErrBusy) || len(st.writes) != 0 || exists(p) {
		t.Fatalf("%v writes=%v", err, st.writes)
	}
	if _, err := Restore(st, p); !errors.Is(err, ErrBusy) {
		t.Fatalf("%v", err)
	}

	// Released: the operation runs.
	if err := unlockFile(other); err != nil {
		t.Fatal(err)
	}
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeRestored {
		t.Fatalf("%+v %v", res, err)
	}
}
