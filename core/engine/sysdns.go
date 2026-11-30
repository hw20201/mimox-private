package engine

import (
	"net"
	"net/netip"
	"strings"
)

var androidTunDns = netip.MustParseAddr("172.19.0.2")

// ParseSystemDnsCSV normalizes a comma/whitespace-separated list of IP or
// host:port DNS servers into deduplicated "host:port" strings suitable for
// mihomo's dns.UpdateSystemDNS (which splits host:port via net.SplitHostPort).
// Rejects non-IPs, loopback, unspecified, multicast, and our Android TUN DNS.
func ParseSystemDnsCSV(raw string) []string {
	if strings.TrimSpace(raw) == "" {
		return nil
	}
	parts := strings.FieldsFunc(raw, func(r rune) bool {
		return r == ',' || r == ';' || r == ' ' || r == '\t' || r == '\n' || r == '\r'
	})
	seen := make(map[string]struct{}, len(parts))
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		host, port := p, "53"
		if h, pt, err := net.SplitHostPort(p); err == nil && h != "" && pt != "" {
			host, port = h, pt
		}
		if strings.HasPrefix(host, "[") && strings.HasSuffix(host, "]") {
			host = host[1 : len(host)-1]
		}
		addr, err := netip.ParseAddr(host)
		if err != nil {
			continue
		}
		unmapped := addr.Unmap()
		if unmapped.IsLoopback() || unmapped.IsUnspecified() || unmapped.IsMulticast() {
			continue
		}
		if unmapped == androidTunDns {
			continue
		}
		if addr.Is4In6() {
			addr = unmapped
		}
		formatted := net.JoinHostPort(addr.String(), port)
		if _, dup := seen[formatted]; dup {
			continue
		}
		seen[formatted] = struct{}{}
		out = append(out, formatted)
	}
	return out
}
