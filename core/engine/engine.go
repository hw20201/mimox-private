// Package engine embeds mihomo as a library and exposes the small lifecycle API
// MimoX needs on every platform (SPEC §8): Start / Reload / Stop / Validate /
// Traffic / Version.
//
// The engine enforces the "managed layer" (SPEC §3.9 step ⑥) for the parts it
// owns: whatever the YAML says, the controller endpoints and the TUN file
// descriptor always come from Options, never from the config itself.
package engine

import (
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"sync"

	"github.com/metacubex/mihomo/config"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub"
	"github.com/metacubex/mihomo/hub/executor"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel/statistic"

	"github.com/seweratian/mimox/core/ovpnplug"
	"github.com/seweratian/mimox/core/xrayplug"
)

// Options are owned by the app, never by the user's config.
type Options struct {
	// HomeDir is mihomo's working directory (providers, geodata, cache).
	HomeDir string
	// TunFd is a TUN file descriptor handed over by the platform (Android
	// VpnService). 0 means "do not inject a TUN"; whatever tun section the
	// config carries is then disabled unless AllowConfigTun is set.
	TunFd int
	// AllowConfigTun keeps the config's own tun section (desktop service mode).
	AllowConfigTun bool
	// ControllerUnix is a unix socket path. mihomo does NOT check the secret
	// on this endpoint, so it must live in a directory only the app can read.
	ControllerUnix string
	// ControllerAddr is a loopback TCP address such as 127.0.0.1:0.
	ControllerAddr string
	// Secret protects ControllerAddr.
	Secret string
	// XrayBin is the Xray plugin executable (SPEC §6.4). Empty: this build
	// has no plugin, and a config with Xray nodes fails to start.
	XrayBin string
}

// The VPN address MimoX gives the Android interface (SPEC §6.1). mihomo's tun
// listener must agree with it so DNS hijack and fake-ip routing line up.
var (
	androidTunPrefix  = netip.MustParsePrefix("172.19.0.1/30")
	androidTun6Prefix = netip.MustParsePrefix("fdfe:dcba:9876::1/126")
)

var (
	mu         sync.Mutex
	running    bool
	current    Options
	currentTun = config.General{}.Tun
)

// ErrNotRunning is returned by Reload when Start has not succeeded.
var ErrNotRunning = errors.New("engine is not running")

// Start parses configYAML, applies the managed layer and starts mihomo.
// Calling Start while running acts like Reload with new options.
func Start(opts Options, configYAML []byte) error {
	mu.Lock()
	defer mu.Unlock()

	if opts.HomeDir == "" {
		return errors.New("home dir is required")
	}
	if err := os.MkdirAll(opts.HomeDir, 0o700); err != nil {
		return fmt.Errorf("create home dir: %w", err)
	}
	prevHome := C.Path.HomeDir()
	prevCfg := C.Path.Config()
	C.SetHomeDir(opts.HomeDir)
	C.SetConfig(filepath.Join(opts.HomeDir, "config.yaml"))

	cfg, err := parse(configYAML)
	if err != nil {
		if running {
			C.SetHomeDir(prevHome)
			C.SetConfig(prevCfg)
		}
		return err
	}
	sel, err := extractSelections(configYAML)
	if err != nil {
		if running {
			C.SetHomeDir(prevHome)
			C.SetConfig(prevCfg)
		}
		return err
	}
	if err := applyXray(opts, configYAML); err != nil {
		if running {
			C.SetHomeDir(prevHome)
			C.SetConfig(prevCfg)
		}
		return err
	}
	if err := applyOpenVPN(configYAML); err != nil {
		if running {
			C.SetHomeDir(prevHome)
			C.SetConfig(prevCfg)
		}
		return err
	}
	applyManaged(cfg, opts)
	applySelections(cfg, sel)
	hub.ApplyConfig(cfg)
	applySelections(cfg, sel)

	current = opts
	currentTun = cfg.General.Tun
	running = true
	return nil
}

// Reload re-applies a new config with the options of the last Start.
func Reload(configYAML []byte) error {
	mu.Lock()
	defer mu.Unlock()

	if !running {
		return ErrNotRunning
	}
	cfg, err := parse(configYAML)
	if err != nil {
		return err
	}
	sel, err := extractSelections(configYAML)
	if err != nil {
		return err
	}
	if err := applyXray(current, configYAML); err != nil {
		return err
	}
	if err := applyOpenVPN(configYAML); err != nil {
		return err
	}
	applyManaged(cfg, current)
	// On Android VpnService (TunFd > 0), changing any TUN field causes mihomo's
	// ReCreateTun to close the existing TunFd and try to reopen that same closed
	// fd. Keep the active Tun config unchanged across hot reloads; TUN changes on
	// Android go through a full VpnService restart (SPEC §6.1).
	if current.TunFd > 0 {
		cfg.General.Tun = currentTun
	}
	applySelections(cfg, sel)
	// Keep the managed controller servers running instead of tearing down and
	// recreating them asynchronously on every reload.
	executor.ApplyConfig(cfg, true)
	applySelections(cfg, sel)
	return nil
}

// applyXray starts, restarts or stops the Xray plugin so it matches the
// config, before mihomo starts using its socks ports.
func applyXray(opts Options, configYAML []byte) error {
	x, err := xrayplug.Extract(configYAML)
	if err != nil {
		return fmt.Errorf("xray plugin: %w", err)
	}
	if err := xrayplug.Default.Apply(opts.XrayBin, x); err != nil {
		return fmt.Errorf("xray plugin: %w", err)
	}
	return nil
}

