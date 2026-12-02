//go:build windows

package sysproxy

import (
	"encoding/binary"
	"errors"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const internetSettings = `Software\Microsoft\Windows\CurrentVersion\Internet Settings`

var (
	wininet               = windows.NewLazySystemDLL("wininet.dll")
	procInternetSetOption = wininet.NewProc("InternetSetOptionW")
	ntdll                 = windows.NewLazySystemDLL("ntdll.dll")
	procNtQueryValueKey   = ntdll.NewProc("NtQueryValueKey")
	procNtSetValueKey     = ntdll.NewProc("NtSetValueKey")
)

// keyValuePartialInformation: TitleIndex, Type, DataLength, then the data.
const (
	keyValuePartialInformation = 2
	partialHeader              = 12
)

const (
	internetOptionRefresh         = 37
	internetOptionSettingsChanged = 39
)

// RegistryStore reads and writes the four values under a key of the
// current user as raw registry data: type and bytes come back exactly as
// they were, terminators included.
type RegistryStore struct {
	// Path under HKEY_CURRENT_USER.
	Path string
	// Notify WinINet after writes (only for the real Internet Settings).
	NotifyWinINet bool
}

func osStore() Store { return RegistryStore{Path: internetSettings, NotifyWinINet: true} }

func (s RegistryStore) Read() (Snapshot, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, s.Path, registry.QUERY_VALUE)
	if err != nil {
		return nil, err
	}
	defer k.Close()
	out := Snapshot{}
	for _, f := range Fields {
		v, err := queryRaw(k, f)
		if err != nil {
			return nil, err
		}
		out[f] = v
	}
	return out, nil
}

// queryRaw reads one value exactly as stored (type and bytes, no
// terminator added or removed), with the native call that matches Write.
func queryRaw(k registry.Key, name string) (Value, error) {
	us, err := windows.NewNTUnicodeString(name)
	if err != nil {
		return Value{}, err
	}
	buf := make([]byte, 256)
	for {
		var got uint32
		st, _, _ := procNtQueryValueKey.Call(uintptr(k), uintptr(unsafe.Pointer(us)), keyValuePartialInformation,
			uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)), uintptr(unsafe.Pointer(&got)))
		switch windows.NTStatus(st) {
		case windows.STATUS_SUCCESS:
			typ := binary.LittleEndian.Uint32(buf[4:8])
			n := binary.LittleEndian.Uint32(buf[8:12])
			if uint64(partialHeader)+uint64(n) > uint64(len(buf)) {
				return Value{}, errors.New("registry: value length out of range")
			}
			return Value{Present: true, Type: typ, Data: append([]byte{}, buf[partialHeader:partialHeader+n]...)}, nil
		case windows.STATUS_OBJECT_NAME_NOT_FOUND:
			return Value{}, nil
		case windows.STATUS_BUFFER_OVERFLOW, windows.STATUS_BUFFER_TOO_SMALL:
			// Grown (or changed) since the last try: read what is there now.
			if int(got) <= len(buf) {
				got = uint32(len(buf)) * 2
			}
			buf = make([]byte, got)
		default:
			return Value{}, windows.NTStatus(st)
		}
	}
}

func (s RegistryStore) Write(name string, v Value) error {
	k, err := registry.OpenKey(registry.CURRENT_USER, s.Path, registry.SET_VALUE)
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
	// The native call stores exactly these bytes. RegSetValueExW extends a
	// string without a terminator when the byte after it happens to be zero.
	us, err := windows.NewNTUnicodeString(name)
	if err != nil {
		return err
	}
	var ptr *byte
	if len(v.Data) > 0 {
		ptr = &v.Data[0]
	}
	st, _, _ := procNtSetValueKey.Call(uintptr(k), uintptr(unsafe.Pointer(us)), 0, uintptr(v.Type),
		uintptr(unsafe.Pointer(ptr)), uintptr(len(v.Data)))
	if windows.NTStatus(st) != windows.STATUS_SUCCESS {
		return windows.NTStatus(st)
	}
	return nil
}

// Notify tells WinINet-based apps (and the OS) to pick up the change now.
func (s RegistryStore) Notify() {
	if !s.NotifyWinINet {
		return
	}
	procInternetSetOption.Call(0, internetOptionSettingsChanged, 0, 0)
	procInternetSetOption.Call(0, internetOptionRefresh, 0, 0)
}
