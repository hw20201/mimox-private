package main

// The install wizard: one window, plain Win32 controls (visual styles and
// per-monitor DPI from setup.manifest), three pages:
//
//	choose  — where to install (default per user on C:, 浏览… to change),
//	          the space it needs, a desktop shortcut or not
//	working — a progress bar (or a moving one while an elevated copy installs)
//	done    — where it went, open MimoX now or not

import (
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	user32   = windows.NewLazySystemDLL("user32.dll")
	gdi32    = windows.NewLazySystemDLL("gdi32.dll")
	comctl32 = windows.NewLazySystemDLL("comctl32.dll")
	shell32  = windows.NewLazySystemDLL("shell32.dll")
	ole32    = windows.NewLazySystemDLL("ole32.dll")

	pRegisterClassEx     = user32.NewProc("RegisterClassExW")
	pCreateWindowEx      = user32.NewProc("CreateWindowExW")
	pDefWindowProc       = user32.NewProc("DefWindowProcW")
	pGetMessage          = user32.NewProc("GetMessageW")
	pIsDialogMessage     = user32.NewProc("IsDialogMessageW")
	pTranslateMessage    = user32.NewProc("TranslateMessage")
	pDispatchMessage     = user32.NewProc("DispatchMessageW")
	pPostQuitMessage     = user32.NewProc("PostQuitMessage")
	pSendMessage         = user32.NewProc("SendMessageW")
	pPostMessage         = user32.NewProc("PostMessageW")
	pShowWindow          = user32.NewProc("ShowWindow")
	pDestroyWindow       = user32.NewProc("DestroyWindow")
	pSetWindowText       = user32.NewProc("SetWindowTextW")
	pGetWindowText       = user32.NewProc("GetWindowTextW")
	pEnableWindow        = user32.NewProc("EnableWindow")
	pLoadImage           = user32.NewProc("LoadImageW")
	pLoadCursor          = user32.NewProc("LoadCursorW")
	pGetDpiForSystem     = user32.NewProc("GetDpiForSystem")
	pAdjustWindowRectDpi = user32.NewProc("AdjustWindowRectExForDpi")
	pGetSystemMetrics    = user32.NewProc("GetSystemMetrics")
	pSetFocus            = user32.NewProc("SetFocus")
	pMoveWindow          = user32.NewProc("MoveWindow")
	pCreateFont          = gdi32.NewProc("CreateFontW")
	pGetStockObject      = gdi32.NewProc("GetStockObject")
	pSetBkMode           = gdi32.NewProc("SetBkMode")
	pSetTextColor        = gdi32.NewProc("SetTextColor")
	pInitCommonControls  = comctl32.NewProc("InitCommonControlsEx")
	pSHBrowseForFolder   = shell32.NewProc("SHBrowseForFolderW")
	pSHGetPathFromIDList = shell32.NewProc("SHGetPathFromIDListW")
	pCoInitializeEx      = ole32.NewProc("CoInitializeEx")
	pCoTaskMemFree       = ole32.NewProc("CoTaskMemFree")
)

const (
	wmDestroy        = 0x0002
	wmClose          = 0x0010
	wmSetFont        = 0x0030
	wmCommand        = 0x0111
	wmCtlColorStatic = 0x0138
	wmApp            = 0x8000
	wmProgress       = wmApp + 1
	wmFinished       = wmApp + 2

	bmGetCheck   = 0x00F0
	bmSetCheck   = 0x00F1
	pbmSetRange  = 0x0406
	pbmSetPos    = 0x0402
	pbmSetMarq   = 0x040A
	stmSetImage  = 0x0172
	pbsMarquee   = 0x08
	ssIcon       = 0x03
	ssEtchedHorz = 0x10
	ssRealSize   = 0x0800

	wsChild       = 0x40000000
	wsVisible     = 0x10000000
	wsTabStop     = 0x00010000
	wsCaption     = 0x00C00000
	wsSysMenu     = 0x00080000
	wsMinimizeBox = 0x00020000
	wsExClient    = 0x00000200
	esAutoHScroll = 0x0080
	bsDefPush     = 0x0001
	bsAutoCheck   = 0x0003
)

// Control ids.
const (
	idIcon = 100 + iota
	idTitle
	idSub
	idDirLabel
	idDir
	idBrowse
	idHint
	idDesktop
	idStatus
	idBar
	idBarMarquee
	idDone
	idLaunch
	idSep
	idPrimary
	idCancel
)

