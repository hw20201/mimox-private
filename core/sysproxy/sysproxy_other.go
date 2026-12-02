//go:build !windows

package sysproxy

// macOS (networksetup) and Linux (gsettings/KDE) come with M5.
func osStore() Store { return nil }
