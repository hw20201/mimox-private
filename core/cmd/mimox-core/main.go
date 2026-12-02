// Command mimox-core is the desktop core process (SPEC §6.2).
//
//	mimox-core run      -home DIR -config FILE [-controller 127.0.0.1:0] [-secret S] [-tun] [-xray PATH]
//	mimox-core validate -home DIR -config FILE
//	mimox-core version
//	mimox-core call     -in REQUEST.json -out RESPONSE.json   (script override, backup seal/open)
//	mimox-core sysproxy set     -server 127.0.0.1:7890 -backup FILE [-bypass LIST]
//	mimox-core sysproxy restore -backup FILE    (prints {"outcome":...} then OK)
//	mimox-core sysproxy status  -backup FILE    (prints ownership JSON or null)
//	mimox-core sysproxy repair  -backup FILE -mode original|keep
//	mimox-core sysproxy observe -backup FILE   (read only: settings + ownership JSON)
//	mimox-core sysproxy get
//	mimox-core svc '<json>'   one command to mimox-svc (TUN service, M5)
//	mimox-core procs [-icons] running programs as JSON (process picker)
//	mimox-core apps           installed programs and games as JSON (app picker)
//	mimox-core whoami         the current user's SID
//
// `run` prints one line `READY <controller-addr>` on stdout once mihomo is up,
// then reads commands from stdin (`RELOAD <path>` → `RELOADED` | `ERROR <msg>`)
// until stdin is closed (the parent app exited or crashed) or it receives an
// interrupt. Reloads go through engine.Reload so the managed layer always applies.
package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"

	"github.com/sirupsen/logrus"

	"github.com/seweratian/mimox/core/engine"
	"github.com/seweratian/mimox/core/sysproxy"
	"github.com/seweratian/mimox/core/tools"
)

func main() {
	// mihomo logs to stdout by default; stdout is our protocol channel
	// (READY / ERROR / OK lines), so logs go to stderr.
	logrus.SetOutput(os.Stderr)
	if len(os.Args) < 2 {
		usage()
	}
	var err error
	switch os.Args[1] {
	case "run":
		err = cmdRun(os.Args[2:])
	case "validate":
		err = cmdValidate(os.Args[2:])
	case "call":
		fs := flag.NewFlagSet("call", flag.ExitOnError)
		in := fs.String("in", "", "request file")
		out := fs.String("out", "", "response file")
		_ = fs.Parse(os.Args[2:])
		err = tools.CallFiles(*in, *out)
		if err == nil {
			fmt.Println("OK")
		}
	case "version":
		fmt.Println(engine.Version())
	case "sysproxy":
		err = cmdSysproxy(os.Args[2:])
	case "svc":
		err = cmdSvc(os.Args[2:])
	case "procs":
		err = cmdProcs(os.Args[2:])
	case "apps":
		err = cmdApps()
	case "whoami":
		err = cmdWhoami()
	default:
		usage()
	}
	if err != nil {
		fmt.Println("ERROR", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: mimox-core run|validate|call|version|sysproxy|svc|procs|apps|whoami ...")
	os.Exit(2)
}

func cmdRun(args []string) error {
	fs := flag.NewFlagSet("run", flag.ExitOnError)
	home := fs.String("home", "", "mihomo home dir")
	cfgPath := fs.String("config", "", "config file")
	ctl := fs.String("controller", "127.0.0.1:0", "loopback controller address; port 0 picks a free port")
	secret := fs.String("secret", "", "controller secret (required)")
	tun := fs.Bool("tun", false, "keep the config's tun section (service mode)")
	xray := fs.String("xray", "", "Xray plugin executable (default: xray.exe next to mimox-core)")
	_ = fs.Parse(args)
	if *xray == "" {
		*xray = defaultXray()
	}

	if *secret == "" {
		return fmt.Errorf("-secret is required")
	}
	addr, err := resolveLoopback(*ctl)
	if err != nil {
		return err
	}
	buf, err := os.ReadFile(*cfgPath)
	if err != nil {
		return err
	}
	if err := engine.Start(engine.Options{
		HomeDir:        *home,
		ControllerAddr: addr,
		Secret:         *secret,
		AllowConfigTun: *tun,
		XrayBin:        *xray,
	}, buf); err != nil {
		return err
	}
	fmt.Println("READY", addr)

	done := make(chan struct{})
	go func() {
		// stdin is a line protocol: "RELOAD <path>" → "RELOADED" | "ERROR <msg>".
		// EOF means the parent app exited or crashed.
		sc := bufio.NewScanner(os.Stdin)
		for sc.Scan() {
			line := strings.TrimSpace(sc.Text())
			// "RELOAD#<id> <path>": the reply carries the id, so the app
			// matches it to its request even after one timed out.
			if rest, ok := strings.CutPrefix(line, "RELOAD#"); ok {
				id, path, _ := strings.Cut(rest, " ")
				if err := reload(path); err != nil {
					fmt.Println("ERROR#"+id, strings.ReplaceAll(err.Error(), "\n", " "))
				} else {
					fmt.Println("RELOADED#" + id)
				}
				continue
			}
			if path, ok := strings.CutPrefix(line, "RELOAD "); ok {
				if err := reload(path); err != nil {
					fmt.Println("ERROR", strings.ReplaceAll(err.Error(), "\n", " "))
				} else {
					fmt.Println("RELOADED")
				}
			}
		}
		close(done)
	}()
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt, syscall.SIGTERM)
	select {
	case <-done:
	case <-sig:
	}
	engine.Stop()
	return nil
}

// defaultXray is the plugin shipped next to this executable, if any.
func defaultXray() string {
	exe, err := os.Executable()
	if err != nil {
		return ""
	}
	name := "xray"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	p := filepath.Join(filepath.Dir(exe), name)
	if _, err := os.Stat(p); err != nil {
		return ""
	}
	return p
}

func reload(path string) error {
	buf, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	return engine.Reload(buf)
}

// resolveLoopback refuses non-loopback hosts and turns port 0 into a free port.
func resolveLoopback(addr string) (string, error) {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return "", err
	}
	ip := net.ParseIP(host)
	if ip == nil || !ip.IsLoopback() {
		return "", fmt.Errorf("controller must listen on loopback, got %q", host)
	}
	if port != "0" {
		return addr, nil
	}
	l, err := net.Listen("tcp", net.JoinHostPort(host, "0"))
	if err != nil {
		return "", err
	}
	defer l.Close()
	return l.Addr().String(), nil
}

