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
	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/log"
	"github.com/metacubex/mihomo/tunnel/statistic"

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
	mu                sync.Mutex
	running           bool
	current           Options
	currentTun        = config.General{}.Tun
	activeWGs         []*dualStackWG
	mixedPortVerified bool
)

// ErrNotRunning is returned by Reload when Start has not succeeded.
var ErrNotRunning = errors.New("engine is not running")

// ErrTunRestartRequired is returned by Reload when an Android VpnService TUN
// address-family setting (such as IPv6) changed and requires rebuilding the
// VpnService interface instead of hot-reloading.
var ErrTunRestartRequired = errors.New("tun configuration changed: vpn restart required")

// ErrAlreadyRunning is returned by Start while the engine runs: a running
// engine takes a new config through Reload, or is stopped first.
var ErrAlreadyRunning = errors.New("engine is already running")

// Start parses configYAML, applies the managed layer and starts mihomo. It
// is a cold start only: while running it returns ErrAlreadyRunning before
// changing anything (C.Path, the Xray plugin, WireGuard, mihomo). Every
// caller stops first or reloads: Android's VpnService stops the core before
// it starts it on a new TUN, mimox-svc reloads a running TUN, the desktop
// CLI starts once.
func Start(opts Options, configYAML []byte) error {
	mu.Lock()
	defer mu.Unlock()

	if running {
		return ErrAlreadyRunning
	}
	if opts.HomeDir == "" {
		return errors.New("home dir is required")
	}
	if err := os.MkdirAll(opts.HomeDir, 0o700); err != nil {
		return fmt.Errorf("create home dir: %w", err)
	}
	C.SetHomeDir(opts.HomeDir)
	C.SetConfig(filepath.Join(opts.HomeDir, "config.yaml"))

	cfg, err := parse(configYAML)
	if err != nil {
		return err
	}
	sel, err := extractSelections(configYAML)
	if err != nil {
		return err
	}
	if err := applyXray(opts, configYAML); err != nil {
		return err
	}
	wgs := installWireGuardDualStack(cfg, configYAML)
	applyManaged(cfg, opts)
	applySelections(cfg, sel)
	hub.ApplyConfig(cfg)
	applySelections(cfg, sel)
	verified := false
	if shouldVerifyDesktopMixedPort(opts, cfg.General.MixedPort) {
		if err := verifyMixedPort(cfg.General.MixedPort, cfg.Users); err != nil {
			empty, eErr := config.Parse([]byte("mode: direct\n"))
			if eErr == nil {
				empty.General.Tun.Enable = false
				hub.ApplyConfig(empty)
			}
			executor.Shutdown()
			xrayplug.Default.Stop()
			return err
		}
		verified = true
	}

	current = opts
	currentTun = cfg.General.Tun
	activeWGs = wgs
	mixedPortVerified = verified
	running = true
	return nil
}

// Reload re-applies a new config with the options of the last Start: the
// only way a running engine takes a new config.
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
	applyManaged(cfg, current)
	// On Android VpnService (TunFd > 0), changing any TUN field causes mihomo's
	// ReCreateTun to close the existing TunFd and try to reopen that same closed
	// fd. Reject IPv6 TUN topology mismatches explicitly so callers rebuild the
	// VpnService instead of silently drifting out of sync (SPEC §6.1). This is
	// checked before anything runs differently: a rejected reload leaves the
	// Xray plugin, mihomo and WireGuard as they were (runtime contract).
	if current.TunFd > 0 {
		if tunIPv6Changed(currentTun.Inet6Address, cfg.General.Tun.Inet6Address) {
			return ErrTunRestartRequired
		}
		cfg.General.Tun = currentTun
	}
	prevMixed := listener.GetPorts().MixedPort
	verifyDesktopMixed := shouldVerifyDesktopMixedPort(current, cfg.General.MixedPort)
	if verifyDesktopMixed && cfg.General.MixedPort != prevMixed {
		if err := checkMixedPortFree(cfg.General.MixedPort); err != nil {
			return err
		}
	}
	if err := applyXray(current, configYAML); err != nil {
		return err
	}
	wgs := installWireGuardDualStack(cfg, configYAML)
	applySelections(cfg, sel)
	// Keep the managed controller servers running instead of tearing down and
	// recreating them asynchronously on every reload.
	executor.ApplyConfig(cfg, true)
	applySelections(cfg, sel)
	verified := false
	if verifyDesktopMixed {
		if err := verifyMixedPort(cfg.General.MixedPort, cfg.Users); err != nil {
			mixedPortVerified = false
			return err
		}
		verified = true
	}
	activeWGs = wgs
	mixedPortVerified = verified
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
		return coded(fmt.Errorf("xray plugin: %w", err))
	}
	return nil
}

// Failure codes the app turns into a diagnosis (lib/domain/engine_capability.dart).
// They are stable: a code keeps its meaning across versions.
const (
	CodePluginMissing        = "plugin_missing"
	CodePluginIncompatible   = "plugin_incompatible"
	CodePluginVersionUnknown = "plugin_version_unknown"
	CodePortUnavailable      = "local_port_unavailable"
	CodeOutboundInvalid      = "outbound_invalid"
)

