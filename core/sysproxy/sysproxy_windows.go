//go:build windows

package sysproxy

import (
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

func get() (Settings, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.QUERY_VALUE)
	if err != nil {
		return Settings{}, err
	}
	defer k.Close()
	var s Settings
	if v, _, err := k.GetIntegerValue("ProxyEnable"); err == nil {
		s.Enabled = v == 1
	}
	s.Server, _, _ = k.GetStringValue("ProxyServer")
	s.Bypass, _, _ = k.GetStringValue("ProxyOverride")
	s.PACURL, _, _ = k.GetStringValue("AutoConfigURL")
	return s, nil
}

func apply(s Settings) error {
	k, err := registry.OpenKey(registry.CURRENT_USER, internetSettings, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	enable := uint32(0)
	if s.Enabled {
		enable = 1
	}
	if err := k.SetDWordValue("ProxyEnable", enable); err != nil {
		return err
	}
	if err := setOrDelete(k, "ProxyServer", s.Server); err != nil {
		return err
	}
	if err := setOrDelete(k, "ProxyOverride", s.Bypass); err != nil {
		return err
	}
	if err := setOrDelete(k, "AutoConfigURL", s.PACURL); err != nil {
		return err
	}
	// Tell WinINet-based apps (and the OS) to pick up the change now.
	procInternetSetOption.Call(0, internetOptionSettingsChanged, 0, 0)
	procInternetSetOption.Call(0, internetOptionRefresh, 0, 0)
	return nil
}

func setOrDelete(k registry.Key, name, value string) error {
	if value == "" {
		err := k.DeleteValue(name)
		if err == registry.ErrNotExist {
			return nil
		}
		return err
	}
	return k.SetStringValue(name, value)
}
