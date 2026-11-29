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
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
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
	Listen string `json:"listen"`
	Port   int    `json:"port"`
}

// Validate checks the extracted plugin config (loopback-only inbounds and
// valid ports) without starting Xray.
func Validate(cfg []byte) error {
	if len(cfg) == 0 {
		return nil
	}
	_, err := inboundAddrs(cfg)
	return err
}

// inboundAddrs checks the plugin config and returns the host:port endpoints to
// wait for. Inbounds must be loopback-only: the plugin never opens anything to
// the LAN.
func inboundAddrs(cfg []byte) ([]string, error) {
	var c struct {
		Inbounds []inbound `json:"inbounds"`
	}
	if err := json.Unmarshal(cfg, &c); err != nil {
		return nil, fmt.Errorf("xray config: %w", err)
	}
	addrs := make([]string, 0, len(c.Inbounds))
	for _, in := range c.Inbounds {
		ip := net.ParseIP(in.Listen)
		if ip == nil || !ip.IsLoopback() {
			return nil, fmt.Errorf("xray inbound must listen on loopback, got %q", in.Listen)
		}
		if in.Port <= 0 || in.Port > 65535 {
			return nil, fmt.Errorf("xray inbound has no port")
		}
		addrs = append(addrs, net.JoinHostPort(ip.String(), strconv.Itoa(in.Port)))
	}
	return addrs, nil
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
	done chan struct{}  // closed when the process has exited
	quit chan struct{}  // closed when we stop it on purpose
	tail *tailBuffer    // last lines of output, for error messages
	err  error          // exit error, valid after done
}

// Default is the process-wide supervisor the engine uses.
var Default = &Supervisor{}

// Apply makes the running plugin match cfg (JSON). An empty cfg stops it.
// Same config and a live process: nothing happens. Otherwise the old process
// is stopped (its ports may be reused) and a new one must have every inbound
// listening before Apply returns; if starting the new config fails while an
// older config was running, the old process is restored so active traffic stays
// intact (SPEC §3.9).
func (s *Supervisor) Apply(bin string, cfg []byte) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	if len(cfg) == 0 {
		s.stopLocked()
		s.cfg = nil
		return nil
	}
	addrs, err := inboundAddrs(cfg)
	if err != nil {
		return err
	}
	if s.proc != nil && bin == s.bin && bytes.Equal(cfg, s.cfg) && !s.proc.exited() {
		return nil
	}
	if bin == "" {
		return ErrNoBinary
	}
	if _, err := os.Stat(bin); err != nil {
		return fmt.Errorf("%w (%s)", ErrNoBinary, bin)
	}
	hadPrev := s.proc != nil && len(s.cfg) > 0
	prevBin, prevCfg := s.bin, s.cfg
	s.stopLocked()
	p, err := spawnProcess(bin, cfg, addrs, nil)
	if err != nil {
		if hadPrev {
			if prevAddrs, perr := inboundAddrs(prevCfg); perr == nil {
				if restored, rerr := spawnProcess(prevBin, prevCfg, prevAddrs, nil); rerr == nil {
					s.bin, s.cfg, s.proc = prevBin, prevCfg, restored
					go s.watch(restored, prevAddrs)
					return err
				}
			}
		}
		s.cfg = nil
		return err
	}
	s.bin, s.cfg, s.restarts, s.proc = bin, cfg, 0, p
	go s.watch(p, addrs)
	return nil
}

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

// spawnProcess starts Xray with cfg on stdin and waits for every addr to listen,
// aborting early if quit is closed.
func spawnProcess(bin string, cfg []byte, addrs []string, quit <-chan struct{}) (*process, error) {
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
	for _, addr := range addrs {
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
			c, err := net.DialTimeout("tcp", addr, 300*time.Millisecond)
			if err == nil {
				c.Close()
				break
			}
			if time.Now().After(deadline) {
				_ = cmd.Process.Kill()
				<-p.done
				return nil, fmt.Errorf("xray did not open %s in time: %s", addr, p.tail.String())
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
	log.Infoln("[Xray] plugin started (pid %d, %d node(s))", cmd.Process.Pid, len(addrs))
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
func (s *Supervisor) watch(p *process, addrs []string) {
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
			np, err := spawnProcess(bin, cfg, addrs, p.quit)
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
