// Package xrayplug runs the Xray plugin (SPEC §6.4): one Xray child process
// serves every Xray node, each through its own socks inbound on 127.0.0.1
// with a random account. mihomo reaches the node through a socks5 proxy of
// the same name, so to the rest of the app it is an ordinary node.
//
// The app puts the plugin's Xray config into the mihomo YAML under the
// top-level key [Key]; the engine hands it to [Apply] on every start and
// reload. If Xray exits on its own it is started again with a back-off, and
// the crash is logged, so a killed plugin recovers without the user.
package xrayplug

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/metacubex/mihomo/common/yaml"
	"github.com/metacubex/mihomo/log"
)

// Key is the top-level YAML key that carries the plugin config. The app
// strips it from every source (subscriptions, overrides), so only the app
// itself can ask for an Xray process.
const Key = "x-mimox-xray"

// ErrNoBinary means the build has no Xray plugin.
var ErrNoBinary = errors.New("xray plugin is not installed")

// ErrOutboundInvalid means the Xray binary rejected the config (`xray run -test`).
var ErrOutboundInvalid = errors.New("xray rejected the config")

// rejectedOutbound is how Xray's config loader names the outbound it could
// not build (infra/conf: "failed to build outbound config with tag <tag>"),
// for the tags the app writes (out-N).
var rejectedOutbound = regexp.MustCompile(`failed to build outbound config with tag (out-[0-9]+)(?:\s|$)`)

// RejectedOutbound is the tag of the outbound an [ErrOutboundInvalid]
// rejection names, or "" when Xray rejected the config as a whole (or named
// no outbound of the app's).
func RejectedOutbound(err error) string {
	if !errors.Is(err, ErrOutboundInvalid) {
		return ""
	}
	if m := rejectedOutbound.FindStringSubmatch(err.Error()); m != nil {
		return m[1]
	}
	return ""
}

// PortUnavailableError means a loopback port a new inbound needs cannot be
// listened on (another program holds it, or the OS refuses it).
type PortUnavailableError struct {
	Addr string
	Err  error
}

func (e *PortUnavailableError) Error() string {
	return fmt.Sprintf("xray inbound %s cannot listen: %v", e.Addr, e.Err)
}

func (e *PortUnavailableError) Unwrap() error { return e.Err }

// RestoreError is the failure to bring the previous config back after a new
// one failed to start; it is joined to that first failure, never replaces it.
type RestoreError struct{ Err error }

func (e *RestoreError) Error() string {
	return "restoring the previous xray config failed: " + e.Err.Error()
}

func (e *RestoreError) Unwrap() error { return e.Err }

// locate checks that the plugin binary exists: the one rule Apply and the
// preflight share.
func locate(bin string) error {
	if bin == "" {
		return ErrNoBinary
	}
	if _, err := os.Stat(bin); err != nil {
		return fmt.Errorf("%w (%s)", ErrNoBinary, bin)
	}
	return nil
}

// ReadyTimeout bounds how long Apply waits for every inbound to listen.
var ReadyTimeout = 8 * time.Second

// Extract returns the plugin config (as JSON) from a mihomo YAML, or nil
// when the config has no Xray nodes.
func Extract(configYAML []byte) ([]byte, error) {
	if !bytes.Contains(configYAML, []byte(Key)) {
		return nil, nil
	}
	var raw map[string]any
	if err := yaml.Unmarshal(configYAML, &raw); err != nil {
		return nil, err
	}
	v, ok := raw[Key]
	if !ok || v == nil {
		return nil, nil
	}
	out, err := json.Marshal(v)
	if err != nil {
		return nil, fmt.Errorf("%s: %w", Key, err)
	}
	return out, nil
}

type inbound struct {
	Listen   string `json:"listen"`
	Port     int    `json:"port"`
	Protocol string `json:"protocol"`
	Settings struct {
		Accounts []struct {
			User string `json:"user"`
			Pass string `json:"pass"`
		} `json:"accounts"`
	} `json:"settings"`
}

