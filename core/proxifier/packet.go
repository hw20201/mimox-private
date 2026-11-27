// Package proxifier is the M6a prototype of the process proxy without TUN
// (SPEC §6.5): WinDivert hands MimoX the packets of chosen programs, which
// are reflected to a local listener in the service and from there handed to
// the user's core like the TUN does (M5).
//
// Everything here except the *_windows.go files is plain Go and tested
// without the driver: packet parsing and rewriting, the NAT used for
// reflection, the flow-owner table and the rule matcher.
package proxifier

import (
	"encoding/binary"
	"errors"
	"net/netip"
)

const (
	ProtoTCP = 6
	ProtoUDP = 17
)

// TCP flags.
const (
	FlagFIN = 0x01
	FlagSYN = 0x02
	FlagRST = 0x04
	FlagACK = 0x10
)

// Packet is a parsed IPv4 / IPv6 packet with a TCP or UDP header, over the
// raw bytes (rewrites change Raw in place).
type Packet struct {
	Raw      []byte
	V6       bool
	Proto    uint8
	IPHdr    int // IP header length (transport header offset)
	Src, Dst netip.Addr
	SrcPort  uint16
	DstPort  uint16
}

var errNotTransport = errors.New("not a TCP / UDP packet")

// Parse reads the headers. IPv6 extension headers and IPv4 fragments are
// not handled (the packet is then left alone by the caller).
func Parse(b []byte) (*Packet, error) {
	if len(b) < 20 {
		return nil, errNotTransport
	}
	p := &Packet{Raw: b}
	switch b[0] >> 4 {
	case 4:
		ihl := int(b[0]&0x0f) * 4
		if ihl < 20 || len(b) < ihl+8 {
			return nil, errNotTransport
		}
		// Fragments (MF set or offset != 0) carry no transport header we can trust.
		if binary.BigEndian.Uint16(b[6:8])&0x3fff != 0 {
			return nil, errNotTransport
		}
		p.Proto = b[9]
		p.IPHdr = ihl
		p.Src = netip.AddrFrom4([4]byte(b[12:16]))
		p.Dst = netip.AddrFrom4([4]byte(b[16:20]))
	case 6:
		if len(b) < 48 {
			return nil, errNotTransport
		}
		p.V6 = true
		p.Proto = b[6]
		p.IPHdr = 40
		p.Src = netip.AddrFrom16([16]byte(b[8:24]))
		p.Dst = netip.AddrFrom16([16]byte(b[24:40]))
	default:
		return nil, errNotTransport
	}
	if p.Proto != ProtoTCP && p.Proto != ProtoUDP {
		return nil, errNotTransport
	}
	t := b[p.IPHdr:]
	if (p.Proto == ProtoTCP && len(t) < 20) || len(t) < 8 {
		return nil, errNotTransport
	}
	p.SrcPort = binary.BigEndian.Uint16(t[0:2])
	p.DstPort = binary.BigEndian.Uint16(t[2:4])
	return p, nil
}

// TCPFlags returns the TCP flags (0 for UDP).
func (p *Packet) TCPFlags() uint8 {
	if p.Proto != ProtoTCP {
		return 0
	}
	return p.Raw[p.IPHdr+13]
}

// IsSYN is a connection opening (SYN without ACK).
func (p *Packet) IsSYN() bool { f := p.TCPFlags(); return f&FlagSYN != 0 && f&FlagACK == 0 }

// Rewrite sets addresses and ports and recomputes the checksums.
func (p *Packet) Rewrite(src netip.Addr, srcPort uint16, dst netip.Addr, dstPort uint16) {
	b := p.Raw
	if p.V6 {
		s, d := src.As16(), dst.As16()
		copy(b[8:24], s[:])
		copy(b[24:40], d[:])
	} else {
		s, d := src.As4(), dst.As4()
		copy(b[12:16], s[:])
		copy(b[16:20], d[:])
	}
	t := b[p.IPHdr:]
	binary.BigEndian.PutUint16(t[0:2], srcPort)
	binary.BigEndian.PutUint16(t[2:4], dstPort)
	p.Src, p.Dst, p.SrcPort, p.DstPort = src, dst, srcPort, dstPort
	p.FixChecksums()
}

func sum(b []byte, acc uint32) uint32 {
	for len(b) >= 2 {
		acc += uint32(binary.BigEndian.Uint16(b))
		b = b[2:]
	}
	if len(b) == 1 {
		acc += uint32(b[0]) << 8
	}
	return acc
}

func fold(acc uint32) uint16 {
	for acc>>16 != 0 {
		acc = acc&0xffff + acc>>16
	}
	return ^uint16(acc)
}

// FixChecksums recomputes the IPv4 header and the TCP / UDP checksums.
func (p *Packet) FixChecksums() {
	b := p.Raw
	var total int
	if p.V6 {
		total = 40 + int(binary.BigEndian.Uint16(b[4:6]))
	} else {
		total = int(binary.BigEndian.Uint16(b[2:4]))
		b[10], b[11] = 0, 0
		binary.BigEndian.PutUint16(b[10:12], fold(sum(b[:p.IPHdr], 0)))
	}
	if total > len(b) || total < p.IPHdr {
		total = len(b)
	}
	t := b[p.IPHdr:total]
	ck := 16
	if p.Proto == ProtoUDP {
		ck = 6
	}
	t[ck], t[ck+1] = 0, 0
	// Pseudo header.
	var acc uint32
	if p.V6 {
		acc = sum(b[8:40], 0)
	} else {
		acc = sum(b[12:20], 0)
	}
	acc += uint32(p.Proto) + uint32(len(t))
	c := fold(sum(t, acc))
	if p.Proto == ProtoUDP && c == 0 {
		c = 0xffff
	}
	binary.BigEndian.PutUint16(t[ck:ck+2], c)
}

// ChecksumOK verifies the transport checksum (tests).
func (p *Packet) ChecksumOK() bool {
	b := p.Raw
	t := b[p.IPHdr:]
	if !p.V6 {
		t = b[p.IPHdr:int(binary.BigEndian.Uint16(b[2:4]))]
		if fold(sum(b[:p.IPHdr], 0)) != 0 {
			return false
		}
	}
	var acc uint32
	if p.V6 {
		acc = sum(b[8:40], 0)
	} else {
		acc = sum(b[12:20], 0)
	}
	acc += uint32(p.Proto) + uint32(len(t))
	return fold(sum(t, acc)) == 0
}
