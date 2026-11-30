//go:build !(android && cmfa)

package engine

// UpdateSystemDNS is a no-op outside Android cmfa builds, where mihomo reads
// the OS DNS servers directly from Windows / POSIX system config.
func UpdateSystemDNS(string) {}
