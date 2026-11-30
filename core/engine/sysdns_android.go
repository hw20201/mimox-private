//go:build android && cmfa

package engine

import (
	"slices"
	"sync"

	"github.com/metacubex/mihomo/dns"
	"github.com/metacubex/mihomo/log"
)

var (
	sysDnsMu   sync.Mutex
	sysDnsInit bool
	sysDnsLast []string
)

// UpdateSystemDNS pushes the underlying Android network's DNS servers into
// mihomo's system DNS resolver and flushes stale cached answers when changed.
func UpdateSystemDNS(raw string) {
	addrs := ParseSystemDnsCSV(raw)
	sysDnsMu.Lock()
	unchanged := sysDnsInit && slices.Equal(sysDnsLast, addrs)
	if !unchanged {
		sysDnsInit = true
		sysDnsLast = addrs
	}
	sysDnsMu.Unlock()
	if unchanged {
		return
	}
	dns.UpdateSystemDNS(addrs)
	dns.FlushCacheWithDefaultResolver()
	log.Infoln("[DNS] android system dns updated: %v", addrs)
}
