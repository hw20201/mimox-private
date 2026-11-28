// mimox-setup is MimoX's Windows installer and uninstaller.
//
// Built with the release folder zipped into it (-tags payload, see
// tools/build_installer.ps1) it installs; built without, it is the
// uninstall.exe that the installer puts next to mimox.exe.
//
// A wizard (gui_windows.go): the install folder (default per user on the
// system drive, %LOCALAPPDATA%\Programs\MimoX; any folder can be chosen,
// one that needs administrator rights is installed by an elevated copy),
// Start menu and optional desktop shortcuts, and an entry in Settings →
// Apps. The user's data (profiles, settings) lives in AppData\Roaming and
// is never touched.
package main

import (
	"archive/zip"
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const (
	appName   = "MimoX"
	uninstKey = `Software\Microsoft\Windows\CurrentVersion\Uninstall\MimoX`
	// The TUN / process proxy service the app installs (core/cmd/mimox-svc).
	serviceName = "MimoXSvc"
)

// version is set with -ldflags "-X main.version=…".
var version = "dev"

// defaultDir: where an earlier install is, else the per-user programs
// folder on the system drive (no administrator rights needed).
func defaultDir() string {
	if k, err := registry.OpenKey(registry.CURRENT_USER, uninstKey, registry.QUERY_VALUE); err == nil {
		defer k.Close()
		if v, _, err := k.GetStringValue("InstallLocation"); err == nil && v != "" {
			return v
		}
	}
	return filepath.Join(os.Getenv("LOCALAPPDATA"), "Programs", appName)
}

func main() {
	var err error
	switch {
	case len(payload) > 0 && hasArg("-preview"):
		err = preview(argValue("-preview"))
	case len(payload) > 0 && hasArg("-elevated"):
		// The wizard re-ran itself with administrator rights for a folder
		// that needs them: install there, no window.
		err = doInstall(argValue("-dir"), argValue("-desktop") == "1", nil)
	case len(payload) > 0 && !hasArg("-uninstall"):
		err = runWizard()
	default:
		err = uninstall()
	}
	if err != nil && !errors.Is(err, errCancelled) {
		msg(fmt.Sprintf("%s\n\n%v", tr("出错了", "Something went wrong"), err), windows.MB_ICONERROR)
		os.Exit(1)
	}
}

var errCancelled = errors.New("cancelled")

func hasArg(a string) bool {
	for _, x := range os.Args[1:] {
		if strings.EqualFold(x, a) {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------- install

// argValue returns the argument after name ("-dir X").
func argValue(name string) string {
	a := os.Args[1:]
	for i := 0; i+1 < len(a); i++ {
		if strings.EqualFold(a[i], name) {
			return a[i+1]
		}
	}
	return ""
}

// payloadSize is the installed size in bytes.
func payloadSize() int64 {
	zr, err := zip.NewReader(bytes.NewReader(payload), int64(len(payload)))
	if err != nil {
		return 0
	}
	var n int64
	for _, f := range zr.File {
		n += int64(f.UncompressedSize64)
	}
	return n
}

// doInstall unpacks MimoX into dir, makes the shortcuts and the Apps entry.
// progress (may be nil) gets bytes done of total.
func doInstall(dir string, desktop bool, progress func(done, total int64)) error {
	if dir == "" || !filepath.IsAbs(dir) {
		return fmt.Errorf(tr("安装位置无效：%q", "invalid install location: %q"), dir)
	}
	zr, err := zip.NewReader(bytes.NewReader(payload), int64(len(payload)))
	if err != nil {
		return fmt.Errorf("payload: %w", err)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	total := payloadSize()
	var done int64
	for _, f := range zr.File {
		if err := extract(f, dir); err != nil {
			return err
		}
		done += int64(f.UncompressedSize64)
		if progress != nil {
			progress(done, total)
		}
	}
	exe := filepath.Join(dir, "mimox.exe")
	if _, err := os.Stat(exe); err != nil {
		return fmt.Errorf("mimox.exe missing after install: %w", err)
	}
	links := []string{filepath.Join(os.Getenv("APPDATA"), `Microsoft\Windows\Start Menu\Programs`, appName+".lnk")}
	if desktop {
		links = append(links, filepath.Join(userDesktop(), appName+".lnk"))
	}
	for _, l := range links {
		if err := shortcut(l, exe, dir); err != nil {
			return fmt.Errorf("shortcut %s: %w", l, err)
		}
	}
	if err := register(dir, exe, total); err != nil {
		return fmt.Errorf("register: %w", err)
	}
	return nil
}

// writable reports whether files can be created in dir without
// administrator rights (Program Files cannot).
func writable(dir string) (bool, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		if errors.Is(err, os.ErrPermission) {
			return false, nil
		}
		return false, err
	}
	f, err := os.CreateTemp(dir, ".mimox-setup-")
	if err != nil {
		if errors.Is(err, os.ErrPermission) {
			return false, nil
		}
		return false, err
	}
	name := f.Name()
	f.Close()
	os.Remove(name)
	return true, nil
}

func launch(dir string) {
	c := exec.Command(filepath.Join(dir, "mimox.exe"))
	c.Dir = dir
	_ = c.Start()
}

// extract writes one zip entry under dir (never outside it). Names may use
// "/" or "\" (Windows PowerShell's Compress-Archive writes "\", folder
// entries included, which zip readers do not take for folders).
func extract(f *zip.File, dir string) error {
	slashed := strings.ReplaceAll(f.Name, `\`, "/")
	isDir := strings.HasSuffix(slashed, "/") || f.FileInfo().IsDir()
	target := filepath.Join(dir, filepath.FromSlash(strings.TrimSuffix(slashed, "/")))
	if rel, err := filepath.Rel(dir, target); err != nil || rel == "." || strings.HasPrefix(rel, "..") {
		if isDir && rel == "." {
			return nil
		}
		return fmt.Errorf("bad path in payload: %s", f.Name)
	}
	if isDir {
		return mkdirIn(dir, target)
	}
	if err := mkdirIn(dir, filepath.Dir(target)); err != nil {
		return err
	}
	// A folder where this file goes (left by an earlier broken install).
	if fi, err := os.Stat(target); err == nil && fi.IsDir() {
		if err := os.RemoveAll(target); err != nil {
			return err
		}
	}
	r, err := f.Open()
	if err != nil {
		return err
	}
	defer r.Close()
	tmp := target + ".new"
	w, err := os.Create(tmp)
	if err != nil {
		return err
	}
	if _, err := io.Copy(w, r); err != nil {
		w.Close()
		os.Remove(tmp)
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, target)
}

// mkdirIn creates p (inside dir) and its parents. A file standing where a
// folder belongs — what the broken 0.7.0 setup left — is replaced.
func mkdirIn(dir, p string) error {
	rel, err := filepath.Rel(dir, p)
	if err != nil || strings.HasPrefix(rel, "..") {
		return fmt.Errorf("outside the install folder: %s", p)
	}
	cur := dir
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	if rel == "." {
		return nil
	}
	for _, part := range strings.Split(rel, string(filepath.Separator)) {
		cur = filepath.Join(cur, part)
		fi, err := os.Stat(cur)
		switch {
		case err == nil && fi.IsDir():
			continue
		case err == nil:
			if err := os.Remove(cur); err != nil {
				return err
			}
		case !os.IsNotExist(err):
			return err
		}
		if err := os.Mkdir(cur, 0o755); err != nil && !os.IsExist(err) {
			return err
		}
	}
	return nil
}

func register(dir, exe string, size int64) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER, uninstKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	un := filepath.Join(dir, "uninstall.exe")
	for name, v := range map[string]string{
		"DisplayName":     appName,
		"DisplayVersion":  version,
		"Publisher":       "seweratian",
		"DisplayIcon":     exe,
		"InstallLocation": dir,
		"UninstallString": `"` + un + `"`,
		"URLInfoAbout":    "https://github.com/seweratian/mimox",
	} {
		if err := k.SetStringValue(name, v); err != nil {
			return err
		}
	}
	k.SetDWordValue("NoModify", 1)
	k.SetDWordValue("NoRepair", 1)
	return k.SetDWordValue("EstimatedSize", uint32(size/1024))
}

// ---------------------------------------------------------------- uninstall

func uninstall() error {
	dir := defaultDir()
	if self, err := os.Executable(); err == nil {
		dir = filepath.Dir(self)
	}
	if !hasArg("-confirmed") && !ask(tr("卸载 MimoX？\n\n你的配置和订阅会保留，以后重新安装还能用。",
		"Uninstall MimoX?\n\nYour profiles and settings are kept for a later reinstall.")) {
		return errCancelled
	}
	if err := waitClosed(dir); err != nil {
		return err
	}
	// Installed where only administrators may write (Program Files): the
	// removal runs again with administrator rights.
	if ok, _ := writable(dir); !ok && !hasArg("-confirmed") {
		if self, err := os.Executable(); err == nil {
			runElevated(self, "-uninstall -confirmed")
		}
		return nil
	}
	// The service (TUN / process proxy) is in Program Files and needs
	// administrator rights to remove: offer it, Windows asks for approval.
	svc := filepath.Join(os.Getenv("ProgramFiles"), appName, "mimox-svc.exe")
	if _, err := os.Stat(svc); err == nil && serviceInstalled() {
		if ask(tr("也卸载 MimoX 服务（TUN 和进程代理用的）吗？需要一次管理员授权。",
			"Also remove the MimoX service (used by TUN and the process proxy)? Needs administrator approval once.")) {
			runElevated(svc, "uninstall")
		}
	}
	os.Remove(filepath.Join(os.Getenv("APPDATA"), `Microsoft\Windows\Start Menu\Programs`, appName+".lnk"))
	os.Remove(filepath.Join(userDesktop(), appName+".lnk"))
	registry.DeleteKey(registry.CURRENT_USER, uninstKey)
	// This exe runs from the folder: a detached cmd removes it once we exit.
	c := exec.Command("cmd.exe", "/c", "ping -n 3 127.0.0.1 >nul & rmdir /s /q \""+dir+"\"")
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW | windows.DETACHED_PROCESS}
	_ = c.Start()
	msg(tr("MimoX 已卸载。", "MimoX has been uninstalled."), windows.MB_ICONINFORMATION)
	return nil
}

func serviceInstalled() bool {
	m, err := windows.OpenSCManager(nil, nil, windows.SC_MANAGER_CONNECT)
	if err != nil {
		return false
	}
	defer windows.CloseServiceHandle(m)
	name, _ := windows.UTF16PtrFromString(serviceName)
	s, err := windows.OpenService(m, name, windows.SERVICE_QUERY_STATUS)
	if err != nil {
		return false
	}
	windows.CloseServiceHandle(s)
	return true
}

// runElevated starts exe with "runas" (the UAC prompt) and waits for it.
// Returns its exit code, or -1 when it did not start (declined).
func runElevated(exe, args string) int {
	verb, _ := windows.UTF16PtrFromString("runas")
	file, _ := windows.UTF16PtrFromString(exe)
	params, _ := windows.UTF16PtrFromString(args)
	info := shellExecuteInfo{
		cbSize: uint32(unsafe.Sizeof(shellExecuteInfo{})),
		fMask:  0x40, // SEE_MASK_NOCLOSEPROCESS
		lpVerb: verb, lpFile: file, lpParameters: params, nShow: windows.SW_HIDE,
	}
	r, _, _ := procShellExecuteEx.Call(uintptr(unsafe.Pointer(&info)))
	if r == 0 || info.hProcess == 0 {
		return -1
	}
	windows.WaitForSingleObject(info.hProcess, windows.INFINITE)
	var code uint32
	windows.GetExitCodeProcess(info.hProcess, &code)
	windows.CloseHandle(info.hProcess)
	return int(code)
}

type shellExecuteInfo struct {
	cbSize         uint32
	fMask          uint32
	hwnd           windows.Handle
	lpVerb         *uint16
	lpFile         *uint16
	lpParameters   *uint16
	lpDirectory    *uint16
	nShow          int32
	hInstApp       windows.Handle
	lpIDList       uintptr
	lpClass        *uint16
	hkeyClass      windows.Handle
	dwHotKey       uint32
	hIconOrMonitor windows.Handle
	hProcess       windows.Handle
}

var procShellExecuteEx = windows.NewLazySystemDLL("shell32.dll").NewProc("ShellExecuteExW")

// ---------------------------------------------------------------- shared

// waitClosed asks the user to quit MimoX while it runs from dir (its files
// are in use); retry or cancel.
func waitClosed(dir string) error {
	for {
		running := runningFrom(dir)
		if len(running) == 0 {
			return nil
		}
		if !askRetry(tr("MimoX 正在运行。请先从托盘菜单「退出」MimoX，再点「重试」。",
			"MimoX is running. Quit it from the tray menu, then choose Retry.")) {
			return errCancelled
		}
	}
}

// runningFrom lists processes whose image is inside dir.
func runningFrom(dir string) []uint32 {
	snap, err := windows.CreateToolhelp32Snapshot(windows.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil
	}
	defer windows.CloseHandle(snap)
	prefix := strings.ToLower(filepath.Clean(dir)) + `\`
	self := uint32(os.Getpid())
	var out []uint32
	var e windows.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	for err := windows.Process32First(snap, &e); err == nil; err = windows.Process32Next(snap, &e) {
		if e.ProcessID == self || e.ProcessID == 0 {
			continue
		}
		h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, e.ProcessID)
		if err != nil {
			continue
		}
		buf := make([]uint16, windows.MAX_LONG_PATH)
		n := uint32(len(buf))
		if windows.QueryFullProcessImageName(h, 0, &buf[0], &n) == nil {
			if p := strings.ToLower(windows.UTF16ToString(buf[:n])); strings.HasPrefix(p, prefix) {
				out = append(out, e.ProcessID)
			}
		}
		windows.CloseHandle(h)
	}
	return out
}

// shortcut writes a .lnk through the shell's own COM object (PowerShell).
func shortcut(lnk, target, dir string) error {
	q := func(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }
	script := "$s=(New-Object -ComObject WScript.Shell).CreateShortcut(" + q(lnk) + ");" +
		"$s.TargetPath=" + q(target) + ";$s.WorkingDirectory=" + q(dir) + ";" +
		"$s.IconLocation=" + q(target+",0") + ";$s.Save()"
	c := exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script)
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
	if out, err := c.CombinedOutput(); err != nil {
		return fmt.Errorf("%v: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// userDesktop is the user's Desktop folder (it may have been moved).
func userDesktop() string {
	if p, err := windows.KnownFolderPath(windows.FOLDERID_Desktop, 0); err == nil {
		return p
	}
	return filepath.Join(os.Getenv("USERPROFILE"), "Desktop")
}

// Chinese when the user's UI language is Chinese, else English.
var zh = func() bool {
	r, _, _ := windows.NewLazySystemDLL("kernel32.dll").NewProc("GetUserDefaultUILanguage").Call()
	return r&0x3ff == 0x04 // LANG_CHINESE
}()

func tr(zhText, en string) string {
	if zh {
		return zhText
	}
	return en
}

func msg(text string, icon uint32) {
	t, _ := windows.UTF16PtrFromString(text)
	c, _ := windows.UTF16PtrFromString(appName)
	windows.MessageBox(0, t, c, icon|windows.MB_OK|windows.MB_SETFOREGROUND)
}

func ask(text string) bool {
	t, _ := windows.UTF16PtrFromString(text)
	c, _ := windows.UTF16PtrFromString(appName)
	r, _ := windows.MessageBox(0, t, c, windows.MB_YESNO|windows.MB_ICONQUESTION|windows.MB_SETFOREGROUND)
	return r == 6 // IDYES
}

func askRetry(text string) bool {
	t, _ := windows.UTF16PtrFromString(text)
	c, _ := windows.UTF16PtrFromString(appName)
	r, _ := windows.MessageBox(0, t, c, windows.MB_RETRYCANCEL|windows.MB_ICONWARNING|windows.MB_SETFOREGROUND)
	return r == 4 // IDRETRY
}
