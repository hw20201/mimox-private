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
	"sort"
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
	dir = installRoot(dir)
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
	if err := writeManifest(dir, zr); err != nil {
		return fmt.Errorf("install list: %w", err)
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
		if err := os.Remove(target); err != nil {
			return err
		}
	}
	r, err := f.Open()
	if err != nil {
		return err
	}
	defer r.Close()
	w, err := os.CreateTemp(filepath.Dir(target), ".mimox-extract-")
	if err != nil {
		return err
	}
	tmp := w.Name()
	defer os.Remove(tmp)
	if _, err := io.Copy(w, r); err != nil {
		w.Close()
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
			// The broken installer left zero-byte directory markers. A
			// nonempty file may belong to the user; leave it intact.
			if !fi.Mode().IsRegular() || fi.Size() != 0 {
				return fmt.Errorf("install directory conflicts with an existing file: %s", cur)
			}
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
	if err := k.SetDWordValue("EstimatedSize", uint32(size/1024)); err != nil {
		return err
	}
	if err := registerURLScheme("mimox", "URL:MimoX Protocol", exe); err != nil {
		return err
	}
	backupExistingClashHandler(k)
	return registerURLScheme("clash", "URL:Clash Protocol", exe)
}

type savedScheme struct {
	Desc string
	Icon string
	Cmd  string
}

func isMimoXCommand(cmd string) bool {
	cmd = strings.TrimSpace(cmd)
	if cmd == "" {
		return false
	}
	var bin string
	if strings.HasPrefix(cmd, `"`) {
		if end := strings.Index(cmd[1:], `"`); end >= 0 {
			bin = cmd[1 : 1+end]
		}
	} else if fields := strings.Fields(cmd); len(fields) > 0 {
		bin = fields[0]
	}
	return strings.EqualFold(filepath.Base(filepath.Clean(bin)), "mimox.exe")
}

func readURLScheme(scheme string) (savedScheme, bool) {
	base := `Software\Classes\` + scheme
	cmdKey, err := registry.OpenKey(registry.CURRENT_USER, base+`\shell\open\command`, registry.QUERY_VALUE)
	if err != nil {
		return savedScheme{}, false
	}
	cmd, _, err := cmdKey.GetStringValue("")
	cmdKey.Close()
	if err != nil || strings.TrimSpace(cmd) == "" {
		return savedScheme{}, false
	}
	out := savedScheme{Cmd: cmd}
	if k, err := registry.OpenKey(registry.CURRENT_USER, base, registry.QUERY_VALUE); err == nil {
		out.Desc, _, _ = k.GetStringValue("")
		k.Close()
	}
	if k, err := registry.OpenKey(registry.CURRENT_USER, base+`\DefaultIcon`, registry.QUERY_VALUE); err == nil {
		out.Icon, _, _ = k.GetStringValue("")
		k.Close()
	}
	return out, true
}

// backupExistingClashHandler saves another client's HKCU clash:// handler in
// our Uninstall key before we take it over, so uninstalling MimoX can restore it.
func backupExistingClashHandler(uninst registry.Key) {
	if prev, _, err := uninst.GetStringValue("PrevClashCommand"); err == nil && strings.TrimSpace(prev) != "" {
		return // already saved an earlier non-MimoX handler
	}
	cur, ok := readURLScheme("clash")
	if !ok || isMimoXCommand(cur.Cmd) {
		return
	}
	_ = uninst.SetStringValue("PrevClashCommand", cur.Cmd)
	if cur.Desc != "" {
		_ = uninst.SetStringValue("PrevClashDesc", cur.Desc)
	}
	if cur.Icon != "" {
		_ = uninst.SetStringValue("PrevClashIcon", cur.Icon)
	}
}

func loadSavedClashHandler() (savedScheme, bool) {
	k, err := registry.OpenKey(registry.CURRENT_USER, uninstKey, registry.QUERY_VALUE)
	if err != nil {
		return savedScheme{}, false
	}
	defer k.Close()
	cmd, _, err := k.GetStringValue("PrevClashCommand")
	if err != nil || strings.TrimSpace(cmd) == "" {
		return savedScheme{}, false
	}
	desc, _, _ := k.GetStringValue("PrevClashDesc")
	icon, _, _ := k.GetStringValue("PrevClashIcon")
	return savedScheme{Desc: desc, Icon: icon, Cmd: cmd}, true
}

func restoreURLScheme(scheme string, s savedScheme) error {
	base := `Software\Classes\` + scheme
	k, _, err := registry.CreateKey(registry.CURRENT_USER, base, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	if s.Desc != "" {
		_ = k.SetStringValue("", s.Desc)
	}
	_ = k.SetStringValue("URL Protocol", "")
	if s.Icon != "" {
		if ik, _, err := registry.CreateKey(registry.CURRENT_USER, base+`\DefaultIcon`, registry.SET_VALUE); err == nil {
			_ = ik.SetStringValue("", s.Icon)
			ik.Close()
		}
	} else {
		_ = registry.DeleteKey(registry.CURRENT_USER, base+`\DefaultIcon`)
	}
	ck, _, err := registry.CreateKey(registry.CURRENT_USER, base+`\shell\open\command`, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer ck.Close()
	return ck.SetStringValue("", s.Cmd)
}

func urlSchemeCommand(exe string) string {
	return `"` + exe + `" "%1"`
}

func commandOwnedByExe(cmd, exe string) bool {
	cmd = strings.TrimSpace(cmd)
	if cmd == "" || exe == "" {
		return false
	}
	if strings.EqualFold(cmd, urlSchemeCommand(exe)) {
		return true
	}
	// Match quoted or unquoted path prefix (case-insensitive on Windows).
	target := strings.ToLower(filepath.Clean(exe))
	if strings.HasPrefix(cmd, `"`) {
		if end := strings.Index(cmd[1:], `"`); end >= 0 {
			return strings.ToLower(filepath.Clean(cmd[1:1+end])) == target
		}
	}
	fields := strings.Fields(cmd)
	return len(fields) > 0 && strings.ToLower(filepath.Clean(fields[0])) == target
}

