//go:build !windows

package sysproxy

// macOS (networksetup) and Linux (gsettings/KDE) come with M5.

func get() (Settings, error) { return Settings{}, ErrUnsupported }

func apply(Settings) error { return ErrUnsupported }
