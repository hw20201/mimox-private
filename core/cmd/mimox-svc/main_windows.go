// Command mimox-svc is MimoX's restricted privileged Windows service
// (SPEC §6.5.6, M5). It only runs a TUN in front of the user's own core;
// see package svc.
//
//	mimox-svc install -user SID  (elevated) copy to Program Files, register, start
//	mimox-svc uninstall           (elevated) stop, unregister, remove the copy
//	mimox-svc service -user SID   what Windows runs
//	mimox-svc debug   -user SID   the same in a console (development)
package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"path/filepath"
	"strings"
	"time"

	winio "github.com/tailscale/go-winio"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"

	"github.com/seweratian/mimox/core/engine"
	"github.com/seweratian/mimox/core/proxifier"
	msvc "github.com/seweratian/mimox/core/svc"
)

const serviceName = "MimoXSvc"

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	var err error
	switch os.Args[1] {
	case "install":
		err = install(os.Args[2:])
	case "uninstall":
		err = uninstall()
	case "service":
		err = runService(os.Args[2:], false)
	case "debug":
		err = runService(os.Args[2:], true)
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "ERROR", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: mimox-svc install -user SID | uninstall | service -user SID | debug -user SID")
	os.Exit(2)
}

func userFlag(args []string) (string, error) {
	sid, _, err := installFlags(args)
	return sid, err
}

// installFlags: -user SID. (-divert, from the WinDivert engine removed in
// 0.6.8, is still accepted and ignored, so an older app can reinstall.)
func installFlags(args []string) (string, string, error) {
	fs := flag.NewFlagSet("svc", flag.ContinueOnError)
	user := fs.String("user", "", "SID of the user allowed to use the pipe")
	divert := fs.String("divert", "", "ignored")
	if err := fs.Parse(args); err != nil {
		return "", "", err
	}
	if _, err := windows.StringToSid(*user); err != nil || !strings.HasPrefix(*user, "S-1-5-21-") {
		return "", "", fmt.Errorf("-user must be a user SID (S-1-5-21-…), got %q", *user)
	}
	return *user, *divert, nil
}

// installDir is writable only by administrators: a SYSTEM service must not
// run an exe a normal user could replace.
func installDir() string {
	pf := os.Getenv("ProgramFiles")
	if pf == "" {
		pf = `C:\Program Files`
	}
	return filepath.Join(pf, "MimoX")
}

func dataDir() string {
	pd := os.Getenv("ProgramData")
	if pd == "" {
		pd = `C:\ProgramData`
	}
	return filepath.Join(pd, "MimoX", "svc")
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp := dst + ".new"
	out, err := os.Create(tmp)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	if err := out.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, dst)
}

func install(args []string) error {
	sid, _, err := installFlags(args)
	if err != nil {
		return err
	}
	self, err := os.Executable()
	if err != nil {
		return err
	}
	m, err := mgr.Connect()
	if err != nil {
		return fmt.Errorf("connect to the service manager (run elevated): %w", err)
	}
	defer m.Disconnect()
	// Reinstall: stop and remove the old one first.
	if s, err := m.OpenService(serviceName); err == nil {
		stopAndWait(s)
		s.Delete()
		s.Close()
		time.Sleep(500 * time.Millisecond)
	}
	if err := os.MkdirAll(installDir(), 0o755); err != nil {
		return err
	}
	exe := filepath.Join(installDir(), "mimox-svc.exe")
	if err := copyFile(self, exe); err != nil {
		return fmt.Errorf("copy to %s: %w", exe, err)
	}
	// WinDivert (the old process proxy engine) is gone: drop its files.
	for _, f := range []string{"WinDivert.dll", "WinDivert64.sys"} {
		os.Remove(filepath.Join(installDir(), f))
	}
	s, err := m.CreateService(serviceName, exe, mgr.Config{
		DisplayName:  "MimoX TUN service",
		Description:  "Runs MimoX's TUN for the user who installed it. Accepts only a fixed set of commands from that user.",
		StartType:    mgr.StartAutomatic,
		ErrorControl: mgr.ErrorNormal,
	}, "service", "-user", sid)
	if err != nil {
		return err
	}
	defer s.Close()
	// Restart after a crash.
	s.SetRecoveryActions([]mgr.RecoveryAction{
		{Type: mgr.ServiceRestart, Delay: 2 * time.Second},
		{Type: mgr.ServiceRestart, Delay: 5 * time.Second},
		{Type: mgr.NoAction},
	}, 3600)
	if err := s.Start(); err != nil {
		return err
	}
	fmt.Println("OK installed", exe)
	return nil
}

func stopAndWait(s *mgr.Service) {
	st, err := s.Control(svc.Stop)
	if err != nil {
		return
	}
	for i := 0; i < 50 && st.State != svc.Stopped; i++ {
		time.Sleep(100 * time.Millisecond)
		if st, err = s.Query(); err != nil {
			return
		}
	}
}

func uninstall() error {
	m, err := mgr.Connect()
	if err != nil {
		return fmt.Errorf("connect to the service manager (run elevated): %w", err)
	}
	defer m.Disconnect()
	s, err := m.OpenService(serviceName)
	if err != nil {
		return errors.New("not installed")
	}
	stopAndWait(s)
	err = s.Delete()
	s.Close()
	if err != nil {
		return err
	}
	time.Sleep(500 * time.Millisecond)
	for _, f := range []string{"mimox-svc.exe", "WinDivert.dll", "WinDivert64.sys"} {
		os.Remove(filepath.Join(installDir(), f))
	}
	os.Remove(installDir())
	fmt.Println("OK uninstalled")
	return nil
}