type wizard struct {
	hwnd     uintptr
	dpi      uint32
	ctl      map[int]uintptr
	fonts    struct{ body, bold, title uintptr }
	page     int // 0 choose, 1 working, 2 done
	dir      string
	err      error
	elevated bool
}

var wz *wizard

func (w *wizard) px(v int) int32 { return int32(v * int(w.dpi) / 96) }

func runWizard() error {
	runtime.LockOSThread()
	pCoInitializeEx.Call(0, 2)                                // apartment threaded (folder picker)
	icc := struct{ size, classes uint32 }{8, 0x0020 | 0x4000} // progress, standard
	pInitCommonControls.Call(uintptr(unsafe.Pointer(&icc)))

	w := &wizard{ctl: map[int]uintptr{}, dir: defaultDir()}
	wz = w
	w.dpi = 96
	if pGetDpiForSystem.Find() == nil {
		if d, _, _ := pGetDpiForSystem.Call(); d > 0 {
			w.dpi = uint32(d)
		}
	}
	face, _ := windows.UTF16PtrFromString("Microsoft YaHei UI")
	font := func(pt, weight int) uintptr {
		h, _, _ := pCreateFont.Call(uintptr(int32(-pt*int(w.dpi)/72)), 0, 0, 0, uintptr(weight), 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(face)))
		return h
	}
	w.fonts.body, w.fonts.bold, w.fonts.title = font(9, 400), font(9, 700), font(15, 700)

	inst, _, _ := windows.NewLazySystemDLL("kernel32.dll").NewProc("GetModuleHandleW").Call(0)
	cls, _ := windows.UTF16PtrFromString("MimoXSetup")
	cursor, _, _ := pLoadCursor.Call(0, 32512) // IDC_ARROW
	bigIcon, _, _ := pLoadImage.Call(inst, 1, 1, uintptr(w.px(32)), uintptr(w.px(32)), 0)
	smallIcon, _, _ := pLoadImage.Call(inst, 1, 1, uintptr(w.px(16)), uintptr(w.px(16)), 0)
	wc := struct {
		size, style                  uint32
		proc                         uintptr
		clsExtra, wndExtra           int32
		inst, icon, cursor, bg, menu uintptr
		className                    *uint16
		smIcon                       uintptr
	}{
		proc: syscall.NewCallback(wndProc), inst: inst, icon: bigIcon, cursor: cursor,
		bg: 5 + 1, className: cls, smIcon: smallIcon, // COLOR_WINDOW + 1
	}
	wc.size = uint32(unsafe.Sizeof(wc))
	pRegisterClassEx.Call(uintptr(unsafe.Pointer(&wc)))

	style := uintptr(wsCaption | wsSysMenu | wsMinimizeBox)
	rc := struct{ l, t, r, b int32 }{0, 0, w.px(560), w.px(400)}
	if pAdjustWindowRectDpi.Find() == nil {
		pAdjustWindowRectDpi.Call(uintptr(unsafe.Pointer(&rc)), style, 0, 0, uintptr(w.dpi))
	}
	ww, wh := rc.r-rc.l, rc.b-rc.t
	sw, _, _ := pGetSystemMetrics.Call(0)
	sh, _, _ := pGetSystemMetrics.Call(1)
	title, _ := windows.UTF16PtrFromString(fmt.Sprintf(tr("MimoX %s 安装", "MimoX %s Setup"), version))
	x, y, ex := int((int32(sw)-ww)/2), int((int32(sh)-wh)/2), uintptr(0)
	if previewHook != nil {
		// Off screen, out of the taskbar, never activated.
		x, y, ex = -32000, -32000, 0x80|0x08000000 // TOOLWINDOW | NOACTIVATE
	}
	w.hwnd, _, _ = pCreateWindowEx.Call(ex, uintptr(unsafe.Pointer(cls)), uintptr(unsafe.Pointer(title)), style,
		uintptr(x), uintptr(y), uintptr(ww), uintptr(wh), 0, 0, inst, 0)
	if w.hwnd == 0 {
		return fmt.Errorf("cannot create the window")
	}
	w.build(inst)
	w.show(0)
	if previewHook != nil {
		pShowWindow.Call(w.hwnd, 4) // SW_SHOWNOACTIVATE
		previewHook(w)
		return nil
	}
	pShowWindow.Call(w.hwnd, 1)

	var m struct {
		hwnd           uintptr
		msg            uint32
		wParam, lParam uintptr
		time           uint32
		x, y           int32
		private        uint32
	}
	for {
		r, _, _ := pGetMessage.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0)
		if int32(r) <= 0 {
			break
		}
		if d, _, _ := pIsDialogMessage.Call(w.hwnd, uintptr(unsafe.Pointer(&m))); d != 0 {
			continue
		}
		pTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
		pDispatchMessage.Call(uintptr(unsafe.Pointer(&m)))
	}
	return nil
}

