// Package wgbridge isolates all Mihomo public API dependencies for MimoX's
// standalone wgcore WireGuard tunnel. Upgrading Mihomo only requires checking
// public API compatibility in this thin bridge package.
package wgbridge

import (
	"context"
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"

	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/common/structure"
	"github.com/metacubex/mihomo/component/dialer"
	"github.com/metacubex/mihomo/component/proxydialer"
	"github.com/metacubex/mihomo/component/resolver"
	"github.com/metacubex/mihomo/component/slowdown"
	C "github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/log"

	"github.com/seweratian/mimox/core/wgcore"
)

// Bridge adapts wgcore.Tunnel to Mihomo's C.ProxyAdapter and outbound.ProxyAdapter
// interfaces without modifying or forking Mihomo.
type Bridge struct {
	*outbound.Base
	tunnel      *wgcore.Tunnel
	dialerProxy string
}

var (
	_ C.ProxyAdapter        = (*Bridge)(nil)
	_ outbound.ProxyAdapter = (*Bridge)(nil)
)

// NewSinglePeer builds a Bridge from Mihomo's exported WireGuardOption.
// It supports both legacy top-level single-peer fields and single-entry Peers,
// and explicitly returns wgcore.ErrUnsupportedOption for any option outside P0
// scope (multi-peer, AmneziaWG, RemoteDnsResolve/Dns, RefreshServerIPInterval,
// gVisor IPStack, or domain endpoints).
func NewSinglePeer(option outbound.WireGuardOption) (*Bridge, error) {
	if len(option.Peers) > 1 {
		return nil, fmt.Errorf("%w: multi-peer (%d peers) uses Mihomo native WireGuard", wgcore.ErrUnsupportedOption, len(option.Peers))
	}
	if option.AmneziaWGOption != nil {
		return nil, fmt.Errorf("%w: amnezia-wg-option", wgcore.ErrUnsupportedOption)
	}
	if option.RemoteDnsResolve || len(option.Dns) > 0 {
		return nil, fmt.Errorf("%w: remote-dns-resolve / dns", wgcore.ErrUnsupportedOption)
	}
	if option.RefreshServerIPInterval != 0 {
		return nil, fmt.Errorf("%w: refresh-server-ip-interval", wgcore.ErrUnsupportedOption)
	}
	stackMode := strings.ToLower(strings.TrimSpace(option.IPStack.Mode))
	if stackMode != "" && stackMode != "auto" && stackMode != "mips" {
		return nil, fmt.Errorf("%w: ip-stack mode %q", wgcore.ErrUnsupportedOption, option.IPStack.Mode)
	}

	localPrefixes, err := option.Prefixes()
	if err != nil {
		return nil, err
	}

	var (
		server       string
		port         int
		publicKey    string
		preSharedKey string
		rawReserved  []uint8
		allowedIPs   []netip.Prefix
	)

	if len(option.Peers) == 1 {
		p := option.Peers[0]
		server = strings.TrimSpace(p.Server)
		port = p.Port
		publicKey = p.PublicKey
		preSharedKey = p.PreSharedKey
		if len(p.Reserved) > 0 {
			rawReserved = p.Reserved
		} else {
			rawReserved = option.Reserved
		}
		if len(p.AllowedIPs) == 0 {
			return nil, fmt.Errorf("wgbridge: single peer entry is missing allowed-ips")
		}
		allowedIPs = make([]netip.Prefix, 0, len(p.AllowedIPs))
		for _, raw := range p.AllowedIPs {
			pfx, err := netip.ParsePrefix(strings.TrimSpace(raw))
			if err != nil {
				return nil, fmt.Errorf("wgbridge: invalid peer allowed-ip %q: %w", raw, err)
			}
			allowedIPs = append(allowedIPs, pfx)
		}
	} else {
		server = strings.TrimSpace(option.Server)
		port = option.Port
		publicKey = option.PublicKey
		preSharedKey = option.PreSharedKey
		rawReserved = option.Reserved
		allowedIPs = wgcore.DefaultAllowedIPs(localPrefixes)
	}

	ip, err := netip.ParseAddr(strings.Trim(server, "[]"))
	if err != nil {
		return nil, fmt.Errorf("%w: domain endpoint %q (fixed IP literal only in P0)", wgcore.ErrUnsupportedOption, server)
	}
	if port <= 0 || port > 65535 {
		return nil, fmt.Errorf("wgbridge: invalid port %d", port)
	}
	endpoint := netip.AddrPortFrom(ip.Unmap(), uint16(port))

	var reserved [3]uint8
	if len(rawReserved) > 0 {
		if len(rawReserved) != 3 {
			return nil, fmt.Errorf("wgbridge: invalid reserved length %d, want 3", len(rawReserved))
		}
		copy(reserved[:], rawReserved)
	}

	base := outbound.NewBase(outbound.BaseOption{
		Name:         option.Name,
		Addr:         net.JoinHostPort(server, strconv.Itoa(port)),
		Type:         C.WireGuard,
		ProviderName: option.ProviderName,
		UDP:          option.UDP,
		TFO:          option.TFO,
		MPTCP:        option.MPTCP,
		Interface:    option.Interface,
		RoutingMark:  option.RoutingMark,
		Prefer:       option.IPVersion,
	})

	outerDialer := option.NewDialer(base.DialOptions())
	singDialer := proxydialer.NewSingDialer(proxydialer.NewSlowDownDialer(outerDialer, slowdown.New()))

	tun, err := wgcore.NewTunnel(wgcore.Config{
		Name:                 option.Name,
		Endpoint:             endpoint,
		LocalPrefixes:        localPrefixes,
		AllowedIPs:           allowedIPs,
		PrivateKey:           option.PrivateKey,
		PublicKey:            publicKey,
		PreSharedKey:         preSharedKey,
		Reserved:             reserved,
		MTU:                  option.MTU,
		Workers:              option.Workers,
		PersistentKeepalive:  option.PersistentKeepalive,
		CongestionController: option.IPStack.CongestionController,
		OuterDialer:          singDialer,
		Verbosef: func(format string, args ...any) {
			log.SingLogger.Debug(fmt.Sprintf("[WG-Bridge](%s) %s", option.Name, fmt.Sprintf(format, args...)))
		},
		Errorf: func(format string, args ...any) {
			log.SingLogger.Error(fmt.Sprintf("[WG-Bridge](%s) %s", option.Name, fmt.Sprintf(format, args...)))
		},
	})
	if err != nil {
		return nil, err
	}

	return &Bridge{
		Base:        base,
		tunnel:      tun,
		dialerProxy: option.DialerProxy,
	}, nil
}

