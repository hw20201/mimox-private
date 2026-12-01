//go:build windows

package sysproxy

import (
	"errors"
	"fmt"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

const internetSettings = `Software\Microsoft\Windows\CurrentVersion\Internet Settings`

var (
	wininet               = windows.NewLazySystemDLL("wininet.dll")
	procInternetSetOption = wininet.NewProc("InternetSetOptionW")
)

const (
	internetOptionRefresh         = 37
	internetOptionSettingsChanged = 39
)

type windowsStore struct{}

func defaultStore() Store { return windowsStore{} }

func readDwordField(k registry.Key, name string) (FieldState, error) {
	v, valType, err := k.GetIntegerValue(name)
	if errors.Is(err, registry.ErrNotExist) {
		return FieldState{Exists: false}, nil
	}
	if err != nil {
		// Type mismatch (e.g. REG_SZ stored under ProxyEnable) surfaces as ErrUnexpectedType.
		if errors.Is(err, registry.ErrUnexpectedType) {
			return FieldState{Exists: true, ValueType: "unknown"}, nil
		}
		return FieldState{}, fmt.Errorf("read %s: %w", name, err)
	}
	if valType != registry.DWORD {
		return FieldState{Exists: true, ValueType: "unknown"}, nil
	}
	return FieldState{Exists: true, ValueType: "dword", DwordVal: uint32(v)}, nil
}

func readStringField(k registry.Key, name string) (FieldState, error) {
	v, valType, err := k.GetStringValue(name)
	if errors.Is(err, registry.ErrNotExist) {
		return FieldState{Exists: false}, nil
	}
	if err != nil {
		if errors.Is(err, registry.ErrUnexpectedType) {
			return FieldState{Exists: true, ValueType: "unknown"}, nil
		}
		return FieldState{}, fmt.Errorf("read %s: %w", name, err)
	}
	switch valType {
	case registry.SZ:
		return FieldState{Exists: true, ValueType: "sz", StringVal: v}, nil
	case registry.EXPAND_SZ:
		return FieldState{Exists: true, ValueType: "expand_sz", StringVal: v}, nil
	default:
		return FieldState{Exists: true, ValueType: "unknown"}, nil
	}
}

func (windowsStore) ReadSnapshot() (Snapshot, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.QUERY_VALUE)
	if err != nil {
		return Snapshot{}, err
	}
	defer k.Close()

	en, err := readDwordField(k, "ProxyEnable")
	if err != nil {
		return Snapshot{}, err
	}
	srv, err := readStringField(k, "ProxyServer")
	if err != nil {
		return Snapshot{}, err
	}
	ovr, err := readStringField(k, "ProxyOverride")
	if err != nil {
		return Snapshot{}, err
	}
	pac, err := readStringField(k, "AutoConfigURL")
	if err != nil {
		return Snapshot{}, err
	}
	return Snapshot{
		Enable:     en,
		Server:     srv,
		Override:   ovr,
		AutoConfig: pac,
	}, nil
}

func (windowsStore) WriteField(field string, state FieldState) error {
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()

	if !state.Exists {
		err := k.DeleteValue(field)
		if errors.Is(err, registry.ErrNotExist) {
			return nil
		}
		return err
	}
	switch state.ValueType {
	case "dword":
		return k.SetDWordValue(field, state.DwordVal)
	case "expand_sz":
		return k.SetExpandStringValue(field, state.StringVal)
	case "sz", "":
		return k.SetStringValue(field, state.StringVal)
	default:
		return fmt.Errorf("cannot write field %s with value type %q", field, state.ValueType)
	}
}

func (windowsStore) NotifyChanged() {
	// Tell WinINet-based apps (and the OS) to pick up the change now.
	procInternetSetOption.Call(0, internetOptionSettingsChanged, 0, 0)
	procInternetSetOption.Call(0, internetOptionRefresh, 0, 0)
}