func (w *wizard) add(id int, class, text string, style, exStyle uint32, x, y, cx, cy int, font uintptr) uintptr {
	c, _ := windows.UTF16PtrFromString(class)
	t, _ := windows.UTF16PtrFromString(text)
	h, _, _ := pCreateWindowEx.Call(uintptr(exStyle), uintptr(unsafe.Pointer(c)), uintptr(unsafe.Pointer(t)),
		uintptr(wsChild|wsVisible|style), uintptr(w.px(x)), uintptr(w.px(y)), uintptr(w.px(cx)), uintptr(w.px(cy)),
		w.hwnd, uintptr(id), 0, 0)
	if font != 0 {
		pSendMessage.Call(h, wmSetFont, font, 1)
	}
	w.ctl[id] = h
	return h
}

func (w *wizard) build(inst uintptr) {
	f := w.fonts
	icon := w.add(idIcon, "STATIC", "", ssIcon|ssRealSize, 0, 28, 24, 48, 48, 0)
	if big, _, _ := pLoadImage.Call(inst, 1, 1, uintptr(w.px(48)), uintptr(w.px(48)), 0); big != 0 {
		pSendMessage.Call(icon, stmSetImage, 1, big)
	}
	w.add(idTitle, "STATIC", fmt.Sprintf(tr("安装 MimoX %s", "Install MimoX %s"), version), 0, 0, 92, 24, 440, 30, f.title)
	w.add(idSub, "STATIC", tr("代理客户端：地球主页、进程代理、TUN", "Proxy client: Earth home, process proxy, TUN"), 0, 0, 93, 56, 440, 22, f.body)

	// choose
	w.add(idDirLabel, "STATIC", tr("安装位置", "Install location"), 0, 0, 28, 104, 480, 20, f.bold)
	w.add(idDir, "EDIT", w.dir, wsTabStop|esAutoHScroll, wsExClient, 28, 130, 404, 28, f.body)
	w.add(idBrowse, "BUTTON", tr("浏览…", "Browse…"), wsTabStop, 0, 440, 129, 92, 30, f.body)
	mb := float64(payloadSize()) / (1 << 20)
	w.add(idHint, "STATIC", fmt.Sprintf(tr("需要约 %.0f MB。默认装在 C 盘你的用户目录里，不需要管理员权限；选 Program Files 等位置时会请求一次管理员授权。你的配置和订阅不受影响。",
		"Needs about %.0f MB. By default it goes into your user folder on C:, no administrator rights needed; a folder such as Program Files asks for administrator approval once. Your profiles and settings are kept."), mb),
		0, 0, 28, 168, 504, 60, f.body)
	desk := w.add(idDesktop, "BUTTON", tr("创建桌面快捷方式", "Create a desktop shortcut"), wsTabStop|bsAutoCheck, 0, 28, 238, 400, 24, f.body)
	pSendMessage.Call(desk, bmSetCheck, 1, 0)

	// working
	w.add(idStatus, "STATIC", tr("正在安装…", "Installing…"), 0, 0, 28, 134, 504, 22, f.body)
	bar := w.add(idBar, "msctls_progress32", "", 0, 0, 28, 164, 504, 16, 0)
	pSendMessage.Call(bar, pbmSetRange, 0, 1000)
	mq := w.add(idBarMarquee, "msctls_progress32", "", pbsMarquee, 0, 28, 164, 504, 16, 0)
	pSendMessage.Call(mq, pbmSetMarq, 1, 30)

	// done
	w.add(idDone, "STATIC", "", 0, 0, 28, 112, 504, 64, f.body)
	launch := w.add(idLaunch, "BUTTON", tr("现在打开 MimoX", "Open MimoX now"), wsTabStop|bsAutoCheck, 0, 28, 190, 400, 24, f.body)
	pSendMessage.Call(launch, bmSetCheck, 1, 0)

	w.add(idSep, "STATIC", "", ssEtchedHorz, 0, 0, 340, 560, 2, 0)
	w.add(idPrimary, "BUTTON", tr("安装", "Install"), wsTabStop|bsDefPush, 0, 320, 354, 104, 32, f.body)
	w.add(idCancel, "BUTTON", tr("取消", "Cancel"), wsTabStop, 0, 432, 354, 100, 32, f.body)
}