// endpoint is one inbound the plugin must open: where, and the socks account
// that proves the process answering there is this Xray ([endpoint.answers]).
type endpoint struct {
	Addr, User, Pass string
}

// Validate checks the extracted plugin config (loopback-only inbounds,
// valid ports, and required outbound fields) without starting Xray.
func Validate(cfg []byte) error {
	if len(cfg) == 0 {
		return nil
	}
	if _, err := endpoints(cfg); err != nil {
		return err
	}
	return validateOutbounds(cfg)
}

// ValidateWithBinary is the preflight of a config that is about to run:
// the static checks of [Validate] first, then the plugin must exist
// ([ErrNoBinary]), pass the version check ([ErrPluginIncompatible] fails
// closed; unknown version keeps the compatibility path), and accept the config
// (`xray run -test`, [ErrOutboundInvalid]). For an empty probe config (`{}`),
// an unknown version reports [ErrPluginVersionUnknown] after `xray run -test`
// succeeds so callers can warn while continuing in compatibility mode.
func ValidateWithBinary(bin string, cfg []byte) error {
	if len(cfg) == 0 {
		return nil
	}
	if err := Validate(cfg); err != nil {
		return err
	}
	probe, err := ProbeVersion(bin)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, "run", "-test", "-config", "stdin:")
	cmd.Stdin = bytes.NewReader(cfg)
	var out bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &out
	cmd.Env = append(os.Environ(), "XRAY_LOCATION_ASSET="+os.TempDir())
	configureCmd(cmd)
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(out.String())
		if msg == "" {
			msg = err.Error()
		}
		return fmt.Errorf("%w: %s", ErrOutboundInvalid, msg)
	}
	if probe.Status == VersionUnknown && isEmptyProbe(cfg) {
		return fmt.Errorf("%w (%s)", ErrPluginVersionUnknown, probe.Reason)
	}
	return nil
}

func isEmptyProbe(cfg []byte) bool {
	var c struct {
		Inbounds  []json.RawMessage `json:"inbounds"`
		Outbounds []json.RawMessage `json:"outbounds"`
	}
	return json.Unmarshal(cfg, &c) == nil && len(c.Inbounds) == 0 && len(c.Outbounds) == 0
}