func cmdValidate(args []string) error {
	fs := flag.NewFlagSet("validate", flag.ExitOnError)
	home := fs.String("home", "", "mihomo home dir")
	cfgPath := fs.String("config", "", "config file")
	xray := fs.String("xray", "", "Xray plugin executable (default: xray next to mimox-core)")
	_ = fs.Parse(args)
	if *xray == "" {
		*xray = defaultXray()
	}
	buf, err := os.ReadFile(*cfgPath)
	if err != nil {
		return err
	}
	if err := engine.ValidateWithXray(*home, *xray, buf); err != nil {
		return err
	}
	fmt.Println("OK")
	return nil
}

func cmdSysproxy(args []string) error {
	if len(args) < 1 {
		usage()
	}
	fs := flag.NewFlagSet("sysproxy", flag.ExitOnError)
	server := fs.String("server", "", "host:port")
	bypass := fs.String("bypass", "", "bypass list")
	backup := fs.String("backup", "", "receipt file (formerly: backup)")
	mode := fs.String("mode", "", "repair: original | keep")
	_ = fs.Parse(args[1:])

	st := sysproxy.OS
	if st == nil {
		return sysproxy.ErrUnsupported
	}
	if args[0] != "get" && *backup == "" {
		return fmt.Errorf("-backup is required")
	}
	printJSON := func(v any) {
		out, _ := json.Marshal(v)
		fmt.Println(string(out))
	}
	switch args[0] {
	case "set":
		if *server == "" {
			return fmt.Errorf("-server is required")
		}
		if err := sysproxy.Set(st, *server, *bypass, *backup); err != nil {
			return err
		}
	case "restore":
		res, err := sysproxy.Restore(st, *backup)
		if err != nil {
			return err
		}
		printJSON(res)
	case "repair":
		if *mode != "original" && *mode != "keep" {
			return fmt.Errorf("-mode must be original or keep")
		}
		res, err := sysproxy.Repair(st, *backup, *mode == "original")
		if err != nil {
			return err
		}
		printJSON(res)
	case "status":
		own, err := sysproxy.Status(st, *backup)
		if err != nil {
			return err
		}
		printJSON(own)
	case "observe":
		o, err := sysproxy.Observe(st, *backup)
		if err != nil {
			return err
		}
		printJSON(o)
	case "get":
		s, err := sysproxy.Get()
		if err != nil {
			return err
		}
		printJSON(s)
		return nil
	default:
		usage()
	}
	fmt.Println("OK")
	return nil
}
