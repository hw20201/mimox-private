package svc

import (
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

// Proc is one running process as the children watcher sees it.
type Proc struct {
	PID, PPID uint32
	// Created: creation time (any monotonic unit); tells a parent from a
	// later process that reused its PID.
	Created int64
	Path    string
}

// procKey identifies one process instance (SPEC §6.5.4: PID + creation time).
type procKey struct {
	pid     uint32
	created int64
}

// matches reports whether a rule pattern matches an executable path, the
// way mihomo's PROCESS-* rules do on Windows (case-insensitive; in the
// wildcards * also crosses folders).
func matches(kind, pattern, path string) bool {
	pattern = strings.ToLower(strings.TrimSpace(pattern))
	path = strings.ToLower(path)
	name := path
	if i := strings.LastIndexAny(name, `\/`); i >= 0 {
		name = name[i+1:]
	}
	switch kind {
	case "name":
		return name == pattern
	case "path":
		return filepath.Clean(path) == filepath.Clean(pattern)
	case "name-wildcard":
		return wildcard(pattern, name)
	case "path-wildcard":
		return wildcard(pattern, path)
	}
	return false
}

// wildcard: * any run (folders included), ? one character.
func wildcard(p, s string) bool {
	pr, sr := []rune(p), []rune(s)
	pi, si, star, mark := 0, 0, -1, 0
	for si < len(sr) {
		switch {
		case pi < len(pr) && (pr[pi] == '?' || pr[pi] == sr[si]):
			pi++
			si++
		case pi < len(pr) && pr[pi] == '*':
			star, mark = pi, si
			pi++
		case star >= 0:
			pi = star + 1
			mark++
			si = mark
		default:
			return false
		}
	}
	for pi < len(pr) && pr[pi] == '*' {
		pi++
	}
	return pi == len(pr)
}

// childTracker links process instances to the rules whose program started
// them. A link outlives the parent: a launcher that starts the game and
// exits keeps the game under the rule while the game runs.
type childTracker struct {
	linked map[procKey]int // instance → rule index
}

// update returns, per rule index (only rules with Children), the sorted
// executable paths of the live descendants of the processes that rule
// matches, not counting those the rule (or an earlier rule) matches itself.
func (t *childTracker) update(rules []Rule, procs []Proc) map[int][]string {
	if t.linked == nil {
		t.linked = map[procKey]int{}
	}
	byPID := make(map[uint32]Proc, len(procs))
	alive := make(map[procKey]bool, len(procs))
	for _, p := range procs {
		byPID[p.PID] = p
		alive[procKey{p.PID, p.Created}] = true
	}
	for k := range t.linked {
		if !alive[k] {
			delete(t.linked, k)
		}
	}
	direct := func(p Proc) int {
		for i, r := range rules {
			if matches(r.Kind, r.Pattern, p.Path) {
				return i
			}
		}
		return -1
	}
	var owner func(p Proc, depth int) int
	owner = func(p Proc, depth int) int {
		if i, ok := t.linked[procKey{p.PID, p.Created}]; ok {
			return i
		}
		if depth > 32 || p.PPID == 0 || p.PPID == p.PID {
			return -1
		}
		parent, ok := byPID[p.PPID]
		// A parent created after the child is a reused PID, not the parent.
		if !ok || parent.Created > p.Created {
			return -1
		}
		if i := direct(parent); i >= 0 && rules[i].Children {
			return i
		}
		return owner(parent, depth+1)
	}
	out := map[int][]string{}
	for _, p := range procs {
		if p.Path == "" || direct(p) >= 0 {
			continue
		}
		i := owner(p, 0)
		if i < 0 {
			continue
		}
		t.linked[procKey{p.PID, p.Created}] = i
		if !slices.Contains(out[i], p.Path) {
			out[i] = append(out[i], p.Path)
		}
	}
	for i := range out {
		slices.Sort(out[i])
	}
	return out
}

// childWatcher polls the process list while a TUN with children rules
// runs, and calls apply when the set of descendant programs changes.
type childWatcher struct {
	stop chan struct{}
	once sync.Once
}

func startChildWatcher(snapshot func() ([]Proc, error), rules []Rule, every time.Duration, apply func(map[int][]string)) *childWatcher {
	w := &childWatcher{stop: make(chan struct{})}
	go func() {
		var t childTracker
		var last map[int][]string
		tick := time.NewTicker(every)
		defer tick.Stop()
		for {
			if procs, err := snapshot(); err == nil {
				kids := t.update(rules, procs)
				if !sameKids(kids, last) {
					last = kids
					apply(kids)
				}
			}
			select {
			case <-w.stop:
				return
			case <-tick.C:
			}
		}
	}()
	return w
}

func (w *childWatcher) Stop() {
	if w != nil {
		w.once.Do(func() { close(w.stop) })
	}
}

func sameKids(a, b map[int][]string) bool {
	if len(a) != len(b) {
		return false
	}
	for k, v := range a {
		if !slices.Equal(v, b[k]) {
			return false
		}
	}
	return true
}