func validateOutbounds(cfg []byte) error {
	var c struct {
		Outbounds []struct {
			Tag            string          `json:"tag"`
			Protocol       string          `json:"protocol"`
			Settings       json.RawMessage `json:"settings"`
			StreamSettings *struct {
				Security        string `json:"security"`
				RealitySettings *struct {
					PublicKey string `json:"publicKey"`
				} `json:"realitySettings"`
			} `json:"streamSettings"`
		} `json:"outbounds"`
	}
	if err := json.Unmarshal(cfg, &c); err != nil {
		return fmt.Errorf("xray outbounds: %w", err)
	}
	for i, o := range c.Outbounds {
		if strings.TrimSpace(o.Protocol) == "" {
			return fmt.Errorf("xray outbound #%d missing protocol", i+1)
		}
		if o.StreamSettings != nil && strings.EqualFold(o.StreamSettings.Security, "reality") {
			if o.StreamSettings.RealitySettings == nil || strings.TrimSpace(o.StreamSettings.RealitySettings.PublicKey) == "" {
				return fmt.Errorf("xray outbound %q reality missing publicKey", o.Tag)
			}
		}
		switch strings.ToLower(o.Protocol) {
		case "vless", "vmess":
			var s struct {
				Vnext []struct {
					Address string `json:"address"`
					Port    int    `json:"port"`
					Users   []struct {
						ID string `json:"id"`
					} `json:"users"`
				} `json:"vnext"`
			}
			if err := json.Unmarshal(o.Settings, &s); err != nil || len(s.Vnext) == 0 {
				return fmt.Errorf("xray %s outbound %q missing vnext", o.Protocol, o.Tag)
			}
			v := s.Vnext[0]
			if strings.TrimSpace(v.Address) == "" || v.Port <= 0 || v.Port > 65535 || len(v.Users) == 0 || strings.TrimSpace(v.Users[0].ID) == "" {
				return fmt.Errorf("xray %s outbound %q missing address, port, or user id", o.Protocol, o.Tag)
			}
		case "trojan":
			var s struct {
				Servers []struct {
					Address  string `json:"address"`
					Port     int    `json:"port"`
					Password string `json:"password"`
				} `json:"servers"`
			}
			if err := json.Unmarshal(o.Settings, &s); err != nil || len(s.Servers) == 0 {
				return fmt.Errorf("xray trojan outbound %q missing servers", o.Tag)
			}
			sv := s.Servers[0]
			if strings.TrimSpace(sv.Address) == "" || sv.Port <= 0 || sv.Port > 65535 || sv.Password == "" {
				return fmt.Errorf("xray trojan outbound %q missing address, port, or password", o.Tag)
			}
		case "shadowsocks":
			var s struct {
				Servers []struct {
					Address  string `json:"address"`
					Port     int    `json:"port"`
					Method   string `json:"method"`
					Password string `json:"password"`
				} `json:"servers"`
			}
			if err := json.Unmarshal(o.Settings, &s); err != nil || len(s.Servers) == 0 {
				return fmt.Errorf("xray shadowsocks outbound %q missing servers", o.Tag)
			}
			sv := s.Servers[0]
			if strings.TrimSpace(sv.Address) == "" || sv.Port <= 0 || sv.Port > 65535 || strings.TrimSpace(sv.Method) == "" || sv.Password == "" {
				return fmt.Errorf("xray shadowsocks outbound %q missing address, port, method, or password", o.Tag)
			}
		case "hysteria":
			var s struct {
				Address string `json:"address"`
				Port    int    `json:"port"`
			}
			if err := json.Unmarshal(o.Settings, &s); err != nil || strings.TrimSpace(s.Address) == "" || s.Port <= 0 || s.Port > 65535 {
				return fmt.Errorf("xray hysteria outbound %q missing address or port", o.Tag)
			}
		case "wireguard":
			var s struct {
				SecretKey string   `json:"secretKey"`
				Address   []string `json:"address"`
				Peers     []struct {
					PublicKey string `json:"publicKey"`
					Endpoint  string `json:"endpoint"`
				} `json:"peers"`
			}
			if err := json.Unmarshal(o.Settings, &s); err != nil || strings.TrimSpace(s.SecretKey) == "" || len(s.Address) == 0 || len(s.Peers) == 0 {
				return fmt.Errorf("xray wireguard outbound %q missing secretKey, address, or peers", o.Tag)
			}
			if strings.TrimSpace(s.Peers[0].PublicKey) == "" || strings.TrimSpace(s.Peers[0].Endpoint) == "" {
				return fmt.Errorf("xray wireguard outbound %q peer missing publicKey or endpoint", o.Tag)
			}
		case "socks", "http":
			var s struct {
				Servers []struct {
					Address string `json:"address"`
					Port    int    `json:"port"`
				} `json:"servers"`
			}
			if err := json.Unmarshal(o.Settings, &s); err != nil || len(s.Servers) == 0 || strings.TrimSpace(s.Servers[0].Address) == "" || s.Servers[0].Port <= 0 || s.Servers[0].Port > 65535 {
				return fmt.Errorf("xray %s outbound %q missing server address or port", o.Protocol, o.Tag)
			}
		}
	}
	return nil
}

