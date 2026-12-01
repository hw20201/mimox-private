// Command mimox-core is the desktop core process (SPEC §6.2).
//
//	mimox-core run      -home DIR -config FILE [-controller 127.0.0.1:0] [-secret S] [-tun] [-xray PATH]
//	mimox-core validate -home DIR -config FILE
//	mimox-core version
//	mimox-core call     -in REQUEST.json -out RESPONSE.json   (script override, backup seal/open)
//	mimox-core sysproxy set     -server 127.0.0.1:7890 -backup FILE [-bypass LIST]
//	mimox-core sysproxy restore -backup FILE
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
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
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
	instID := fs.String("instance-id", "", "optional core instance identity for authenticated watchdog")
	depID := fs.String("deployment-id", "", "optional active deployment id for authenticated watchdog")
	leaseID := fs.String("lease-id", "", "optional active session lease id for authenticated watchdog")
	healthListen := fs.String("health-listen", "127.0.0.1:0", "loopback listen address for authenticated /health endpoint")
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

	// P1-05 / AUD-06: Bind the authenticated loopback health listener BEFORE
	// starting Mihomo so a listen failure fails cleanly with zero side effects
	// and NEVER emits READY!
	healthLn, healthErr := net.Listen("tcp", *healthListen)
	if healthErr != nil && *instID != "" {
		return fmt.Errorf("failed to start authenticated health endpoint on %s: %w", *healthListen, healthErr)
	}
	if err := engine.Start(engine.Options{
		HomeDir:        *home,
		ControllerAddr: addr,
		Secret:         *secret,
		AllowConfigTun: *tun,
		XrayBin:        *xray,
	}, buf); err != nil {
		if healthLn != nil {
			_ = healthLn.Close()
		}
		return err
	}

	var metaMu sync.RWMutex
	curInstID := *instID
	if curInstID == "" {
		curInstID = fmt.Sprintf("core-%d", os.Getpid())
	}
	curDepID := *depID
	curLeaseID := *leaseID
	sum := sha256.Sum256(buf)
	curCfgHash := hex.EncodeToString(sum[:])

	var healthSrv *http.Server
	healthFatal := make(chan error, 1)
	if healthErr == nil {
		mux := http.NewServeMux()
		expectedAuth := "Bearer " + *secret
		mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
			if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte(expectedAuth)) != 1 {
				http.Error(w, "unauthorized", http.StatusUnauthorized)
				return
			}
			metaMu.RLock()
			payload := map[string]any{
				"ok":            engine.Running(),
				"app":           "mimox-core",
				"running":       engine.Running(),
				"instance_id":   curInstID,
				"deployment_id": curDepID,
				"lease_id":      curLeaseID,
				"config_hash":   curCfgHash,
				"pid":           os.Getpid(),
			}
			metaMu.RUnlock()
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(payload)
		})
		healthSrv = &http.Server{Handler: mux}
		go func() {
			if err := healthSrv.Serve(healthLn); err != nil && err != http.ErrServerClosed {
				healthFatal <- err
			}
		}()
		if *instID != "" {
			fmt.Printf("HEALTH %s %s\n", healthLn.Addr().String(), curInstID)
		}
	}
	fmt.Println("READY", addr)

	done := make(chan struct{})
	go func() {
		// stdin is a line protocol: "RELOAD <path>" → "RELOADED" | "ERROR <msg>".
		// EOF means the parent app exited or crashed.
		sc := bufio.NewScanner(os.Stdin)
		for sc.Scan() {
			line := strings.TrimSpace(sc.Text())
			// "PING#<id>": identity-bound liveness check returning PID (runtime-contract §4).
			if id, ok := strings.CutPrefix(line, "PING#"); ok {
				fmt.Printf("PONG#%s %d\n", strings.TrimSpace(id), os.Getpid())
				continue
			}
			// "META <deploymentId> <configHash> [leaseId]": update authenticated health metadata (P1-05 / AUD-06).
			if rest, ok := strings.CutPrefix(line, "META "); ok {
				parts := strings.Fields(rest)
				metaMu.Lock()
				if len(parts) >= 1 {
					curDepID = parts[0]
				}
				if len(parts) >= 2 {
					curCfgHash = parts[1]
				}
				if len(parts) >= 3 {
					curLeaseID = parts[2]
				}
				metaMu.Unlock()
				continue
			}
			// "RELOAD#<id> <path>": the reply carries the id, so the app
			// matches it to its request even after one timed out.
			if rest, ok := strings.CutPrefix(line, "RELOAD#"); ok {
				id, path, _ := strings.Cut(rest, " ")
				newHash, err := reloadWithHash(path)
				if err != nil {
					fmt.Println("ERROR#"+id, strings.ReplaceAll(err.Error(), "\n", " "))
				} else {
					metaMu.Lock()
					curCfgHash = newHash
					metaMu.Unlock()
					fmt.Println("RELOADED#" + id)
				}
				continue
			}
			if path, ok := strings.CutPrefix(line, "RELOAD "); ok {
				newHash, err := reloadWithHash(path)
				if err != nil {
					fmt.Println("ERROR", strings.ReplaceAll(err.Error(), "\n", " "))
				} else {
					metaMu.Lock()
					curCfgHash = newHash
					metaMu.Unlock()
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
	case err := <-healthFatal:
		engine.Stop()
		return fmt.Errorf("authenticated health endpoint terminated unexpectedly: %w", err)
	}
	if healthSrv != nil {
		_ = healthSrv.Close()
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

func reloadWithHash(path string) (string, error) {
	buf, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	if err := engine.Reload(buf); err != nil {
		return "", err
	}
	sum := sha256.Sum256(buf)
	return hex.EncodeToString(sum[:]), nil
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
	backup := fs.String("backup", "", "backup file")
	jsonOut := fs.Bool("json", false, "emit structured JSON report")
	force := fs.Bool("force", false, "force restore original settings even on external modification")
	_ = fs.Parse(args[1:])

	switch args[0] {
	case "set":
		if *server == "" || *backup == "" {
			return fmt.Errorf("-server and -backup are required")
		}
		rep, err := sysproxy.SetWithReport(*server, *bypass, *backup, "", *force)
		if *jsonOut {
			out, _ := json.Marshal(rep)
			fmt.Println(string(out))
			if err != nil {
				return err
			}
			return nil
		}
		if err != nil {
			return err
		}
		if rep.Classification == sysproxy.ClassExternallyModified {
			return sysproxy.ErrExternalModified
		}
		if rep.Classification == sysproxy.ClassUnknown {
			return sysproxy.ErrOwnershipUnknown
		}
	case "restore":
		if *backup == "" {
			return fmt.Errorf("-backup is required")
		}
		rep, err := sysproxy.RestoreWithReport(*backup, *force)
		if *jsonOut {
			out, _ := json.Marshal(rep)
			fmt.Println(string(out))
			if err != nil {
				return err
			}
			return nil
		}
		if err != nil {
			return err
		}
		if rep.Classification == sysproxy.ClassExternallyModified {
			return sysproxy.ErrExternalModified
		}
		if rep.Classification == sysproxy.ClassUnknown {
			return sysproxy.ErrOwnershipUnknown
		}
	case "inspect":
		if *backup == "" {
			return fmt.Errorf("-backup is required")
		}
		rep, err := sysproxy.Inspect(*backup)
		out, _ := json.Marshal(rep)
		fmt.Println(string(out))
		return err
	case "get":
		s, err := sysproxy.Get()
		if err != nil {
			return err
		}
		out, _ := json.Marshal(s)
		fmt.Println(string(out))
		return nil
	default:
		usage()
	}
	fmt.Println("OK")
	return nil
}
