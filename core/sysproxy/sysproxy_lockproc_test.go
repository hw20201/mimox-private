package sysproxy

// Fifth M1 audit, P2-02: the receipt lock between separate processes (each
// mimox-core command is one) and its bounded wait. A real child process
// (this test binary run as a helper) holds the lock. Fake registry only.

import (
	"bufio"
	"errors"
	"io"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"testing"
	"time"
)

const helperEnv = "MIMOX_SYSPROXY_LOCK_HELPER"

// TestLockHelperProcess is the child: it takes the receipt lock with lock(),
// says "locked" on stdout and holds it until stdin gets a line (or closes),
// then releases it and exits. It does nothing in a normal test run.
func TestLockHelperProcess(t *testing.T) {
	p := os.Getenv(helperEnv)
	if p == "" {
		t.Skip("helper process only")
	}
	lockTimeout = 5 * time.Second
	unlock, err := lock(p)
	if err != nil {
		os.Stdout.WriteString("error " + err.Error() + "\n")
		os.Exit(2)
	}
	os.Stdout.WriteString("locked\n")
	_, _ = bufio.NewReader(os.Stdin).ReadString('\n')
	unlock()
	os.Stdout.WriteString("released\n")
	os.Exit(0)
}

type holder struct {
	cmd   *exec.Cmd
	stdin io.WriteCloser
	lines chan string
}

// holdLock starts a separate process that holds the lock on receipt p.
func holdLock(t *testing.T, p string) *holder {
	t.Helper()
	cmd := exec.Command(os.Args[0], "-test.run=^TestLockHelperProcess$", "-test.count=1")
	cmd.Env = append(os.Environ(), helperEnv+"="+p)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	h := &holder{cmd: cmd, stdin: stdin, lines: make(chan string, 16)}
	go func() {
		s := bufio.NewScanner(out)
		for s.Scan() {
			h.lines <- strings.TrimSpace(s.Text())
		}
		close(h.lines)
	}()
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
	})
	h.expect(t, "locked")
	return h
}

func (h *holder) expect(t *testing.T, want string) {
	t.Helper()
	timeout := time.After(30 * time.Second)
	for {
		select {
		case l, ok := <-h.lines:
			if !ok {
				t.Fatalf("helper ended before %q", want)
			}
			if l == want {
				return
			}
			if strings.HasPrefix(l, "error ") {
				t.Fatalf("helper: %s", l)
			}
		case <-timeout:
			t.Fatalf("helper did not say %q", want)
		}
	}
}

func shortLockTimeout(t *testing.T, d time.Duration) {
	t.Helper()
	t.Cleanup(func() { lockTimeout = 15 * time.Second })
	lockTimeout = d
}

// busyLeavesNothing: Set and Restore wait at most lockTimeout, return
// ErrBusy and touch neither the registry nor the receipt.
func busyLeavesNothing(t *testing.T, st *fakeStore, p string) {
	t.Helper()
	start := time.Now()
	err := Set(st, "127.0.0.1:7897", "", p)
	took := time.Since(start)
	if !errors.Is(err, ErrBusy) {
		t.Fatalf("set while another process holds the lock: %v", err)
	}
	if took < lockTimeout || took > lockTimeout+2*time.Second {
		t.Fatalf("waited %v, lockTimeout %v", took, lockTimeout)
	}
	if res, err := Restore(st, p); !errors.Is(err, ErrBusy) || res.Outcome != "" {
		t.Fatalf("restore: %+v %v", res, err)
	}
	if len(st.writes) != 0 || st.readCalls() != 0 {
		t.Fatalf("registry touched: writes=%v", st.writes)
	}
	if exists(p) {
		t.Fatal("a receipt was written without the lock")
	}
}

func setAndRestore(t *testing.T, st *fakeStore, p string) {
	t.Helper()
	if err := Set(st, "127.0.0.1:7897", "", p); err != nil {
		t.Fatal(err)
	}
	if res, err := Restore(st, p); err != nil || res.Outcome != OutcomeRestored || exists(p) {
		t.Fatalf("%+v %v", res, err)
	}
	mustEqual(t, st.vals, pacUser)
}

func TestLockHeldBySeparateProcessBlocks(t *testing.T) {
	t.Logf("GOOS=%s", runtime.GOOS)
	st, p := newStore(pacUser), receiptPath(t)
	shortLockTimeout(t, 300*time.Millisecond)
	h := holdLock(t, p)

	busyLeavesNothing(t, st, p)

	// The child releases the lock and exits normally.
	if _, err := h.stdin.Write([]byte("release\n")); err != nil {
		t.Fatal(err)
	}
	h.expect(t, "released")
	if err := h.cmd.Wait(); err != nil {
		t.Fatalf("helper exit: %v", err)
	}
	setAndRestore(t, st, p)
}

func TestLockReleasedWhenHolderProcessExits(t *testing.T) {
	t.Logf("GOOS=%s", runtime.GOOS)
	st, p := newStore(pacUser), receiptPath(t)
	shortLockTimeout(t, 300*time.Millisecond)
	h := holdLock(t, p)

	busyLeavesNothing(t, st, p)

	// The holder is killed: no unlock, no deferred code, no clean exit.
	if err := h.cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	if err := h.cmd.Wait(); err == nil {
		t.Fatal("killed helper exited cleanly")
	}
	// The OS has released its file lock.
	shortLockTimeout(t, 5*time.Second)
	setAndRestore(t, st, p)
}

func TestInProcessLockWaitIsBounded(t *testing.T) {
	st, p := newStore(pacUser), receiptPath(t)
	shortLockTimeout(t, 200*time.Millisecond)
	before := runtime.NumGoroutine()

	// Another operation in this process holds the lock.
	unlock, err := lock(p)
	if err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	_, err = lock(p)
	took := time.Since(start)
	if !errors.Is(err, ErrBusy) {
		t.Fatalf("second lock: %v", err)
	}
	if took < lockTimeout || took > lockTimeout+2*time.Second {
		t.Fatalf("waited %v, lockTimeout %v", took, lockTimeout)
	}
	busyLeavesNothing(t, st, p)

	// Nothing waits on after giving up, and the holder's release works.
	unlock()
	time.Sleep(50 * time.Millisecond)
	if after := runtime.NumGoroutine(); after > before {
		t.Fatalf("goroutines %d → %d: a waiter was left behind", before, after)
	}
	setAndRestore(t, st, p)
}
