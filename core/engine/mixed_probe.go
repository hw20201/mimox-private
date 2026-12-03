package engine

import (
	"bufio"
	"encoding/base64"
	"errors"
	"fmt"
	"net"
	"strings"
	"time"

	"github.com/metacubex/mihomo/listener"
	"github.com/metacubex/mihomo/log"
)

const mixedProbeTimeout = 2 * time.Second

func portUnavailableError(port int, err error) error {
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	return &CodedError{
		Code:     CodePortUnavailable,
		Resource: addr,
		Err:      fmt.Errorf("mihomo mixed-port %s cannot listen: %w", addr, err),
	}
}

// checkMixedPortFree checks that 127.0.0.1:port can be bound before Reload
// tears down the running listeners when switching to a different mixed-port.
func checkMixedPortFree(port int) error {
	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		return portUnavailableError(port, err)
	}
	_ = ln.Close()
	return nil
}

// verifyMixedPort proves that 127.0.0.1:port is both bound by mihomo's mixed
// listener and actually owned by this core instance (not an external process
// or another proxy sharing or occupying the port).
func verifyMixedPort(port int, auth []string) error {
	if got := listener.GetPorts().MixedPort; got != port {
		return portUnavailableError(port, fmt.Errorf("listener not bound (active mixed-port=%d)", got))
	}
	if err := probeMixedPortOwner(port, auth); err != nil {
		return portUnavailableError(port, err)
	}
	return nil
}

// probeMixedPortOwner dials 127.0.0.1:port, sends an HTTP CONNECT with an
// empty host (:0) so mihomo's tunnel rejects the metadata immediately before
// DNS/rules/outbounds, and waits for THIS process's own log subscription to
// report that exact kernel-assigned ephemeral SrcPort on DEFAULT-MIXED:port.
// Because log.Warnln publishes to log.Subscribe() regardless of log-level
// (even silent), and no other OS process can observe our ephemeral SrcPort
// inside our process's log stream, this unforgeably proves local ownership.
func probeMixedPortOwner(port int, auth []string) error {
	sub := log.Subscribe()
	defer log.UnSubscribe(sub)

	addr := fmt.Sprintf("127.0.0.1:%d", port)
	conn, err := net.DialTimeout("tcp", addr, mixedProbeTimeout)
	if err != nil {
		return fmt.Errorf("connect probe failed: %w", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(mixedProbeTimeout))

	localAddr, ok := conn.LocalAddr().(*net.TCPAddr)
	if !ok {
		return errors.New("probe local address is not TCP")
	}

	var req strings.Builder
	req.WriteString("CONNECT :0 HTTP/1.1\r\nHost: :0\r\n")
	if len(auth) > 0 && auth[0] != "" {
		req.WriteString("Proxy-Authorization: Basic ")
		req.WriteString(base64.StdEncoding.EncodeToString([]byte(auth[0])))
		req.WriteString("\r\n")
	}
	req.WriteString("\r\n")
	if _, err := conn.Write([]byte(req.String())); err != nil {
		return fmt.Errorf("write probe failed: %w", err)
	}

	statusLine, err := bufio.NewReader(conn).ReadString('\n')
	if err != nil {
		return fmt.Errorf("read probe response failed: %w", err)
	}
	if !strings.HasPrefix(statusLine, "HTTP/1.1 200") && !strings.HasPrefix(statusLine, "HTTP/1.0 200") {
		return fmt.Errorf("unexpected probe response: %q", strings.TrimSpace(statusLine))
	}

	wantSrc := fmt.Sprintf("SrcPort:%#v", uint16(localAddr.Port))
	wantIn := fmt.Sprintf("InPort:%#v", uint16(port))
	const wantName = `InName:"DEFAULT-MIXED"`

	timer := time.NewTimer(mixedProbeTimeout)
	defer timer.Stop()
	for {
		select {
		case ev, ok := <-sub:
			if !ok {
				return errors.New("log stream closed before ownership confirmed")
			}
			if strings.Contains(ev.Payload, "[Metadata] not valid:") &&
				strings.Contains(ev.Payload, wantSrc) &&
				strings.Contains(ev.Payload, wantIn) &&
				strings.Contains(ev.Payload, wantName) {
				return nil
			}
		case <-timer.C:
			return errors.New("listener did not match this core instance")
		}
	}
}