// show switches the page.
func (w *wizard) show(page int) {
	w.page = page
	vis := func(on bool, ids ...int) {
		for _, id := range ids {
			v := uintptr(0)
			if on {
				v = 5
			}
			pShowWindow.Call(w.ctl[id], v)
		}
	}
	vis(page == 0, idDirLabel, idDir, idBrowse, idHint, idDesktop)
	vis(page == 1, idStatus)
	vis(page == 1 && !w.elevated, idBar)
	vis(page == 1 && w.elevated, idBarMarquee)
	vis(page == 2, idDone, idLaunch)
	setText := func(id int, s string) {
		p, _ := windows.UTF16PtrFromString(s)
		pSetWindowText.Call(w.ctl[id], uintptr(unsafe.Pointer(p)))
	}
	switch page {
	case 0:
		setText(idPrimary, tr("安装", "Install"))
	case 1:
		pEnableWindow.Call(w.ctl[idPrimary], 0)
		pEnableWindow.Call(w.ctl[idCancel], 0)
		if w.elevated {
			setText(idStatus, tr("正在以管理员身份安装…", "Installing with administrator rights…"))
		}
	case 2:
		setText(idTitle, fmt.Sprintf(tr("MimoX %s 已安装", "MimoX %s is installed"), version))
		setText(idSub, tr("可以开始使用了", "Ready to use"))
		// 完成 takes 取消's place at the right edge.
		pMoveWindow.Call(w.ctl[idPrimary], uintptr(w.px(428)), uintptr(w.px(354)), uintptr(w.px(104)), uintptr(w.px(32)), 1)
		setText(idDone, fmt.Sprintf(tr("MimoX 已安装到：\n%s\n\n开始菜单里也有 MimoX。", "MimoX is installed in:\n%s\n\nIt is in the Start menu too."), w.dir))
		setText(idPrimary, tr("完成", "Finish"))
		pEnableWindow.Call(w.ctl[idPrimary], 1)
		pShowWindow.Call(w.ctl[idCancel], 0)
		pSetFocus.Call(w.ctl[idPrimary])
	}
}

