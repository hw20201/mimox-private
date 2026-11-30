// Package svc is the restricted privileged service (SPEC §6.5.6, M5): a
// Windows service that only runs a TUN in front of the user's own core.
//
// It never accepts a config or a path. The app sends whitelisted
// parameters (loopback ports, a random account, per-program rules); the
// service builds the TUN config itself (BuildTunConfig) and runs it in
// process. Everything else — subscriptions, scripts, the user's rules —
// stays in the user's core, which runs with normal rights.
//
// Traffic path with TUN on:
//
//	program → TUN (service, SYSTEM) ─ PROCESS-* rule ─→ socks5 127.0.0.1:<listener> → user core
//	                                 └ MATCH ─────────→ socks5 127.0.0.1:<main>     → user core (its rules)
//
// The service's own fake-ip DNS hands domain names on, so the user core
// still matches domain rules. The core, Xray and the app itself always go
// DIRECT from the service, so nothing loops back into the TUN.
package svc

import (
	"errors"
	"fmt"
	"regexp"
	"strings"

	"github.com/metacubex/mihomo/common/yaml"
)

// PipeName is the service's named pipe. Its ACL allows only SYSTEM,
// Administrators and the user who installed the service.
const PipeName = `\\.\pipe\mimox-svc`

// Programs that always go DIRECT from the TUN (anti-loop, SPEC §6.2).
var selfPrograms = []string{"mimox-core.exe", "xray.exe", "mimox.exe", "mimox-svc.exe"}

// Rule is one per-program rule (SPEC §6.5.7).
type Rule struct {
	// Kind: "name" (exe name), "path" (full path), "name-wildcard",
	// "path-wildcard".
	Kind    string `json:"kind"`
	Pattern string `json:"pattern"`
	// Action: "core" (the user core's own rules), "listener" (a user core
	// listener bound to one policy group, see Port), "direct", "reject".
	Action string `json:"action"`
	Port   int    `json:"port,omitempty"`
	// Children: programs this one starts, and theirs, follow the same rule
	// (SPEC §6.5.4). The service watches the process tree and adds their
	// paths (Kids) after the rule.
	Children bool `json:"children,omitempty"`
	// Kids are filled by the service, never taken from the app.
	Kids []string `json:"-"`
}

// TunRequest is everything the app may choose about the TUN.
type TunRequest struct {
	// The user core's main socks listener (its own rules apply there).
	CorePort int    `json:"core_port"`
	User     string `json:"user"`
	Pass     string `json:"pass"`
	Rules    []Rule `json:"rules"`
	// Stack: "mixed" (default), "gvisor", "system".
	Stack string `json:"stack,omitempty"`
	MTU   int    `json:"mtu,omitempty"`
	IPv6  bool   `json:"ipv6,omitempty"`
	// Only: the process proxy on the TUN — programs without a rule go
	// DIRECT instead of to the user core (no driver besides the TUN's).
	Only bool `json:"only,omitempty"`
	// Engine of the process proxy without TUN ("proxify"): "ndis" (Windows
	// Packet Filter, installed by the user; the only one since 0.6.8 — ""
	// means it too).
	Engine string `json:"engine,omitempty"`
}

var (
	accountRe = regexp.MustCompile(`^[A-Za-z0-9_-]{8,64}$`)
	// A rule pattern goes into "PROCESS-NAME,<pattern>,<target>": no comma,
	// no control characters, no quotes.
	patternBad = regexp.MustCompile("[,\"'\\x00-\\x1f\\x7f]")
)

func validPort(p int) bool { return p > 0 && p < 65536 }

