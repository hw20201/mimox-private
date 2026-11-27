package proxifier

import (
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"unsafe"

	"golang.org/x/sys/windows"
)

// WinDivert 2.2 (https://reqrypt.org/windivert.html), loaded at run time
// from WinDivert.dll next to the executable; WinDivert64.sys must sit beside
// it. Only the calls the prototype needs.

const (
	layerNetwork = 0
	layerSocket  = 3

	flagSniff    = 0x0001
	flagRecvOnly = 0x0004

	eventSocketBind    = 3
	eventSocketConnect = 4
	eventSocketClose   = 7

	shutdownBoth = 3

	// WINDIVERT_ADDRESS is 80 bytes.
	addrSize = 80
)

type divert struct {
	open, recv, send, shutdown, close *windows.LazyProc
}

func loadDivert() (*divert, error) {
	exe, _ := os.Executable()
	path := filepath.Join(filepath.Dir(exe), "WinDivert.dll")
	if _, err := os.Stat(path); err != nil {
		return nil, fmt.Errorf("WinDivert.dll not found next to %s", filepath.Base(exe))
	}
	dll := windows.NewLazyDLL(path)
	if err := dll.Load(); err != nil {
		return nil, err
	}
	return &divert{
		open:     dll.NewProc("WinDivertOpen"),
		recv:     dll.NewProc("WinDivertRecv"),
		send:     dll.NewProc("WinDivertSend"),
		shutdown: dll.NewProc("WinDivertShutdown"),
		close:    dll.NewProc("WinDivertClose"),
	}, nil
}

type handle uintptr

func (d *divert) Open(filter string, layer int, priority int16, flags uint64) (handle, error) {
	f, err := windows.BytePtrFromString(filter)
	if err != nil {
		return 0, err
	}
	h, _, e := d.open.Call(uintptr(unsafe.Pointer(f)), uintptr(layer), uintptr(uint16(priority)), uintptr(flags))
	if windows.Handle(h) == windows.InvalidHandle {
		return 0, fmt.Errorf("WinDivertOpen(%q): %w", filter, e)
	}
	return handle(h), nil
}

// address is a raw WINDIVERT_ADDRESS.
type address [addrSize]byte

func (a *address) bits() uint32     { return binary.LittleEndian.Uint32(a[8:12]) }
func (a *address) setBits(v uint32) { binary.LittleEndian.PutUint32(a[8:12], v) }
func (a *address) Event() int       { return int(a.bits() >> 8 & 0xff) }
func (a *address) Outbound() bool   { return a.bits()>>17&1 == 1 }
func (a *address) IPv6() bool       { return a.bits()>>20&1 == 1 }
func (a *address) SetOutbound(o bool) {
	b := a.bits() &^ (1 << 17)
	if o {
		b |= 1 << 17
	}
	a.setBits(b)
}

// Socket-layer data (WINDIVERT_DATA_SOCKET at offset 16).
func (a *address) SocketPID() uint32 { return binary.LittleEndian.Uint32(a[32:36]) }
func (a *address) words(off int) (w [4]uint32) {
	for i := range w {
		w[i] = binary.LittleEndian.Uint32(a[off+i*4:])
	}
	return
}
func (a *address) SocketLocal() [4]uint32  { return a.words(36) }
func (a *address) SocketRemote() [4]uint32 { return a.words(52) }
func (a *address) SocketLocalPort() uint16 { return binary.LittleEndian.Uint16(a[68:70]) }
func (a *address) SocketRemotePort() uint16 {
	return binary.LittleEndian.Uint16(a[70:72])
}
func (a *address) SocketProto() uint8 { return a[72] }

var errClosed = errors.New("windivert: closed")

func (d *divert) Recv(h handle, buf []byte, a *address) (int, error) {
	var n uint32
	var bp uintptr
	if len(buf) > 0 {
		bp = uintptr(unsafe.Pointer(&buf[0]))
	}
	r, _, e := d.recv.Call(uintptr(h), bp, uintptr(len(buf)), uintptr(unsafe.Pointer(&n)), uintptr(unsafe.Pointer(&a[0])))
	if r == 0 {
		if e == windows.ERROR_NO_DATA || e == windows.ERROR_OPERATION_ABORTED || e == windows.ERROR_INVALID_HANDLE {
			return 0, errClosed
		}
		return 0, e
	}
	return int(n), nil
}

func (d *divert) Send(h handle, pkt []byte, a *address) error {
	var n uint32
	r, _, e := d.send.Call(uintptr(h), uintptr(unsafe.Pointer(&pkt[0])), uintptr(len(pkt)), uintptr(unsafe.Pointer(&n)), uintptr(unsafe.Pointer(&a[0])))
	if r == 0 {
		return e
	}
	return nil
}

func (d *divert) Close(h handle) {
	d.shutdown.Call(uintptr(h), shutdownBoth)
	d.close.Call(uintptr(h))
}