// DecodeWireGuardOption decodes a raw Mihomo proxy YAML mapping into outbound.WireGuardOption
// using Mihomo's standard structure decoder.
func DecodeWireGuardOption(mapping map[string]any, tunnel C.Tunnel) (outbound.WireGuardOption, error) {
	dec := structure.NewDecoder(structure.Option{
		TagName:          "proxy",
		WeaklyTypedInput: true,
		KeyReplacer:      structure.DefaultKeyReplacer,
	})
	var opt outbound.WireGuardOption
	opt.TunnelForAPI = tunnel
	if err := dec.Decode(mapping, &opt); err != nil {
		return outbound.WireGuardOption{}, err
	}
	return opt, nil
}

// DialContext implements C.ProxyAdapter.
func (b *Bridge) DialContext(ctx context.Context, metadata *C.Metadata) (C.Conn, error) {
	if err := b.tunnel.Start(); err != nil {
		return nil, err
	}
	var (
		conn net.Conn
		err  error
	)
	if !metadata.Resolved() {
		opts := b.DialOptions()
		opts = append(opts, dialer.WithResolver(resolver.DefaultResolver))
		opts = append(opts, dialer.WithNetDialer(tunnelNetDialer{t: b.tunnel}))
		conn, err = dialer.NewDialer(opts...).DialContext(ctx, "tcp", metadata.RemoteAddress())
	} else {
		conn, err = b.tunnel.DialTCP(ctx, metadata.AddrPort())
	}
	if err != nil {
		return nil, err
	}
	return outbound.NewConn(conn, b), nil
}

// ListenPacketContext implements C.ProxyAdapter.
func (b *Bridge) ListenPacketContext(ctx context.Context, metadata *C.Metadata) (C.PacketConn, error) {
	if err := b.tunnel.Start(); err != nil {
		return nil, err
	}
	if err := b.ResolveUDP(ctx, metadata); err != nil {
		return nil, err
	}
	pc, err := b.tunnel.ListenUDP(ctx)
	if err != nil {
		return nil, err
	}
	return outbound.NewPacketConn(pc, b), nil
}

// ProxyInfo implements C.ProxyAdapter, preserving DialerProxy metadata.
func (b *Bridge) ProxyInfo() C.ProxyInfo {
	info := b.Base.ProxyInfo()
	info.DialerProxy = b.dialerProxy
	return info
}

// IsL3Protocol implements C.ProxyAdapter.
func (b *Bridge) IsL3Protocol(_ *C.Metadata) bool {
	return true
}

// Close implements C.ProxyAdapter.
func (b *Bridge) Close() error {
	return b.tunnel.Close()
}

// PeerStatus returns live UAPI state from the underlying wgcore.Tunnel.
func (b *Bridge) PeerStatus() (wgcore.PeerStatus, error) {
	return b.tunnel.IpcGet()
}

type tunnelNetDialer struct {
	t *wgcore.Tunnel
}

var _ dialer.NetDialer = tunnelNetDialer{}

func (d tunnelNetDialer) DialContext(ctx context.Context, network, address string) (net.Conn, error) {
	dst, err := netip.ParseAddrPort(address)
	if err != nil {
		return nil, fmt.Errorf("wgbridge: invalid resolved address %q: %w", address, err)
	}
	if strings.HasPrefix(network, "tcp") {
		return d.t.DialTCP(ctx, dst)
	}
	return nil, fmt.Errorf("wgbridge: unsupported network %q", network)
}
