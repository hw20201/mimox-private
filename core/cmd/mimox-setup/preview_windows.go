package main

// -preview DIR: draws the wizard's pages off screen (no taskbar button, no
// focus) and saves them as PNG files, to check the layout without anyone
// clicking through it. Nothing is installed.

import (
	"image"
	"image/png"
	"os"
	"path/filepath"
	"time"
	"unsafe"
)

var (
	pGetWindowRect   = user32.NewProc("GetWindowRect")
	pPrintWindow     = user32.NewProc("PrintWindow")
	pGetDC           = user32.NewProc("GetDC")
	pReleaseDC       = user32.NewProc("ReleaseDC")
	pPeekMessage     = user32.NewProc("PeekMessageW")
	pCreateCompatDC  = gdi32.NewProc("CreateCompatibleDC")
	pCreateCompatBmp = gdi32.NewProc("CreateCompatibleBitmap")
	pSelectObject    = gdi32.NewProc("SelectObject")
	pGetDIBits       = gdi32.NewProc("GetDIBits")
	pDeleteObject    = gdi32.NewProc("DeleteObject")
	pDeleteDC        = gdi32.NewProc("DeleteDC")
)

// previewHook, when set, runs once the window exists instead of the
// message loop.
var previewHook func(w *wizard)

func preview(dir string) error {
	previewHook = func(w *wizard) {
		snap := func(name string) {
			pump(300 * time.Millisecond)
			if err := capture(w.hwnd, filepath.Join(dir, name)); err != nil {
				os.Stderr.WriteString(err.Error() + "\n")
			}
		}
		snap("page-choose.png")
		w.elevated = false
		w.show(1)
		pSendMessage.Call(w.ctl[idBar], pbmSetPos, 420, 0)
		snap("page-working.png")
		w.dir = defaultDir()
		w.show(2)
		snap("page-done.png")
		pDestroyWindow.Call(w.hwnd)
	}
	return runWizard()
}

func pump(d time.Duration) {
	var m [48]byte
	end := time.Now().Add(d)
	for time.Now().Before(end) {
		for {
			r, _, _ := pPeekMessage.Call(uintptr(unsafe.Pointer(&m[0])), 0, 0, 0, 1) // PM_REMOVE
			if r == 0 {
				break
			}
			pTranslateMessage.Call(uintptr(unsafe.Pointer(&m[0])))
			pDispatchMessage.Call(uintptr(unsafe.Pointer(&m[0])))
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func capture(hwnd uintptr, path string) error {
	var rc struct{ l, t, r, b int32 }
	pGetWindowRect.Call(hwnd, uintptr(unsafe.Pointer(&rc)))
	wd, ht := int(rc.r-rc.l), int(rc.b-rc.t)
	screen, _, _ := pGetDC.Call(0)
	defer pReleaseDC.Call(0, screen)
	mem, _, _ := pCreateCompatDC.Call(screen)
	defer pDeleteDC.Call(mem)
	bmp, _, _ := pCreateCompatBmp.Call(screen, uintptr(wd), uintptr(ht))
	defer pDeleteObject.Call(bmp)
	old, _, _ := pSelectObject.Call(mem, bmp)
	pPrintWindow.Call(hwnd, mem, 2) // PW_RENDERFULLCONTENT
	pSelectObject.Call(mem, old)
	bi := struct {
		size                        uint32
		width, height               int32
		planes, bits                uint16
		compression, sizeImage      uint32
		xppm, yppm, used, important int32
	}{width: int32(wd), height: -int32(ht), planes: 1, bits: 32}
	bi.size = uint32(unsafe.Sizeof(bi))
	buf := make([]byte, wd*ht*4)
	pGetDIBits.Call(mem, bmp, 0, uintptr(ht), uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&bi)), 0)
	img := image.NewRGBA(image.Rect(0, 0, wd, ht))
	for i := 0; i < wd*ht; i++ {
		img.Pix[i*4], img.Pix[i*4+1], img.Pix[i*4+2], img.Pix[i*4+3] = buf[i*4+2], buf[i*4+1], buf[i*4], 255
	}
	f, err := os.Create(path)
	if err != nil {
		return err
	}
	defer f.Close()
	return png.Encode(f, img)
}
