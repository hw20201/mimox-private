package tools

import (
	"context"
	"math"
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
			if p, err := adapter.ParseProxy(wholeNumbersToInt(m).(map[string]any)); err == nil {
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

// wholeNumbersToInt turns the float64s that encoding/json makes of every
// number back into ints where they are whole. mihomo's decoder writes a
// float64 into a string field as "3E+01" (hop-interval: 30 then fails as
// "invalid range"); the YAML path the running core uses keeps ints.
func wholeNumbersToInt(v any) any {
	switch x := v.(type) {
	case map[string]any:
		out := make(map[string]any, len(x))
		for k, e := range x {
			out[k] = wholeNumbersToInt(e)
		}
		return out
	case []any:
		out := make([]any, len(x))
		for i, e := range x {
			out[i] = wholeNumbersToInt(e)
		}
		return out
	case float64:
		if x == math.Trunc(x) && math.Abs(x) < 1<<53 {
			return int64(x)
		}
	}
	return v
}