// applyOpenVPN reconciles in-process userspace OpenVPN SOCKS5 bridges before
// mihomo starts dialing their loopback ports.
func applyOpenVPN(configYAML []byte) error {
	ov, err := ovpnplug.Extract(configYAML)
	if err != nil {
		return fmt.Errorf("openvpn plugin: %w", err)
	}
	if err := ovpnplug.Default.Apply(ov); err != nil {
		return fmt.Errorf("openvpn plugin: %w", err)
	}
	return nil
}

// Stop shuts down every listener (TUN included) and the controller.
func Stop() {
	mu.Lock()
	defer mu.Unlock()

	if !running {
		return
	}
	// An empty config with no controller tears the REST servers down too.
	empty, err := config.Parse([]byte("mode: direct\n"))
	if err == nil {
		empty.General.Tun.Enable = false
		hub.ApplyConfig(empty)
	}
	executor.Shutdown()
	xrayplug.Default.Stop()
	ovpnplug.Default.Stop()
	running = false
}

// Running reports whether Start succeeded and Stop has not been called.
func Running() bool {
	mu.Lock()
	defer mu.Unlock()
	return running
}

// Validate parses the config the same way Start would, without applying it.
// It is the in-process equivalent of `mihomo -t` (SPEC §3.9 step ⑧).
func Validate(homeDir string, configYAML []byte) error {
	mu.Lock()
	defer mu.Unlock()

	if homeDir != "" {
		prev := C.Path.HomeDir()
		C.SetHomeDir(homeDir)
		if running {
			defer C.SetHomeDir(prev)
		}
	}
	if _, err := parse(configYAML); err != nil {
		return err
	}
	x, err := xrayplug.Extract(configYAML)
	if err != nil {
		return fmt.Errorf("xray plugin: %w", err)
	}
	if err := xrayplug.Validate(x); err != nil {
		return fmt.Errorf("xray plugin: %w", err)
	}
	ov, err := ovpnplug.Extract(configYAML)
	if err != nil {
		return fmt.Errorf("openvpn plugin: %w", err)
	}
	if err := ovpnplug.Validate(ov); err != nil {
		return fmt.Errorf("openvpn plugin: %w", err)
	}
	if _, err := extractSelections(configYAML); err != nil {
		return err
	}
	return nil
}

// CloseConnections closes all active tracked connections (e.g. on Android
// network switch, SPEC F-RUN-9 / §6.1).
func CloseConnections() {
	statistic.DefaultManager.Range(func(t statistic.Tracker) bool {
		_ = t.Close()
		return true
	})
}

// Traffic returns the current per-second rates and the totals since start.
func Traffic() (up, down, upTotal, downTotal int64) {
	up, down = statistic.DefaultManager.Now()
	upTotal, downTotal = statistic.DefaultManager.Total()
	return
}

// Version is the embedded mihomo version.
func Version() string {
	return C.Version
}

// SetLogLevel changes mihomo's log level at runtime ("debug", "info", ...).
func SetLogLevel(level string) {
	if l, ok := log.LogLevelMapping[level]; ok {
		log.SetLevel(l)
	}
}

func parse(configYAML []byte) (*config.Config, error) {
	if len(configYAML) == 0 {
		return nil, errors.New("config is empty")
	}
	cfg, err := executor.ParseWithBytes(configYAML)
	if err != nil {
		return nil, fmt.Errorf("parse config: %w", err)
	}
	return cfg, nil
}

// applyManaged overwrites everything the app owns (SPEC §3.9 ⑥).
func applyManaged(cfg *config.Config, opts Options) {
	if cfg.Controller == nil {
		cfg.Controller = &config.Controller{}
	}
	ctl := cfg.Controller
	ctl.ExternalController = opts.ControllerAddr
	ctl.ExternalControllerTLS = ""
	ctl.ExternalControllerUnix = opts.ControllerUnix
	ctl.ExternalControllerPipe = ""
	ctl.ExternalUI = ""
	ctl.ExternalUIURL = ""
	ctl.ExternalUIName = ""
	ctl.ExternalDohServer = ""
	ctl.Secret = opts.Secret
	ctl.Cors.AllowOrigins = nil
	ctl.Cors.AllowPrivateNetwork = false
	// Strip subscription/override tunnels (SPEC §3.9 ⑥: no unmanaged listeners).
	cfg.Tunnels = nil

	tun := &cfg.General.Tun
	switch {
	case opts.TunFd > 0:
		tun.Enable = true
		tun.FileDescriptor = opts.TunFd
		// Android: routes and per-app rules belong to VpnService.Builder.
		tun.AutoRoute = false
		tun.AutoRedirect = false
		tun.AutoDetectInterface = false
		tun.StrictRoute = false
		tun.Inet4Address = []netip.Prefix{androidTunPrefix}
		// Routing ::/0 into the TUN too, so IPv6 cannot leak around the VPN.
		tun.Inet6Address = []netip.Prefix{androidTun6Prefix}
		if len(tun.DNSHijack) == 0 {
			tun.DNSHijack = []string{"any:53", "tcp://any:53"}
		}
		// Android VpnService fd always uses gVisor stack (SPEC #38): system and
		// mixed stacks require a routable OS interface mihomo owns.
		tun.Stack = C.TunGvisor
	case opts.AllowConfigTun:
		// keep the config's own tun section
	default:
		tun.Enable = false
	}
}
