package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

// appInfo is one installed program or game for the app picker (Geek
// Uninstaller-like): a rule for it matches every program in its folder.
type appInfo struct {
	Name      string `json:"name"`
	Publisher string `json:"publisher,omitempty"`
	Dir       string `json:"dir"`
	Exe       string `json:"exe,omitempty"`
	Icon      string `json:"icon,omitempty"` // base64 PNG
	Game      bool   `json:"game,omitempty"`
	Source    string `json:"source"` // installed / steam / epic
}

// cmdApps prints the installed programs and games as JSON: the Uninstall
// keys (machine, 32-bit, user), Steam libraries and Epic manifests, one
// entry per folder.
func cmdApps() error {
	var out []appInfo
	seen := map[string]int{}
	add := func(a appInfo) {
		a.Dir = filepath.Clean(strings.Trim(strings.TrimSpace(a.Dir), `"`))
		if a.Name == "" || a.Dir == "." || len(a.Dir) <= 3 || underWindows(a.Dir) ||
			strings.Contains(strings.ToLower(a.Dir), `\package cache\`) || !isDir(a.Dir) {
			return
		}
		key := strings.ToLower(a.Dir)
		if i, ok := seen[key]; ok {
			// A game library's entry wins over the generic Uninstall one.
			if a.Game && !out[i].Game {
				out[i].Game, out[i].Source = true, a.Source
			}
			if out[i].Exe == "" {
				out[i].Exe = a.Exe
			}
			return
		}
		seen[key] = len(out)
		out = append(out, a)
	}
	for _, g := range steamGames() {
		add(g)
	}
	for _, g := range epicGames() {
		add(g)
	}
	for _, a := range uninstallEntries() {
		add(a)
	}
	// Exe guess and icon per entry, a few at a time (disk-bound).
	var wg sync.WaitGroup
	sem := make(chan struct{}, 8)
	for i := range out {
		wg.Add(1)
		sem <- struct{}{}
		go func(a *appInfo) {
			defer wg.Done()
			defer func() { <-sem }()
			if a.Exe == "" || !isFile(a.Exe) {
				a.Exe = mainExe(a.Dir)
			}
			if a.Exe != "" {
				a.Icon = iconPNG(a.Exe, 0, 48)
			}
		}(&out[i])
	}
	wg.Wait()
	sort.Slice(out, func(i, j int) bool { return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name) })
	if out == nil {
		out = []appInfo{}
	}
	b, _ := json.Marshal(out)
	fmt.Println(string(b))
	return nil
}

func isDir(p string) bool  { st, err := os.Stat(p); return err == nil && st.IsDir() }
func isFile(p string) bool { st, err := os.Stat(p); return err == nil && !st.IsDir() }

func underWindows(p string) bool {
	root := os.Getenv("SystemRoot")
	if root == "" {
		root = `C:\Windows`
	}
	return strings.HasPrefix(strings.ToLower(p)+`\`, strings.ToLower(root)+`\`)
}

var skipNames = regexp.MustCompile(`(?i)redistributable|runtime|update for|security update|hotfix|\bsdk\b|language pack`)

func uninstallEntries() []appInfo {
	var out []appInfo
	roots := []struct {
		k    registry.Key
		path string
	}{
		{registry.LOCAL_MACHINE, `SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall`},
		{registry.LOCAL_MACHINE, `SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall`},
		{registry.CURRENT_USER, `SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall`},
	}
	for _, r := range roots {
		k, err := registry.OpenKey(r.k, r.path, registry.READ)
		if err != nil {
			continue
		}
		names, _ := k.ReadSubKeyNames(-1)
		k.Close()
		for _, n := range names {
			sk, err := registry.OpenKey(r.k, r.path+`\`+n, registry.QUERY_VALUE)
			if err != nil {
				continue
			}
			str := func(v string) string { s, _, _ := sk.GetStringValue(v); return strings.TrimSpace(s) }
			num := func(v string) uint64 { x, _, _ := sk.GetIntegerValue(v); return x }
			name := str("DisplayName")
			if name == "" || num("SystemComponent") == 1 || str("ParentKeyName") != "" ||
				str("ReleaseType") != "" || skipNames.MatchString(name) {
				sk.Close()
				continue
			}
			icon, _ := splitIcon(str("DisplayIcon"))
			dir := str("InstallLocation")
			if dir == "" && strings.EqualFold(filepath.Ext(icon), ".exe") {
				dir = filepath.Dir(icon)
			}
			pub := str("Publisher")
			exe := ""
			if strings.EqualFold(filepath.Ext(icon), ".exe") && !helperExe.MatchString(filepath.Base(icon)) {
				exe = icon
			}
			low := strings.ToLower(dir)
			out = append(out, appInfo{
				Name: name, Publisher: pub, Dir: dir, Exe: exe, Source: "installed",
				Game: strings.Contains(low, `\steamapps\common\`) || strings.EqualFold(pub, "GOG.com") ||
					strings.Contains(low, `\gog games\`) || strings.Contains(low, `\epic games\`),
			})
			sk.Close()
		}
	}
	return out
}

// splitIcon: `"C:\x\app.exe",0` → (C:\x\app.exe, 0).
func splitIcon(s string) (string, int) {
	s = strings.TrimSpace(s)
	idx := 0
	if i := strings.LastIndex(s, ","); i > 0 {
		if n, err := strconv.Atoi(strings.TrimSpace(s[i+1:])); err == nil {
			idx, s = n, s[:i]
		}
	}
	return strings.Trim(strings.TrimSpace(s), `"`), idx
}

var (
	vdfPath     = regexp.MustCompile(`"path"\s+"([^"]+)"`)
	acfName     = regexp.MustCompile(`"name"\s+"([^"]+)"`)
	acfDir      = regexp.MustCompile(`"installdir"\s+"([^"]+)"`)
	helperExe   = regexp.MustCompile(`(?i)^(unins|uninst|setup|install|update|crash|report|helper|redist|vc_|dxsetup|dotnet|ue4prereq|launcherprereq)`)
	steamSkipID = regexp.MustCompile(`(?i)steamworks common redistributables|proton|steam linux runtime`)
)

func steamGames() []appInfo {
	k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Valve\Steam`, registry.QUERY_VALUE)
	if err != nil {
		return nil
	}
	root, _, _ := k.GetStringValue("SteamPath")
	k.Close()
	if root == "" {
		return nil
	}
	libs := []string{filepath.Clean(root)}
	if b, err := os.ReadFile(filepath.Join(root, "steamapps", "libraryfolders.vdf")); err == nil {
		for _, m := range vdfPath.FindAllSubmatch(b, -1) {
			libs = append(libs, filepath.Clean(strings.ReplaceAll(string(m[1]), `\\`, `\`)))
		}
	}
	var out []appInfo
	done := map[string]bool{}
	for _, lib := range libs {
		if done[strings.ToLower(lib)] {
			continue
		}
		done[strings.ToLower(lib)] = true
		steamapps := filepath.Join(lib, "steamapps")
		entries, _ := os.ReadDir(steamapps)
		for _, e := range entries {
			name := e.Name()
			if e.IsDir() || !strings.HasPrefix(strings.ToLower(name), "appmanifest_") || !strings.HasSuffix(strings.ToLower(name), ".acf") {
				continue
			}
			b, err := os.ReadFile(filepath.Join(steamapps, name))
			if err != nil {
				continue
			}
			n, d := acfName.FindSubmatch(b), acfDir.FindSubmatch(b)
			if n == nil || d == nil || steamSkipID.Match(n[1]) {
				continue
			}
			out = append(out, appInfo{
				Name: string(n[1]), Publisher: "Steam", Game: true, Source: "steam",
				Dir: filepath.Join(lib, "steamapps", "common", string(d[1])),
			})
		}
	}
	return out
}

func epicGames() []appInfo {
	pd := os.Getenv("ProgramData")
	if pd == "" {
		pd = `C:\ProgramData`
	}
	files, _ := filepath.Glob(filepath.Join(pd, "Epic", "EpicGamesLauncher", "Data", "Manifests", "*.item"))
	var out []appInfo
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			continue
		}
		var m struct{ DisplayName, InstallLocation, LaunchExecutable string }
		if json.Unmarshal(b, &m) != nil || m.DisplayName == "" {
			continue
		}
		a := appInfo{Name: m.DisplayName, Publisher: "Epic Games", Dir: m.InstallLocation, Game: true, Source: "epic"}
		if m.LaunchExecutable != "" {
			a.Exe = filepath.Join(m.InstallLocation, m.LaunchExecutable)
		}
		out = append(out, a)
	}
	return out
}

// mainExe guesses a folder's main program (for its icon): the largest exe
// at the top, else one level down, leaving out installers and helpers.
func mainExe(dir string) string {
	pick := func(dirs []string) string {
		best, size := "", int64(-1)
		for _, d := range dirs {
			entries, err := os.ReadDir(d)
			if err != nil {
				continue
			}
			for _, e := range entries {
				if e.IsDir() || !strings.EqualFold(filepath.Ext(e.Name()), ".exe") || helperExe.MatchString(e.Name()) {
					continue
				}
				if info, err := e.Info(); err == nil && info.Size() > size {
					best, size = filepath.Join(d, e.Name()), info.Size()
				}
			}
		}
		return best
	}
	if best := pick([]string{dir}); best != "" {
		return best
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return ""
	}
	var subs []string
	for _, e := range entries {
		if e.IsDir() {
			subs = append(subs, filepath.Join(dir, e.Name()))
		}
	}
	return pick(subs)
}

// ---- icons: the exe's own icon as a PNG (GDI), for the picker lists

var (
	user32                  = windows.NewLazySystemDLL("user32.dll")
	gdi32                   = windows.NewLazySystemDLL("gdi32.dll")
	procPrivateExtractIcons = user32.NewProc("PrivateExtractIconsW")
	procGetIconInfo         = user32.NewProc("GetIconInfo")
	procDestroyIcon         = user32.NewProc("DestroyIcon")
	procGetDC               = user32.NewProc("GetDC")
	procReleaseDC           = user32.NewProc("ReleaseDC")
	procGetDIBits           = gdi32.NewProc("GetDIBits")
	procDeleteObject        = gdi32.NewProc("DeleteObject")
)

type iconInfo struct {
	fIcon              int32
	xHotspot, yHotspot uint32
	hbmMask, hbmColor  windows.Handle
}

type bitmapInfo struct {
	Size                         uint32
	Width, Height                int32
	Planes, BitCount             uint16
	Compression, SizeImage       uint32
	XPelsPerMeter, YPelsPerMeter int32
	ClrUsed, ClrImportant        uint32
	Colors                       [256]uint32 // room for a palette, unused at 32 bpp
}

func iconPNG(path string, index, size int) string {
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return ""
	}
	var hicon windows.Handle
	var id uint32
	n, _, _ := procPrivateExtractIcons.Call(uintptr(unsafe.Pointer(p)), uintptr(index), uintptr(size), uintptr(size),
		uintptr(unsafe.Pointer(&hicon)), uintptr(unsafe.Pointer(&id)), 1, 0)
	if n == 0 || n == 0xFFFFFFFF || hicon == 0 {
		return ""
	}
	defer procDestroyIcon.Call(uintptr(hicon))
	var ii iconInfo
	if r, _, _ := procGetIconInfo.Call(uintptr(hicon), uintptr(unsafe.Pointer(&ii))); r == 0 {
		return ""
	}
	if ii.hbmMask != 0 {
		defer procDeleteObject.Call(uintptr(ii.hbmMask))
	}
	if ii.hbmColor == 0 {
		return ""
	}
	defer procDeleteObject.Call(uintptr(ii.hbmColor))
	dc, _, _ := procGetDC.Call(0)
	defer procReleaseDC.Call(0, dc)
	read := func(bm windows.Handle) []byte {
		bi := bitmapInfo{Size: 40, Width: int32(size), Height: -int32(size), Planes: 1, BitCount: 32}
		buf := make([]byte, size*size*4)
		r, _, _ := procGetDIBits.Call(dc, uintptr(bm), 0, uintptr(size), uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&bi)), 0)
		if r == 0 {
			return nil
		}
		return buf
	}
	px := read(ii.hbmColor)
	if px == nil {
		return ""
	}
	hasAlpha := false
	for i := 3; i < len(px); i += 4 {
		if px[i] != 0 {
			hasAlpha = true
			break
		}
	}
	var mask []byte
	if !hasAlpha && ii.hbmMask != 0 {
		mask = read(ii.hbmMask)
	}
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	for y := 0; y < size; y++ {
		for x := 0; x < size; x++ {
			i := (y*size + x) * 4
			a := px[i+3]
			if !hasAlpha {
				a = 255
				if mask != nil && mask[i] != 0 { // white in the AND mask: transparent
					a = 0
				}
			}
			img.SetNRGBA(x, y, color.NRGBA{R: px[i+2], G: px[i+1], B: px[i], A: a})
		}
	}
	var b bytes.Buffer
	if png.Encode(&b, img) != nil {
		return ""
	}
	return base64.StdEncoding.EncodeToString(b.Bytes())
}