// endpoints checks the plugin config and returns the inbounds the process must
// open. Inbounds must be loopback-only (the plugin never opens anything to
// the LAN) socks inbounds with an account, as the app writes them
// (lib/domain/xray.dart xrayPluginConfigWithUdp): the account is how
// [endpoint.answers] tells this Xray from another program on the port.
func endpoints(cfg []byte) ([]endpoint, error) {
	var c struct {
		Inbounds []inbound `json:"inbounds"`
	}
	if err := json.Unmarshal(cfg, &c); err != nil {
		return nil, fmt.Errorf("xray config: %w", err)
	}
	eps := make([]endpoint, 0, len(c.Inbounds))
	for _, in := range c.Inbounds {
		ip := net.ParseIP(in.Listen)
		if ip == nil || !ip.IsLoopback() {
			return nil, fmt.Errorf("xray inbound must listen on loopback, got %q", in.Listen)
		}
		if in.Port <= 0 || in.Port > 65535 {
			return nil, fmt.Errorf("xray inbound has no port")
		}
		addr := net.JoinHostPort(ip.String(), strconv.Itoa(in.Port))
		if !strings.EqualFold(in.Protocol, "socks") {
			return nil, fmt.Errorf("xray inbound %s must be socks, got %q", addr, in.Protocol)
		}
		a := in.Settings.Accounts
		if len(a) != 1 || a[0].User == "" || a[0].Pass == "" || len(a[0].User) > 255 || len(a[0].Pass) > 255 {
			return nil, fmt.Errorf("xray inbound %s needs one socks account with a user and a password", addr)
		}
		eps = append(eps, endpoint{Addr: addr, User: a[0].User, Pass: a[0].Pass})
	}
	return eps, nil
}

// Supervisor owns at most one Xray process.
type Supervisor struct {
	mu   sync.Mutex
	bin  string
	cfg  []byte
	proc *process
	// restarts counts unexpected exits since the last Apply (for tests / UI).
	restarts int
}

type process struct {
	cmd  *exec.Cmd
	done chan struct{} // closed when the process has exited
	quit chan struct{} // closed when we stop it on purpose
	tail *tailBuffer   // last lines of output, for error messages
	err  error         // exit error, valid after done
}

// Default is the process-wide supervisor the engine uses.
var Default = &Supervisor{}

// Apply makes the running plugin match cfg (JSON). An empty cfg stops it.
// Same config and a live process: nothing happens. Otherwise the ports the
// new config adds must be free ([PortUnavailableError]; the old process is
// left running), the old process is stopped (its ports may be reused) and a
// new one must have every inbound listening before Apply returns; if starting
// the new config fails while an older config was running, the old process is
// restored so active traffic stays intact (SPEC §3.9). When that restore
// fails too, both failures are returned ([RestoreError]).
func (s *Supervisor) Apply(bin string, cfg []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	if len(cfg) == 0 {
		s.stopLocked()
		s.cfg = nil
		return nil
	}
	eps, err := endpoints(cfg)
	if err != nil {
		return err
	}
	if s.proc != nil && bin == s.bin && bytes.Equal(cfg, s.cfg) && !s.proc.exited() {
		return nil
	}
	if _, err := ProbeVersion(bin); err != nil {
		return err
	}
	hadPrev := s.proc != nil && len(s.cfg) > 0
	prevBin, prevCfg := s.bin, s.cfg
	var prevEps, held []endpoint
	if hadPrev {
		prevEps, _ = endpoints(prevCfg) // accepted when it was applied
		// Only a live process holds its ports: once it has exited another
		// program may have taken them.
		if !s.proc.exited() {
			held = prevEps
		}
	}
	if err := checkListen(eps, held); err != nil {
		return err
	}
	beforeSpawn()
	s.stopLocked()
	p, err := spawnProcess(bin, cfg, eps, nil)
	if err != nil {
		// The new process is gone. A port it could not have is one another
		// program took after checkListen: reported as such, with the start
		// failure kept.
		if perr := checkListen(eps, nil); perr != nil {
			err = errors.Join(perr, err)
		}
		if hadPrev {
			restored, rerr := spawnProcess(prevBin, prevCfg, prevEps, nil)
			if rerr == nil {
				s.bin, s.cfg, s.proc = prevBin, prevCfg, restored
				go s.watch(restored, prevEps)
				return err
			}
			err = errors.Join(err, &RestoreError{Err: rerr})
		}
		s.cfg = nil
		return err
	}
	s.bin, s.cfg, s.restarts, s.proc = bin, cfg, 0, p
	go s.watch(p, eps)
	return nil
}

