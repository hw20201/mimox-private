//go:build windows

package engine

import (
	"encoding/binary"
	"fmt"
	"os"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

const mixedPortOwnershipSupported = true

var (
	modIphlpapi             = windows.NewLazySystemDLL("iphlpapi.dll")
	procGetExtendedTcpTable = modIphlpapi.NewProc("GetExtendedTcpTable")
)

const (
	afInet                       = 2
	afInet6                      = 23
	tcpTableOwnerPIDConnections  = 4
	errInsufficientBufferWin     = 122
	mibTCPStateListen            = 2
	mibTCPStateSynRcvd           = 4
	mibTCPStateEstab             = 5
)

type mibTCPRowOwnerPID struct {
	State      uint32
	LocalAddr  uint32
	LocalPort  uint32
	RemoteAddr uint32
	RemotePort uint32
	OwningPid  uint32
}

type mibTCP6RowOwnerPID struct {
	LocalAddr     [16]byte
	LocalScopeID  uint32
	LocalPort     uint32
	RemoteAddr    [16]byte
	RemoteScopeID uint32
	RemotePort    uint32
	State         uint32
	OwningPid     uint32
}

var (
	loopbackV4Uint32 = binary.LittleEndian.Uint32([]byte{127, 0, 0, 1})
	loopbackV4Mapped = [16]byte{0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 127, 0, 0, 1}
)

func ntohs(v uint32) uint16 {
	p := uint16(v)
	return (p << 8) | (p >> 8)
}

func getExtendedTCPTable(family uint32) ([]byte, error) {
	var size uint32
	for attempt := 0; attempt < 4; attempt++ {
		var ptr uintptr
		if size > 0 {
			buf := make([]byte, size)
			ptr = uintptr(unsafe.Pointer(&buf[0]))
			r1, _, _ := procGetExtendedTcpTable.Call(
				ptr,
				uintptr(unsafe.Pointer(&size)),
				0,
				uintptr(family),
				tcpTableOwnerPIDConnections,
				0,
			)
			if r1 == 0 {
				return buf[:size], nil
			}
			if r1 != errInsufficientBufferWin {
				return nil, syscall.Errno(r1)
			}
			continue
		}
		r1, _, _ := procGetExtendedTcpTable.Call(
			0,
			uintptr(unsafe.Pointer(&size)),
			0,
			uintptr(family),
			tcpTableOwnerPIDConnections,
			0,
		)
		if r1 != errInsufficientBufferWin && r1 != 0 {
			return nil, syscall.Errno(r1)
		}
		if size == 0 {
			return nil, nil
		}
	}
	return nil, fmt.Errorf("GetExtendedTcpTable(af=%d) buffer did not stabilize", family)
}

func findLoopbackPeerPIDV4(serverPort, clientPort uint16) (uint32, bool, error) {
	buf, err := getExtendedTCPTable(afInet)
	if err != nil {
		return 0, false, err
	}
	if len(buf) < 4 {
		return 0, false, nil
	}
	count := binary.LittleEndian.Uint32(buf[:4])
	rowSize := int(unsafe.Sizeof(mibTCPRowOwnerPID{}))
	if len(buf) < 4+int(count)*rowSize {
		count = uint32((len(buf) - 4) / rowSize)
	}
	for i := uint32(0); i < count; i++ {
		row := (*mibTCPRowOwnerPID)(unsafe.Pointer(&buf[4+int(i)*rowSize]))
		if row.State != mibTCPStateEstab && row.State != mibTCPStateSynRcvd {
			continue
		}
		if row.LocalAddr == loopbackV4Uint32 &&
			row.RemoteAddr == loopbackV4Uint32 &&
			ntohs(row.LocalPort) == serverPort &&
			ntohs(row.RemotePort) == clientPort {
			return row.OwningPid, true, nil
		}
	}
	return 0, false, nil
}

func findLoopbackPeerPIDV6(serverPort, clientPort uint16) (uint32, bool, error) {
	buf, err := getExtendedTCPTable(afInet6)
	if err != nil {
		return 0, false, err
	}
	if len(buf) < 4 {
		return 0, false, nil
	}
	count := binary.LittleEndian.Uint32(buf[:4])
	rowSize := int(unsafe.Sizeof(mibTCP6RowOwnerPID{}))
	if len(buf) < 4+int(count)*rowSize {
		count = uint32((len(buf) - 4) / rowSize)
	}
	for i := uint32(0); i < count; i++ {
		row := (*mibTCP6RowOwnerPID)(unsafe.Pointer(&buf[4+int(i)*rowSize]))
		if row.State != mibTCPStateEstab && row.State != mibTCPStateSynRcvd {
			continue
		}
		if row.LocalAddr == loopbackV4Mapped &&
			row.RemoteAddr == loopbackV4Mapped &&
			ntohs(row.LocalPort) == serverPort &&
			ntohs(row.RemotePort) == clientPort {
			return row.OwningPid, true, nil
		}
	}
	return 0, false, nil
}

// verifyLoopbackPeerOwner checks the Windows kernel TCP table to confirm that
// the server-side socket accepting our loopback probe connection
// (127.0.0.1:serverPort <- 127.0.0.1:clientPort) is owned by this process.
func verifyLoopbackPeerOwner(serverPort, clientPort uint16) error {
	selfPID := uint32(os.Getpid())
	var lastErr error
	for attempt := 0; attempt < 5; attempt++ {
		if pid, ok, err := findLoopbackPeerPIDV4(serverPort, clientPort); err != nil {
			lastErr = err
		} else if ok {
			if pid != selfPID {
				return fmt.Errorf("listener on 127.0.0.1:%d is owned by pid %d, not this core (%d)", serverPort, pid, selfPID)
			}
			return nil
		}
		if pid, ok, err := findLoopbackPeerPIDV6(serverPort, clientPort); err != nil {
			lastErr = err
		} else if ok {
			if pid != selfPID {
				return fmt.Errorf("listener on 127.0.0.1:%d is owned by pid %d, not this core (%d)", serverPort, pid, selfPID)
			}
			return nil
		}
		time.Sleep(10 * time.Millisecond)
	}
	if lastErr != nil {
		return fmt.Errorf("query tcp owner table failed: %w", lastErr)
	}
	return fmt.Errorf("could not confirm loopback peer socket owner for 127.0.0.1:%d", serverPort)
}
