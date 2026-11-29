// Package sysproxy sets and restores the desktop system proxy (SPEC §6.2).
//
// Set always saves the previous settings to a backup file first, so Restore
// can bring them back after a normal exit or after a crash (next start).
package sysproxy

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
)

// Settings is a snapshot of the OS proxy configuration.
type Settings struct {
	Enabled bool   `json:"enabled"`
	Server  string `json:"server"`
	Bypass  string `json:"bypass"`
	PACURL  string `json:"pac_url"`
}

// DefaultBypass keeps local and LAN traffic off the proxy.
const DefaultBypass = "localhost;127.*;10.*;172.16.*;172.17.*;172.18.*;172.19.*;172.20.*;172.21.*;172.22.*;172.23.*;172.24.*;172.25.*;172.26.*;172.27.*;172.28.*;172.29.*;172.30.*;172.31.*;192.168.*;<local>"

// ErrUnsupported is returned on platforms without an implementation yet.
var ErrUnsupported = errors.New("system proxy is not supported on this platform yet")

// Set backs up the current settings to backupPath (unless a valid backup
// already exists, which means a previous run did not restore) and applies server.
func Set(server, bypass, backupPath string) error {
	if bypass == "" {
		bypass = DefaultBypass
	}
	needBackup := false
	if _, err := os.Stat(backupPath); errors.Is(err, os.ErrNotExist) {
		needBackup = true
	} else if err != nil {
		return err
	}
	if needBackup {
		cur, err := Get()
		if err != nil {
			return err
		}
		buf, err := json.Marshal(cur)
		if err != nil {
			return err
		}
		if err := writeAtomic(backupPath, buf); err != nil {
			return err
		}
	}
	return apply(Settings{Enabled: true, Server: server, Bypass: bypass})
}

func writeAtomic(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".sysproxy-*.tmp")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if _, err := f.Write(data); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

// Restore re-applies the backup and deletes it. No backup means nothing to do.
func Restore(backupPath string) error {
	buf, err := os.ReadFile(backupPath)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	var prev Settings
	if err := json.Unmarshal(buf, &prev); err != nil {
		return err
	}
	if err := apply(prev); err != nil {
		return err
	}
	return os.Remove(backupPath)
}

// Get reads the current OS settings.
func Get() (Settings, error) { return get() }