func (w *wizard) text(id int) string {
	buf := make([]uint16, 1024)
	pGetWindowText.Call(w.ctl[id], uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	return windows.UTF16ToString(buf)
}

func (w *wizard) checked(id int) bool {
	r, _, _ := pSendMessage.Call(w.ctl[id], bmGetCheck, 0, 0)
	return r == 1
}

func (w *wizard) message(text string, icon uint32) {
	t, _ := windows.UTF16PtrFromString(text)
	c, _ := windows.UTF16PtrFromString(appName)
	windows.MessageBox(windows.HWND(w.hwnd), t, c, icon|windows.MB_OK)
}

// browse opens the folder picker; the chosen folder gets "MimoX" appended
// unless it is already a MimoX folder.
func (w *wizard) browse() {
	name := make([]uint16, windows.MAX_PATH)
	title, _ := windows.UTF16PtrFromString(tr("选择安装 MimoX 的文件夹", "Choose where to install MimoX"))
	bi := struct {
		owner, root uintptr
		display     *uint16
		title       *uint16
		flags       uint32
		fn, param   uintptr
		image       int32
	}{owner: w.hwnd, display: &name[0], title: title, flags: 0x1 | 0x40} // RETURNONLYFSDIRS | NEWDIALOGSTYLE
	pidl, _, _ := pSHBrowseForFolder.Call(uintptr(unsafe.Pointer(&bi)))
	if pidl == 0 {
		return
	}
	defer pCoTaskMemFree.Call(pidl)
	path := make([]uint16, windows.MAX_PATH)
	if r, _, _ := pSHGetPathFromIDList.Call(pidl, uintptr(unsafe.Pointer(&path[0]))); r == 0 {
		return
	}
	dir := windows.UTF16ToString(path)
	if !strings.EqualFold(filepath.Base(dir), appName) {
		dir = filepath.Join(dir, appName)
	}
	p, _ := windows.UTF16PtrFromString(dir)
	pSetWindowText.Call(w.ctl[idDir], uintptr(unsafe.Pointer(p)))
}

// start checks the folder and installs: here, or through an elevated copy
// of this program when the folder needs administrator rights.
func (w *wizard) start() {
	dir := strings.TrimSpace(w.text(idDir))
	if !filepath.IsAbs(dir) {
		w.message(tr("请填写完整的安装位置，例如 D:\\Apps\\MimoX。", "Enter a full install location, such as D:\\Apps\\MimoX."), windows.MB_ICONWARNING)
		return
	}
	dir = installRoot(dir) // always a folder named MimoX
	for len(runningFrom(dir)) > 0 {
		t, _ := windows.UTF16PtrFromString(tr("MimoX 正在运行。请先从托盘菜单「退出」MimoX，再点「重试」。", "MimoX is running. Quit it from the tray menu, then choose Retry."))
		c, _ := windows.UTF16PtrFromString(appName)
		if r, _ := windows.MessageBox(windows.HWND(w.hwnd), t, c, windows.MB_RETRYCANCEL|windows.MB_ICONWARNING); r != 4 {
			return
		}
	}
	ok, err := writable(dir)
	if err != nil {
		w.message(fmt.Sprintf(tr("不能安装到这里：%v", "Cannot install here: %v"), err), windows.MB_ICONERROR)
		return
	}
	w.dir = dir
	desktop := w.checked(idDesktop)
	w.elevated = !ok
	w.show(1)
	go func() {
		if w.elevated {
			self, _ := os.Executable()
			d := "0"
			if desktop {
				d = "1"
			}
			code := runElevated(self, fmt.Sprintf(`-elevated -dir "%s" -desktop %s`, dir, d))
			switch code {
			case 0:
				w.err = nil
			case -1:
				w.err = errCancelled
			default:
				w.err = fmt.Errorf(tr("管理员身份的安装没有完成（代码 %d）", "the elevated install did not finish (code %d)"), code)
			}
		} else {
			w.err = doInstall(dir, desktop, func(done, total int64) {
				if total > 0 {
					pPostMessage.Call(w.hwnd, wmProgress, uintptr(done*1000/total), 0)
				}
			})
		}
		pPostMessage.Call(w.hwnd, wmFinished, 0, 0)
	}()
}

func wndProc(hwnd, msg, wParam, lParam uintptr) uintptr {
	w := wz
	switch msg {
	case wmCommand:
		if wParam>>16 != 0 { // not a click
			break
		}
		switch int(wParam & 0xffff) {
		case idBrowse:
			w.browse()
		case idPrimary:
			switch w.page {
			case 0:
				w.start()
			case 2:
				if w.checked(idLaunch) {
					launch(w.dir)
				}
				pDestroyWindow.Call(hwnd)
			}
		case idCancel:
			if w.page != 1 {
				pDestroyWindow.Call(hwnd)
			}
		}
		return 0
	case wmProgress:
		pSendMessage.Call(w.ctl[idBar], pbmSetPos, wParam, 0)
		return 0
	case wmFinished:
		if w.err != nil {
			w.elevated = false
			if w.err != errCancelled {
				w.message(fmt.Sprintf("%s\n\n%v", tr("安装没有完成。", "Setup did not finish."), w.err), windows.MB_ICONERROR)
			}
			pEnableWindow.Call(w.ctl[idPrimary], 1)
			pEnableWindow.Call(w.ctl[idCancel], 1)
			w.show(0)
			return 0
		}
		w.show(2)
		return 0
	case wmCtlColorStatic:
		// White behind labels and check boxes; the hint and subtitle grey.
		if lParam == w.ctl[idHint] || lParam == w.ctl[idSub] {
			pSetTextColor.Call(wParam, 0x00707070)
		}
		pSetBkMode.Call(wParam, 1) // TRANSPARENT
		b, _, _ := pGetStockObject.Call(0)
		return b
	case wmClose:
		if w.page == 1 {
			return 0 // not while installing
		}
	case wmDestroy:
		pPostQuitMessage.Call(0)
		return 0
	}
	r, _, _ := pDefWindowProc.Call(hwnd, msg, wParam, lParam)
	return r
}
