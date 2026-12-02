//go:build windows

package sysproxy

import (
	"errors"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const internetSettings = `Software\Microsoft\Windows\CurrentVersion\Internet Settings`

var (
	wininet               = windows.NewLazySystemDLL("wininet.dll")
	procInternetSetOption = wininet.NewProc("InternetSetOptionW")
	advapi32              = windows.NewLazySystemDLL("advapi32.dll")
	procRegSetValueExW    = advapi32.NewProc("RegSetValueExW")
)

const (
	internetOptionRefresh         = 37
	internetOptionSettingsChanged = 39
)

// winStore is HKCU Internet Settings, read and written as raw values so a
// restore puts back exactly the type and bytes that were there.
type winStore struct{}

func osStore() Store { return winStore{} }

func (winStore) Read() (Snapshot, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.QUERY_VALUE)
	if err != nil {
		return nil, err
	}
	defer k.Close()
	s := Snapshot{}
	for _, f := range Fields {
		n, typ, err := k.GetValue(f, nil)
		if errors.Is(err, registry.ErrNotExist) {
			s[f] = Value{}
			continue
		}
		if err != nil {
			return nil, err
		}
		buf := make([]byte, n)
		if n > 0 {
			if _, _, err := k.GetValue(f, buf); err != nil {
				return nil, err
			}
		}
		if typ == TypeSZ || typ == TypeExpandSZ {
			for len(buf) >= 2 && buf[len(buf)-1] == 0 && buf[len(buf)-2] == 0 {
				buf = buf[:len(buf)-2]
			}
		}
		s[f] = Value{Present: true, Type: typ, Data: buf}
	}
	return s, nil
}

func (winStore) Write(name string, v Value) error {
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	if !v.Present {
		err := k.DeleteValue(name)
		if errors.Is(err, registry.ErrNotExist) {
			return nil
		}
		return err
	}
	data := v.Data
	if v.Type == TypeSZ || v.Type == TypeExpandSZ {
		data = append(append([]byte{}, data...), 0, 0)
	}
	p, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return err
	}
	var ptr *byte
	if len(data) > 0 {
		ptr = &data[0]
	}
	r, _, _ := procRegSetValueExW.Call(uintptr(k), uintptr(unsafe.Pointer(p)), 0, uintptr(v.Type),
		uintptr(unsafe.Pointer(ptr)), uintptr(len(data)))
	if r != 0 {
		return windows.Errno(r)
	}
	return nil
}

// Notify tells WinINet-based apps (and the OS) to pick up the change now.
func (winStore) Notify() {
	procInternetSetOption.Call(0, internetOptionSettingsChanged, 0, 0)
	procInternetSetOption.Call(0, internetOptionRefresh, 0, 0)
}
