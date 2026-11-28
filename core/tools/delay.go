package tools

import (
	"context"
	"sync"
	"time"

	"github.com/metacubex/mihomo/adapter"
)

// Delays tests proxies without a running core (SPEC F-PRX-3 while
// disconnected): each one is built on its own from its mihomo spec and
// fetches [url] once. A proxy that cannot be built or does not answer in
// time gets -1. Proxies that need the running core (the Xray plugin, chains
// through other proxies) fail here and get -1 too; the app leaves those
// untested instead of sending them.
func Delays(proxies []map[string]any, url string, timeout time.Duration, concurrency int) map[string]int {
	if concurrency < 1 {
		concurrency = 8
	}
	out := make(map[string]int, len(proxies))
	var mu sync.Mutex
	sem := make(chan struct{}, concurrency)
	var wg sync.WaitGroup
	for _, m := range proxies {
		name, _ := m["name"].(string)
		if name == "" {
			continue
		}
		wg.Add(1)
		sem <- struct{}{}
		go func(name string, m map[string]any) {
			defer wg.Done()
			defer func() { <-sem }()
			d := -1
			if p, err := adapter.ParseProxy(m); err == nil {
				ctx, cancel := context.WithTimeout(context.Background(), timeout)
				if t, err := p.URLTest(ctx, url, nil); err == nil && t > 0 {
					d = int(t)
				}
				cancel()
				p.Close()
			}
			mu.Lock()
			out[name] = d
			mu.Unlock()
		}(name, m)
	}
	wg.Wait()
	return out
}