// realEngine runs the TUN config in this process (core/engine, TUN allowed).
type realEngine struct{}

func (realEngine) Start(cfg []byte) error {
	return engine.Start(engine.Options{HomeDir: dataDir(), AllowConfigTun: true}, cfg)
}
func (realEngine) Reload(cfg []byte) error { return engine.Reload(cfg) }
func (realEngine) Stop()                   { engine.Stop() }

// realProxy is the process proxy without TUN on Windows Packet Filter
// (core/proxifier, M6c).
type realProxy struct{ e proxifier.Runner }

func pxRules(rs []msvc.Rule) []proxifier.Rule {
	out := make([]proxifier.Rule, 0, len(rs))
	for _, r := range rs {
		out = append(out, proxifier.Rule{Kind: r.Kind, Pattern: r.Pattern, Target: proxifier.Target{Action: r.Action, Port: r.Port}})
	}
	return out
}

func (p *realProxy) Start(r msvc.TunRequest) error {
	cfg := proxifier.Config{CorePort: r.CorePort, User: r.User, Pass: r.Pass, Rules: pxRules(r.Rules)}
	e, err := proxifier.StartNdis(cfg)
	if err != nil {
		return err
	}
	p.e = e
	return nil
}
func (p *realProxy) SetRules(rs []msvc.Rule) {
	if p.e != nil {
		p.e.SetRules(pxRules(rs))
	}
}
func (p *realProxy) Stop() {
	if p.e != nil {
		p.e.Stop()
		p.e = nil
	}
}

// Conns lists the flows the process proxy took over (connections page).
func (p *realProxy) Conns() []msvc.Conn {
	f, ok := p.e.(interface{ Flows() []proxifier.FlowInfo })
	if !ok {
		return nil
	}
	var out []msvc.Conn
	for _, x := range f.Flows() {
		target := "core"
		if x.Target.Action == "listener" && x.Target.Port > 0 {
			target = fmt.Sprintf("core-%d", x.Target.Port)
		}
		network := "tcp"
		if x.Key.Proto == proxifier.ProtoUDP {
			network = "udp"
		}
		out = append(out, msvc.Conn{
			Process: filepath.Base(x.Owner.Path), Path: x.Owner.Path, Host: x.Key.Remote.String(),
			Network: network, Rule: "PROCESS", Payload: filepath.Base(x.Owner.Path), Target: target,
			Up: x.Up, Down: x.Down, Start: x.Started,
		})
		if len(out) >= 500 {
			break
		}
	}
	return out
}

func (p *realProxy) Stats() map[string]int64 {
	if p.e == nil {
		return nil
	}
	return p.e.Stats()
}

func listen(sid string) (*msvc.Handler, func() error, error) {
	if err := os.MkdirAll(dataDir(), 0o700); err != nil {
		return nil, nil, err
	}
	// SYSTEM and Administrators: full; the installing user: read / write.
	sddl := "D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;GRGW;;;" + sid + ")"
	l, err := winio.ListenPipe(msvc.PipeName, &winio.PipeConfig{SecurityDescriptor: sddl})
	if err != nil {
		return nil, nil, fmt.Errorf("pipe: %w", err)
	}
	h := &msvc.Handler{Engine: realEngine{}, Proxy: &realProxy{}, Snapshot: msvc.WindowsSnapshot, Conns: msvc.MihomoConns, NdisReady: ndisReady}
	go h.Serve(l)
	return h, func() error {
		h.Handle(msvc.Request{Cmd: "stop"})
		return l.Close()
	}, nil
}

func runService(args []string, console bool) error {
	sid, err := userFlag(args)
	if err != nil {
		return err
	}
	if f, err := os.OpenFile(filepath.Join(dataDir(), "svc.log"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600); err == nil {
		log.SetOutput(f)
	}
	if console {
		_, closeFn, err := listen(sid)
		if err != nil {
			return err
		}
		fmt.Println("READY", msvc.PipeName)
		// Until stdin closes.
		io.Copy(io.Discard, os.Stdin)
		return closeFn()
	}
	return svc.Run(serviceName, &service{sid: sid})
}

type service struct{ sid string }

func (s *service) Execute(_ []string, req <-chan svc.ChangeRequest, status chan<- svc.Status) (bool, uint32) {
	status <- svc.Status{State: svc.StartPending}
	_, closeFn, err := listen(s.sid)
	if err != nil {
		log.Println("start:", err)
		return true, 1
	}
	status <- svc.Status{State: svc.Running, Accepts: svc.AcceptStop | svc.AcceptShutdown}
	for c := range req {
		switch c.Cmd {
		case svc.Interrogate:
			status <- c.CurrentStatus
		case svc.Stop, svc.Shutdown:
			status <- svc.Status{State: svc.StopPending}
			closeFn()
			return false, 0
		}
	}
	return false, 0
}

// ndisReady: the Windows Packet Filter driver is installed and answers.
func ndisReady() bool {
	_, err := proxifier.NdisVersion()
	return err == nil
}