// CodedError carries a failure code across the desktop CLI and the Android
// JNI, which pass errors on as text: its text starts with "[code] ", or
// "[code resource] " when it is about one local resource (an address).
type CodedError struct {
	Code     string
	Resource string
	Err      error
}

func (e *CodedError) Error() string {
	head := e.Code
	if e.Resource != "" {
		head += " " + e.Resource
	}
	return "[" + head + "] " + e.Err.Error()
}

func (e *CodedError) Unwrap() error { return e.Err }

// coded gives err the code of the first known failure it carries, if any.
func coded(err error) error {
	var port *xrayplug.PortUnavailableError
	var incompat *xrayplug.VersionIncompatibleError
	switch {
	case errors.Is(err, xrayplug.ErrNoBinary):
		return &CodedError{Code: CodePluginMissing, Err: err}
	case errors.As(err, &incompat):
		return &CodedError{Code: CodePluginIncompatible, Resource: incompat.Found, Err: err}
	case errors.Is(err, xrayplug.ErrPluginVersionUnknown):
		return &CodedError{Code: CodePluginVersionUnknown, Err: err}
	case errors.As(err, &port):
		return &CodedError{Code: CodePortUnavailable, Resource: port.Addr, Err: err}
	case errors.Is(err, xrayplug.ErrOutboundInvalid):
		return &CodedError{Code: CodeOutboundInvalid, Resource: xrayplug.RejectedOutbound(err), Err: err}
	}
	return err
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
	activeWGs = nil
	mixedPortVerified = false
	running = false
}

// Running reports whether Start succeeded and Stop has not been called.
func Running() bool {
	mu.Lock()
	defer mu.Unlock()
	return running
}

// MixedPortOwnershipVerified reports whether the running deployment's
// mixed-port listener ownership was verified at the OS socket level.
// Always false when not running, when mixed-port is 0, on Android/TunFd
// sessions, or on platforms where OS loopback peer-socket lookup is unsupported.
func MixedPortOwnershipVerified() bool {
	mu.Lock()
	defer mu.Unlock()
	return running && mixedPortVerified
}

// Validate parses the config the same way Start would, without applying it.
// It is the in-process equivalent of `mihomo -t` (SPEC §3.9 step ⑧).
func Validate(homeDir string, configYAML []byte) error {
	return ValidateWithXray(homeDir, "", configYAML)
}

// ValidateWithXray is like Validate, but explicitly specifies the Xray binary
// path (needed on Android where libxray.so lives in nativeLibraryDir rather
// than next to os.Executable()). Every static check runs first; the plugin is
// looked for last, so [CodePluginMissing] means the config itself passed and
// only the plugin is missing.
func ValidateWithXray(homeDir, xrayBin string, configYAML []byte) error {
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
	if _, err := extractSelections(configYAML); err != nil {
		return err
	}
	x, err := xrayplug.Extract(configYAML)
	if err != nil {
		return fmt.Errorf("xray plugin: %w", err)
	}
	if xrayBin == "" {
		xrayBin = defaultXrayBin()
	}
	if err := xrayplug.ValidateWithBinary(xrayBin, x); err != nil {
		return coded(fmt.Errorf("xray plugin: %w", err))
	}
	return nil
}

func tunIPv6Changed(prev, next []netip.Prefix) bool {
	if len(prev) != len(next) {
		return true
	}
	for i := range prev {
		if prev[i] != next[i] {
			return true
		}
	}
	return false
}

func defaultXrayBin() string {
	if current.XrayBin != "" {
		return current.XrayBin
	}
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	dir := filepath.Dir(exe)
	for _, name := range []string{"xray.exe", "xray", "libxray.so"} {
		cand := filepath.Join(dir, name)
		if _, err := os.Stat(cand); err == nil {
			return cand
		}
	}
	return ""
}

// CloseConnections closes all active tracked connections and resets cached
// WireGuard dual-stack endpoints so the next connection re-probes A/AAAA on
// the new network (e.g. on Android Wi-Fi <-> cellular switch, SPEC F-RUN-9 / §6.1).
func CloseConnections() {
	ResetWireGuardEndpoints()
	statistic.DefaultManager.Range(func(t statistic.Tracker) bool {
		_ = t.Close()
		return true
	})
}

// ResetWireGuardEndpoints clears cached outer WireGuard endpoints across all
// active dual-stack WireGuard adapters so they re-resolve and re-probe.
func ResetWireGuardEndpoints() {
	mu.Lock()
	wgs := append([]*dualStackWG(nil), activeWGs...)
	mu.Unlock()
	for _, w := range wgs {
		w.ResetEndpoints()
	}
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
		// Match the Android VpnService builder: only attach IPv6 when ipv6 is enabled.
		if cfg.General.IPv6 {
			tun.Inet6Address = []netip.Prefix{androidTun6Prefix}
		} else {
			tun.Inet6Address = nil
		}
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
