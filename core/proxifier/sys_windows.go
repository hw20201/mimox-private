package proxifier

import (
	"encoding/binary"
	"net/netip"
	"path/filepath"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	iphlpapi            = windows.NewLazySystemDLL("iphlpapi.dll")
	getExtendedTcpTable = iphlpapi.NewProc("GetExtendedTcpTable")
	getExtendedUdpTable = iphlpapi.NewProc("GetExtendedUdpTable")
)

const (
	tcpTableOwnerPidAll = 5
	udpTableOwnerPid    = 1
	afInet              = 2
	afInet6             = 23
)

func table(proc *windows.LazyProc, af uint32, class uint32) []byte {
	size := uint32(64 << 10)
	for i := 0; i < 4; i++ {
		buf := make([]byte, size)
		r, _, _ := proc.Call(uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&size)), 0, uintptr(af), uintptr(class), 0)
		if r == 0 {
			return buf[:size]
		}
		if r != uintptr(windows.ERROR_INSUFFICIENT_BUFFER) {
			return nil
		}
	}
	return nil
}

// ownerPID finds the process owning a local endpoint in the system tables
// (§6.5.2 fallback when no SOCKET event arrived in time).
func ownerPID(k FlowKey) (uint32, bool) {
	local := k.Local.Addr().Unmap()
	remote := k.Remote.Addr().Unmap()
	v6 := local.Is6()
	port := k.Local.Port()
	if k.Proto == ProtoTCP {
		if !v6 {
			// MIB_TCPROW_OWNER_PID: state, local addr, local port, remote addr, remote port, pid (6 × 4 bytes).
			l4, r4 := local.As4(), remote.As4()
			b := table(getExtendedTcpTable, afInet, tcpTableOwnerPidAll)
			return scan(b, 24, func(r []byte) bool {
				return portOf(r[8:12]) == port && portOf(r[16:20]) == k.Remote.Port() &&
					[4]byte(r[4:8]) == l4 && [4]byte(r[12:16]) == r4
			}, 20)
		}
		// MIB_TCP6ROW_OWNER_PID: local addr(16) scope(4) port(4) remote(16) scope(4) port(4) state(4) pid(4).
		l16, r16 := local.As16(), remote.As16()
		b := table(getExtendedTcpTable, afInet6, tcpTableOwnerPidAll)
		return scan(b, 56, func(r []byte) bool {
			return portOf(r[20:24]) == port && portOf(r[44:48]) == k.Remote.Port() &&
				[16]byte(r[0:16]) == l16 && [16]byte(r[24:40]) == r16
		}, 52)
	}
	if !v6 {
		// MIB_UDPROW_OWNER_PID: local addr, local port, pid.
		l4 := local.As4()
		var zero4 [4]byte
		b := table(getExtendedUdpTable, afInet, udpTableOwnerPid)
		if pid, ok := scan(b, 12, func(r []byte) bool { return portOf(r[4:8]) == port && [4]byte(r[0:4]) == l4 }, 8); ok {
			return pid, true
		}
		return scan(b, 12, func(r []byte) bool { return portOf(r[4:8]) == port && [4]byte(r[0:4]) == zero4 }, 8)
	}
	// MIB_UDP6ROW_OWNER_PID: local addr(16) scope(4) port(4) pid(4).
	l16 := local.As16()
	var zero16 [16]byte
	b := table(getExtendedUdpTable, afInet6, udpTableOwnerPid)
	if pid, ok := scan(b, 28, func(r []byte) bool { return portOf(r[20:24]) == port && [16]byte(r[0:16]) == l16 }, 24); ok {
		return pid, true
	}
	return scan(b, 28, func(r []byte) bool { return portOf(r[20:24]) == port && [16]byte(r[0:16]) == zero16 }, 24)
}

// Ports in these tables are in network byte order in the low 16 bits.
func portOf(b []byte) uint16 { return binary.BigEndian.Uint16(b[0:2]) }

func scan(b []byte, rowSize int, hit func([]byte) bool, pidOff int) (uint32, bool) {
	if len(b) < 4 {
		return 0, false
	}
	n := int(binary.LittleEndian.Uint32(b[0:4]))
	rows := b[4:]
	for i := 0; i < n && (i+1)*rowSize <= len(rows); i++ {
		r := rows[i*rowSize : (i+1)*rowSize]
		if hit(r) {
			return binary.LittleEndian.Uint32(r[pidOff : pidOff+4]), true
		}
	}
	return 0, false
}

// procInfo caches PID → (creation time, image path).
type procInfo struct {
	mu    sync.Mutex
	cache map[uint32]Owner
}

func newProcInfo() *procInfo { return &procInfo{cache: map[uint32]Owner{}} }

// Owner of [pid] now. A cached entry whose creation time no longer matches
// (the PID was reused) is refreshed.
func (c *procInfo) Owner(pid uint32) (Owner, bool) {
	h, err := windows.OpenProcess(windows.PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if err != nil {
		return Owner{}, false
	}
	defer windows.CloseHandle(h)
	var created, exit, kernel, user windows.Filetime
	if err := windows.GetProcessTimes(h, &created, &exit, &kernel, &user); err != nil {
		return Owner{}, false
	}
	ct := created.Nanoseconds()
	c.mu.Lock()
	if o, ok := c.cache[pid]; ok && o.Created == ct {
		c.mu.Unlock()
		return o, true
	}
	c.mu.Unlock()
	buf := make([]uint16, windows.MAX_LONG_PATH)
	n := uint32(len(buf))
	if err := windows.QueryFullProcessImageName(h, 0, &buf[0], &n); err != nil {
		return Owner{}, false
	}
	o := Owner{PID: pid, Created: ct, Path: filepath.Clean(windows.UTF16ToString(buf[:n]))}
	c.mu.Lock()
	c.cache[pid] = o
	c.mu.Unlock()
	return o, true
}

// Fallback is Redirector.Fallback on Windows.
func (c *procInfo) Fallback(k FlowKey) (Owner, bool) {
	pid, ok := ownerPID(k)
	if !ok || pid == 0 {
		return Owner{}, false
	}
	return c.Owner(pid)
}

// addrFromWords turns WinDivert's UINT32[4] address (host byte order, least
// significant word first; IPv4 as ::ffff:a.b.c.d) into an address.
func addrFromWords(w [4]uint32, v6 bool) netip.Addr {
	if !v6 || (w[2] == 0 && w[3] == 0 && w[1] == 0x0000ffff) {
		var b [4]byte
		binary.BigEndian.PutUint32(b[:], w[0])
		return netip.AddrFrom4(b)
	}
	var b [16]byte
	for i := 0; i < 4; i++ {
		binary.BigEndian.PutUint32(b[i*4:], w[3-i])
	}
	return netip.AddrFrom16(b)
}
