package engine

import (
	"bufio"
	"encoding/base64"
	"errors"
	"fmt"
	"net"
	"strings"
	"time"

	"github.com/metacubex/mihomo/component/auth"
	"github.com/metacubex/mihomo/listener"
)

const mixedProbeTimeout = 2 * time.Second

// ErrMixedPortOwnerUnsupported is returned when OS-level mixed-port socket
// ownership verification is requested on a platform that does not support it
// (e.g. Android or macOS). Unchecked ownership is never reported as verified.
var ErrMixedPortOwnerUnsupported = errors.New("mixed-port socket ownership verification is unsupported on this platform")

// mixedPortOwnerSupported defaults to the compile-time platform capability;
// overridden only in tests to exercise unsupported-platform semantics.
var mixedPortOwnerSupported = mixedPortOwnershipSupported

func shouldVerifyDesktopMixedPort(opts Options, mixedPort int) bool {
	return mixedPortOwnerSupported && opts.TunFd <= 0 && mixedPort > 0
}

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

// verifyMixedPort runs strictly AFTER ApplyConfig (mihomo's single config
// entry point for authentication, routing, and listeners) on platforms that
// support OS-level loopback peer-socket owner lookup (Windows and non-Android
// Linux). On unsupported platforms it returns ErrMixedPortOwnerUnsupported and
// never reports unchecked ownership as verified.
func verifyMixedPort(port int, users []auth.AuthUser) error {
	if !mixedPortOwnerSupported {
		return ErrMixedPortOwnerUnsupported
	}
	if got := listener.GetPorts().MixedPort; got != port {
		return portUnavailableError(port, fmt.Errorf("listener not bound (active mixed-port=%d)", got))
	}
	if err := probeMixedPortOwner(port, users); err != nil {
		return portUnavailableError(port, err)
	}
	return nil
}

// probeMixedPortOwner dials 127.0.0.1:port over IPv4 loopback, verifies via
// the OS kernel TCP table that the peer socket accepting our connection belongs
// to this core process (not an external proxy occupying or sharing the port),
// and completes an HTTP CONNECT (:0) handshake using the applied credentials.
func probeMixedPortOwner(port int, users []auth.AuthUser) error {
	if !mixedPortOwnerSupported {
		return ErrMixedPortOwnerUnsupported
	}
	addr := fmt.Sprintf("127.0.0.1:%d", port)
	conn, err := net.DialTimeout("tcp4", addr, mixedProbeTimeout)
	if err != nil {
		return fmt.Errorf("connect probe failed: %w", err)
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(mixedProbeTimeout))

	localAddr, ok := conn.LocalAddr().(*net.TCPAddr)
	if !ok {
		return errors.New("probe local address is not TCP")
	}

	// Verify peer socket ownership BEFORE sending bytes while the server side
	// is parked waiting for the first byte and guaranteed ESTABLISHED.
	if err := verifyLoopbackPeerOwner(uint16(port), uint16(localAddr.Port)); err != nil {
		return err
	}

	var req strings.Builder
	req.WriteString("CONNECT :0 HTTP/1.1\r\nHost: :0\r\n")
	if len(users) > 0 {
		cred := users[0].User + ":" + users[0].Pass
		req.WriteString("Proxy-Authorization: Basic ")
		req.WriteString(base64.StdEncoding.EncodeToString([]byte(cred)))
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
	return nil
}