// beforeSpawn runs between the port check and the start (tests take a port
// there).
var beforeSpawn = func() {}

// Stop ends the plugin process, if any.
func (s *Supervisor) Stop() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.stopLocked()
	s.cfg = nil
}

// Running reports whether an Xray process is alive.
func (s *Supervisor) Running() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.proc != nil && !s.proc.exited()
}

// Restarts is how many times the plugin had to be started again since the
// last Apply.
func (s *Supervisor) Restarts() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.restarts
}

// Pid of the running plugin process, or 0.
func (s *Supervisor) Pid() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.proc == nil || s.proc.exited() {
		return 0
	}
	return s.proc.cmd.Process.Pid
}

func (s *Supervisor) stopLocked() {
	p := s.proc
	if p == nil {
		return
	}
	s.proc = nil
	close(p.quit)
	_ = p.cmd.Process.Kill()
	select {
	case <-p.done:
	case <-time.After(3 * time.Second):
	}
}

func (p *process) exited() bool {
	select {
	case <-p.done:
		return true
	default:
		return false
	}
}

// checkListen listens once on each endpoint the running process does not
// hold ([held]) and releases it, so a port another program took since the
// app chose it is reported before the running process is stopped. Xray can
// still lose such a port in the moment before it binds; Apply checks again
// after a failed start.
func checkListen(eps, held []endpoint) error {
	own := make(map[string]bool, len(held))
	for _, e := range held {
		own[e.Addr] = true
	}
	for _, e := range eps {
		if own[e.Addr] {
			continue
		}
		l, err := net.Listen("tcp", e.Addr)
		if err != nil {
			return &PortUnavailableError{Addr: e.Addr, Err: err}
		}
		_ = l.Close()
	}
	return nil
}

// answers reports whether this Xray is the one listening at e. A connection
// alone may be another program's: the SOCKS5 username/password handshake
// (RFC 1928, 1929) must succeed with the inbound's account ([endpoints]).
func (e endpoint) answers() bool {
	c, err := net.DialTimeout("tcp", e.Addr, 300*time.Millisecond)
	if err != nil {
		return false
	}
	defer c.Close()
	_ = c.SetDeadline(time.Now().Add(time.Second))
	var r [2]byte
	if _, err := c.Write([]byte{5, 1, 2}); err != nil {
		return false
	}
	if _, err := io.ReadFull(c, r[:]); err != nil || r != [2]byte{5, 2} {
		return false
	}
	auth := append([]byte{1, byte(len(e.User))}, e.User...)
	auth = append(append(auth, byte(len(e.Pass))), e.Pass...)
	if _, err := c.Write(auth); err != nil {
		return false
	}
	_, err = io.ReadFull(c, r[:])
	return err == nil && r == [2]byte{1, 0}
}

