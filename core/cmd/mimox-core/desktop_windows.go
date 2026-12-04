package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unsafe"

	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"

	msvc "github.com/seweratian/mimox/core/svc"
)

// cmdSvc sends one command (a JSON request) to mimox-svc and prints the
// JSON reply. Exit code 3: the service could not be reached; "absent" is set
// only when its pipe does not exist (not installed or not running), not when
// the pipe refused or timed out.
func cmdSvc(args []string) error {
	if len(args) != 1 {
		return fmt.Errorf("usage: mimox-core svc '<json request>'")
	}
	var r msvc.Request
	if err := json.Unmarshal([]byte(args[0]), &r); err != nil {
		return err
	}
	timeout := 3 * time.Second
	c, err := winio.DialPipe(msvc.PipeName, &timeout)
	if err != nil {
		if errors.Is(err, windows.ERROR_FILE_NOT_FOUND) {
			fmt.Println(`{"ok":false,"error":"service not running","absent":true}`)
		} else {
			b, _ := json.Marshal(map[string]any{"ok": false, "error": err.Error()})
			fmt.Println(string(b))
		}
		os.Exit(3)
	}
	// Printed as the service sent it: the app reads a field the service
	// left out as unknown, not as its zero value.
	reply, err := msvc.CallRaw(c, r)
	if err != nil {
		return err
	}
	fmt.Println(string(reply))
	return nil
}

// cmdWhoami prints the current user's SID (the service is installed for it).
func cmdWhoami() error {
	u, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		return err
	}
	fmt.Println(u.User.Sid.String())
	return nil
}

type procInfo struct {
	PID  uint32 `json:"pid"`
	Name string `json:"name"`
	Path string `json:"path,omitempty"`
	Icon string `json:"icon,omitempty"` // base64 PNG, with -icons
}

// cmdProcs prints the running programs (one entry per exe path) for the
// process picker (SPEC §6.5.7). Paths the user cannot open are left empty.
func cmdProcs(args []string) error {
	icons := len(args) > 0 && args[0] == "-icons"
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(snap)
	var e windows.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	seen := map[string]bool{}
	var out []procInfo
	for err = windows.Process32First(snap, &e); err == nil; err = windows.Process32Next(snap, &e) {
		name := windows.UTF16ToString(e.ExeFile[:])
		if e.ProcessID == 0 || name == "" {
			continue
		}
		p := procInfo{PID: e.ProcessID, Name: name, Path: exePath(e.ProcessID)}
		key := strings.ToLower(p.Name + "|" + p.Path)
		if seen[key] {
			continue
		}
		seen[key] = true
		if icons && p.Path != "" {
			p.Icon = iconPNG(p.Path, 0, 32)
		}
		out = append(out, p)
	}
	sort.Slice(out, func(i, j int) bool { return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name) })
	b, _ := json.Marshal(out)
	fmt.Println(string(b))
	return nil
}

func exePath(pid uint32) string {
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return ""
	}
	defer windows.CloseHandle(h)
	buf := make([]uint16, windows.MAX_LONG_PATH)
	n := uint32(len(buf))
	if err := windows.QueryFullProcessImageName(h, 0, &buf[0], &n); err != nil {
		return ""
	}
	return filepath.Clean(windows.UTF16ToString(buf[:n]))
}