func registerURLScheme(scheme, desc, exe string) error {
	base := `Software\Classes\` + scheme
	k, _, err := registry.CreateKey(registry.CURRENT_USER, base, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	if err := k.SetStringValue("", desc); err != nil {
		return err
	}
	if err := k.SetStringValue("URL Protocol", ""); err != nil {
		return err
	}
	iconKey, _, err := registry.CreateKey(registry.CURRENT_USER, base+`\DefaultIcon`, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer iconKey.Close()
	if err := iconKey.SetStringValue("", `"`+exe+`",0`); err != nil {
		return err
	}
	cmdKey, _, err := registry.CreateKey(registry.CURRENT_USER, base+`\shell\open\command`, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer cmdKey.Close()
	return cmdKey.SetStringValue("", urlSchemeCommand(exe))
}

func unregisterURLScheme(scheme, exe string, force bool, restore *savedScheme) {
	base := `Software\Classes\` + scheme
	if !force {
		cmdKey, err := registry.OpenKey(registry.CURRENT_USER, base+`\shell\open\command`, registry.QUERY_VALUE)
		if err != nil {
			return
		}
		cmd, _, err := cmdKey.GetStringValue("")
		cmdKey.Close()
		if err != nil || !commandOwnedByExe(cmd, exe) {
			return
		}
	}
	if restore != nil && strings.TrimSpace(restore.Cmd) != "" {
		if err := restoreURLScheme(scheme, *restore); err == nil {
			return
		}
	}
	for _, sub := range []string{
		base + `\shell\open\command`,
		base + `\shell\open`,
		base + `\shell`,
		base + `\DefaultIcon`,
		base,
	} {
		_ = registry.DeleteKey(registry.CURRENT_USER, sub)
	}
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
	files, ok := installedFiles(dir)
	if ok {
		self, err := os.Executable()
		if err != nil {
			return err
		}
		selfListed, err := removeInstalledFiles(dir, files, filepath.Base(self))
		if err != nil {
			return err
		}
		if selfListed {
			if err := scheduleSelfRemoval(self); err != nil {
				return err
			}
		}
	}
	os.Remove(filepath.Join(os.Getenv("APPDATA"), `Microsoft\Windows\Start Menu\Programs`, appName+".lnk"))
	os.Remove(filepath.Join(userDesktop(), appName+".lnk"))
	var prevClash *savedScheme
	if s, ok := loadSavedClashHandler(); ok {
		prevClash = &s
	}
	registry.DeleteKey(registry.CURRENT_USER, uninstKey)
	exe := filepath.Join(dir, "mimox.exe")
	unregisterURLScheme("mimox", exe, true, nil)
	unregisterURLScheme("clash", exe, false, prevClash)
	if !ok {
		msg(fmt.Sprintf(tr("MimoX 已从系统中移除，但这个文件夹里的文件没有删除（找不到安装清单），请自己检查后删除：\n%s",
			"MimoX was unregistered, but its files were not deleted (no install list). Check and delete them yourself:\n%s"), dir), windows.MB_ICONWARNING)
		return nil
	}
	msg(tr("MimoX 已卸载。", "MimoX has been uninstalled."), windows.MB_ICONINFORMATION)
	return nil
}

// manifestName lists, one per line, the files the installer put into the
// install folder (relative paths); uninstalling removes exactly those.
const manifestName = ".mimox-files"

// legacyFiles: what a MimoX install contained before the list existed.
var legacyFiles = []string{
	"mimox.exe", "mimox-core.exe", "mimox-svc.exe", "xray.exe", "uninstall.exe", "native_assets.json",
	"flutter_windows.dll", "sqlite3.dll", "cnativeapi.dll", "dartjni.dll",
	"dynamic_color_plugin.dll", "file_selector_windows_plugin.dll",
}

// installedFiles returns the files to remove (relative to dir), or false
// when it is not safe to say which they are.
func installedFiles(dir string) ([]string, bool) {
	if b, err := os.ReadFile(filepath.Join(dir, manifestName)); err == nil {
		b = bytes.TrimPrefix(b, []byte{0xEF, 0xBB, 0xBF})
		var out []string
		for _, l := range strings.Split(strings.ReplaceAll(string(b), "\r", ""), "\n") {
			if l = strings.TrimSpace(strings.TrimPrefix(l, "\uFEFF")); l != "" && safeRel(l) {
				out = append(out, l)
			}
		}
		return append(out, manifestName), true
	}
	if !strings.EqualFold(filepath.Base(dir), appName) {
		return nil, false
	}
	// No manifest can identify the owner of arbitrary data files or DLLs.
	return append([]string(nil), legacyFiles...), true
}

func safeRel(p string) bool {
	return p != "." && filepath.IsLocal(p) && !strings.ContainsAny(p, ":*?")
}

// Remove only named files inside the install root. os.Root also keeps
// ancestor junctions from redirecting deletion outside the installation.
func removeInstalledFiles(dir string, files []string, selfName string) (bool, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return false, err
	}
	defer root.Close()
	dirs := map[string]bool{}
	selfListed := false
	for _, f := range files {
		f = filepath.Clean(f)
		if !safeRel(f) {
			return false, fmt.Errorf("invalid install list entry: %q", f)
		}
		if strings.EqualFold(f, selfName) {
			selfListed = true
			continue
		}
		if f == manifestName {
			continue // keep the manifest available for retry until the end
		}
		if err := root.Remove(f); err != nil && !errors.Is(err, os.ErrNotExist) {
			return false, err
		}
		for d := filepath.Dir(f); d != "."; d = filepath.Dir(d) {
			dirs[d] = true
		}
	}
	var ds []string
	for d := range dirs {
		ds = append(ds, d)
	}
	sort.Slice(ds, func(i, j int) bool { return len(ds[i]) > len(ds[j]) })
	for _, d := range ds {
		root.Remove(d) // only empty directories can be removed
	}
	return selfListed, nil
}

// Windows keeps the running uninstaller locked until the process exits.
// Pass its Unicode path as data; this helper never recursively removes a folder.
func scheduleSelfRemoval(self string) error {
	const cleanup = `$p = Get-Process -Id ([int]$env:MIMOX_EXIT_PID) -ErrorAction SilentlyContinue; if ($p) { $p.WaitForExit() }; $dir = [IO.Path]::GetDirectoryName($env:MIMOX_UNINSTALL_EXE); for ($i = 0; $i -lt 30; $i++) { try { if ([IO.File]::Exists($env:MIMOX_UNINSTALL_EXE)) { [IO.File]::Delete($env:MIMOX_UNINSTALL_EXE) }; break } catch { Start-Sleep -Milliseconds 100 } }; $m = [IO.Path]::Combine($dir, '.mimox-files'); if ([IO.File]::Exists($m)) { try { [IO.File]::Delete($m) } catch {} }; try { [IO.Directory]::Delete($dir) } catch [IO.IOException] {}`
	c := exec.Command(filepath.Join(os.Getenv("SystemRoot"), `System32\WindowsPowerShell\v1.0\powershell.exe`), "-NoProfile", "-NonInteractive", "-Command", cleanup)
	c.Dir = os.TempDir()
	c.Env = append(os.Environ(), fmt.Sprintf("MIMOX_EXIT_PID=%d", os.Getpid()), "MIMOX_UNINSTALL_EXE="+self)
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}
	if err := c.Start(); err != nil {
		return err
	}
	return c.Process.Release()
}

// installRoot: the folder MimoX goes into. Always one named MimoX: a typed
// "D:\" or "D:\Apps" becomes "D:\MimoX" / "D:\Apps\MimoX", so the install
// never mixes into (and an uninstall never touches) a folder of other things.
func installRoot(dir string) string {
	dir = filepath.Clean(strings.TrimSpace(dir))
	if !strings.EqualFold(filepath.Base(dir), appName) {
		dir = filepath.Join(dir, appName)
	}
	return dir
}

// writeManifest records the payload's files (with those of an earlier
// install still listed, so a later uninstall removes them too).
func writeManifest(dir string, zr *zip.Reader) error {
	seen := map[string]bool{}
	var lines []string
	add := func(p string) {
		k := strings.ToLower(p)
		if p != "" && !seen[k] {
			seen[k] = true
			lines = append(lines, p)
		}
	}
	if b, err := os.ReadFile(filepath.Join(dir, manifestName)); err == nil {
		b = bytes.TrimPrefix(b, []byte{0xEF, 0xBB, 0xBF})
		for _, l := range strings.Split(strings.ReplaceAll(string(b), "\r", ""), "\n") {
			l = strings.TrimSpace(strings.TrimPrefix(l, "\uFEFF"))
			if safeRel(l) {
				add(l)
			}
		}
	}
	for _, f := range zr.File {
		name := strings.ReplaceAll(f.Name, `\`, "/")
		if strings.HasSuffix(name, "/") {
			continue
		}
		add(filepath.FromSlash(name))
	}
	return os.WriteFile(filepath.Join(dir, manifestName), []byte(strings.Join(lines, "\r\n")+"\r\n"), 0o644)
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