// Validate checks every field the app sent.
func (r *TunRequest) Validate() error {
	if !validPort(r.CorePort) {
		return fmt.Errorf("core_port %d", r.CorePort)
	}
	if !accountRe.MatchString(r.User) || !accountRe.MatchString(r.Pass) {
		return errors.New("user / pass must be 8–64 of [A-Za-z0-9_-]")
	}
	switch r.Stack {
	case "", "mixed", "gvisor", "system":
	default:
		return fmt.Errorf("stack %q", r.Stack)
	}
	switch r.Engine {
	case "", "ndis":
	default:
		return fmt.Errorf("engine %q", r.Engine)
	}
	if r.MTU != 0 && (r.MTU < 1280 || r.MTU > 9000) {
		return fmt.Errorf("mtu %d", r.MTU)
	}
	if len(r.Rules) > 512 {
		return errors.New("too many rules")
	}
	for i, x := range r.Rules {
		switch x.Kind {
		case "name", "path", "name-wildcard", "path-wildcard":
		default:
			return fmt.Errorf("rule %d: kind %q", i, x.Kind)
		}
		p := strings.TrimSpace(x.Pattern)
		if p == "" || len(p) > 512 || patternBad.MatchString(p) {
			return fmt.Errorf("rule %d: pattern %q", i, x.Pattern)
		}
		switch x.Action {
		case "core", "direct", "reject":
		case "listener":
			if !validPort(x.Port) {
				return fmt.Errorf("rule %d: port %d", i, x.Port)
			}
		default:
			return fmt.Errorf("rule %d: action %q", i, x.Action)
		}
	}
	return nil
}

func ruleType(kind string) string {
	switch kind {
	case "path":
		return "PROCESS-PATH"
	case "name-wildcard":
		return "PROCESS-NAME-WILDCARD"
	case "path-wildcard":
		return "PROCESS-PATH-WILDCARD"
	}
	return "PROCESS-NAME"
}

// BuildTunConfig is the only config the service ever runs.
func BuildTunConfig(r TunRequest) ([]byte, error) {
	if err := r.Validate(); err != nil {
		return nil, err
	}
	sock := func(name string, port int) map[string]any {
		return map[string]any{
			"name": name, "type": "socks5", "server": "127.0.0.1", "port": port,
			"username": r.User, "password": r.Pass, "udp": true,
		}
	}
	proxies := []any{sock("core", r.CorePort)}
	seen := map[int]bool{}
	var rules []string
	for _, p := range selfPrograms {
		rules = append(rules, "PROCESS-NAME,"+p+",DIRECT")
	}
	for _, x := range r.Rules {
		target := map[string]string{"core": "core", "direct": "DIRECT", "reject": "REJECT"}[x.Action]
		if x.Action == "listener" {
			target = fmt.Sprintf("core-%d", x.Port)
			if !seen[x.Port] {
				seen[x.Port] = true
				proxies = append(proxies, sock(target, x.Port))
			}
		}
		rules = append(rules, ruleType(x.Kind)+","+strings.TrimSpace(x.Pattern)+","+target)
		for _, k := range x.Kids {
			if k != "" && len(k) <= 1024 && !patternBad.MatchString(k) {
				rules = append(rules, "PROCESS-PATH,"+k+","+target)
			}
		}
	}
	if r.Only {
		rules = append(rules, "MATCH,DIRECT")
	} else {
		rules = append(rules, "MATCH,core")
	}

	stack := r.Stack
	if stack == "" {
		stack = "mixed"
	}
	tun := map[string]any{
		"enable": true, "stack": stack, "auto-route": true, "auto-detect-interface": true,
		"dns-hijack": []string{"any:53"},
	}
	if r.MTU != 0 {
		tun["mtu"] = r.MTU
	}
	cfg := map[string]any{
		"mode":              "rule",
		"log-level":         "warning",
		"ipv6":              r.IPv6,
		"find-process-mode": "always",
		"tun":               tun,
		// Fake-ip: programs get placeholder addresses, and the domain name
		// travels on to the user core, which matches its domain rules.
		// Domestic social/CDN and LAN domains stay real-ip so apps like WeChat
		// never cache stale 198.18.x.x addresses.
		"dns": map[string]any{
			"enable": true, "ipv6": r.IPv6, "enhanced-mode": "fake-ip", "fake-ip-range": "198.18.0.1/16",
			"fake-ip-filter": []string{
				"*.lan", "*.local", "*.localdomain",
				"+.msftconnecttest.com", "+.msftncsi.com",
				"localhost.ptlogin2.qq.com",
				"+.weixin.qq.com", "+.wechat.com", "+.qpic.cn", "+.qlogo.cn", "+.tc.qq.com",
				"+.rednotecdn.com", "+.xhscdn.com", "+.xiaohongshu.com",
				"+.sinaimg.cn", "+.weibo.com", "+.weibo.cn",
			},
			"nameserver": []string{"223.5.5.5", "119.29.29.29"},
		},
		"proxies": proxies,
		"rules":   rules,
	}
	return yaml.Marshal(cfg)
}