// spawnProcess starts Xray with cfg on stdin and waits until it answers on
// every endpoint ([endpoint.answers]), aborting early if quit is closed.
func spawnProcess(bin string, cfg []byte, eps []endpoint, quit <-chan struct{}) (*process, error) {
	cmd := exec.Command(bin, "run", "-config", "stdin:")
	cmd.Stdin = bytes.NewReader(cfg)
	tail := &tailBuffer{max: 30}
	cmd.Stdout = tail
	cmd.Stderr = tail
	cmd.Env = append(os.Environ(), "XRAY_LOCATION_ASSET="+os.TempDir())
	configureCmd(cmd)
	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("start xray: %w", err)
	}
	afterStart(cmd)
	p := &process{cmd: cmd, done: make(chan struct{}), quit: make(chan struct{}), tail: tail}
	go func() {
		p.err = cmd.Wait()
		close(p.done)
	}()

	deadline := time.Now().Add(ReadyTimeout)
	for _, e := range eps {
		for {
			select {
			case <-quit:
				_ = cmd.Process.Kill()
				<-p.done
				return nil, errors.New("xray start cancelled")
			default:
			}
			if p.exited() {
				return nil, fmt.Errorf("xray exited: %s", p.reason())
			}
			if e.answers() {
				break
			}
			if time.Now().After(deadline) {
				_ = cmd.Process.Kill()
				<-p.done
				return nil, fmt.Errorf("xray did not open %s in time: %s", e.Addr, p.tail.String())
			}
			select {
			case <-quit:
				_ = cmd.Process.Kill()
				<-p.done
				return nil, errors.New("xray start cancelled")
			case <-time.After(50 * time.Millisecond):
			}
		}
	}
	if p.exited() {
		return nil, fmt.Errorf("xray exited: %s", p.reason())
	}
	log.Infoln("[Xray] plugin started (pid %d, %d node(s))", cmd.Process.Pid, len(eps))
	return p, nil
}

func (p *process) reason() string {
	t := strings.TrimSpace(p.tail.String())
	if t == "" && p.err != nil {
		return p.err.Error()
	}
	return t
}

// watch restarts the process when it dies on its own, with a back-off that
// resets once it has stayed up for a while.
func (s *Supervisor) watch(p *process, eps []endpoint) {
	backoff := 500 * time.Millisecond
	for {
		started := time.Now()
		select {
		case <-p.quit:
			return
		case <-p.done:
		}
		select {
		case <-p.quit:
			return
		default:
		}
		log.Warnln("[Xray] plugin exited unexpectedly: %s; restarting", p.reason())
		if time.Since(started) > 30*time.Second {
			backoff = 500 * time.Millisecond
		}
		for {
			select {
			case <-p.quit:
				return
			case <-time.After(backoff):
			}
			if backoff < 10*time.Second {
				backoff *= 2
			}
			s.mu.Lock()
			if s.proc != p {
				s.mu.Unlock()
				return
			}
			bin, cfg := s.bin, append([]byte(nil), s.cfg...)
			s.mu.Unlock()

			// Spawn outside s.mu so Stop() / Apply() never stall for ReadyTimeout.
			np, err := spawnProcess(bin, cfg, eps, p.quit)
			if err != nil {
				select {
				case <-p.quit:
					return
				default:
				}
				log.Errorln("[Xray] restart failed: %v", err)
				continue
			}
			s.mu.Lock()
			if s.proc != p {
				s.mu.Unlock()
				_ = np.cmd.Process.Kill()
				<-np.done
				return
			}
			// The new process inherits the quit channel of the slot.
			np.quit = p.quit
			s.proc = np
			s.restarts++
			s.mu.Unlock()
			p = np
			break
		}
	}
}

// tailBuffer keeps the last lines Xray printed and forwards them to the log.
type tailBuffer struct {
	mu    sync.Mutex
	max   int
	lines []string
	part  []byte
}

func (t *tailBuffer) Write(b []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.part = append(t.part, b...)
	for {
		i := bytes.IndexByte(t.part, '\n')
		if i < 0 {
			break
		}
		line := strings.TrimRight(string(t.part[:i]), "\r")
		t.part = t.part[i+1:]
		if line == "" {
			continue
		}
		log.Debugln("[Xray] %s", line)
		t.lines = append(t.lines, line)
		if len(t.lines) > t.max {
			t.lines = t.lines[1:]
		}
	}
	return len(b), nil
}

func (t *tailBuffer) String() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return strings.Join(t.lines, "\n")
}
