//go:build windows

package svc

import (
	"path/filepath"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	pathMu    sync.Mutex
	pathCache = map[procKey]string{}
)

// WindowsSnapshot lists running processes with parent, creation time and
// full path (paths cached per process instance).
func WindowsSnapshot() ([]Proc, error) {
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil, err
	}
	defer windows.CloseHandle(snap)
	var e windows.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	var out []Proc
	seen := map[procKey]bool{}
	for err = windows.Process32First(snap, &e); err == nil; err = windows.Process32Next(snap, &e) {
		if e.ProcessID == 0 || e.ProcessID == 4 {
			continue
		}
		p, ok := describe(e.ProcessID)
		if !ok {
			continue
		}
		p.PPID = e.ParentProcessID
		seen[procKey{p.PID, p.Created}] = true
		out = append(out, p)
	}
	pathMu.Lock()
	for k := range pathCache {
		if !seen[k] {
			delete(pathCache, k)
		}
	}
	pathMu.Unlock()
	return out, nil
}

func describe(pid uint32) (Proc, bool) {
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return Proc{}, false
	}
	defer windows.CloseHandle(h)
	var created, exit, kernel, user windows.Filetime
	if err := windows.GetProcessTimes(h, &created, &exit, &kernel, &user); err != nil {
		return Proc{}, false
	}
	k := procKey{pid, created.Nanoseconds()}
	pathMu.Lock()
	path, ok := pathCache[k]
	pathMu.Unlock()
	if !ok {
		buf := make([]uint16, windows.MAX_LONG_PATH)
		n := uint32(len(buf))
		if err := windows.QueryFullProcessImageName(h, 0, &buf[0], &n); err != nil {
			return Proc{}, false
		}
		path = filepath.Clean(windows.UTF16ToString(buf[:n]))
		pathMu.Lock()
		pathCache[k] = path
		pathMu.Unlock()
	}
	return Proc{PID: pid, Created: k.created, Path: path}, true
}
