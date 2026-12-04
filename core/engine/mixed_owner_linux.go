//go:build linux && !android

package engine

import (
	"bufio"
	"encoding/binary"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const mixedPortOwnershipSupported = true

func procLoopbackV4Hex() string {
	return fmt.Sprintf("%08X", binary.NativeEndian.Uint32([]byte{127, 0, 0, 1}))
}

func procLoopbackV4MappedHex() string {
	w2 := binary.NativeEndian.Uint32([]byte{0, 0, 0xff, 0xff})
	w3 := binary.NativeEndian.Uint32([]byte{127, 0, 0, 1})
	return fmt.Sprintf("0000000000000000%08X%08X", w2, w3)
}

func findProcNetInode(path, wantLocal, wantRemote string) (string, bool, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", false, err
	}
	defer f.Close()

	sc := bufio.NewScanner(f)
	// Skip header line.
	if !sc.Scan() {
		return "", false, sc.Err()
	}
	for sc.Scan() {
		fields := strings.Fields(sc.Text())
		if len(fields) < 10 {
			continue
		}
		// fields[1]=local_address, fields[2]=rem_address, fields[3]=st, fields[9]=inode
		// State 01 = ESTABLISHED, 03 = SYN_RECV.
		if fields[3] != "01" && fields[3] != "03" {
			continue
		}
		if strings.EqualFold(fields[1], wantLocal) && strings.EqualFold(fields[2], wantRemote) {
			return fields[9], true, nil
		}
	}
	return "", false, sc.Err()
}

func currentProcessOwnsSocketInode(inode string) (bool, error) {
	entries, err := os.ReadDir("/proc/self/fd")
	if err != nil {
		return false, err
	}
	target := "socket:[" + inode + "]"
	for _, entry := range entries {
		link, err := os.Readlink(filepath.Join("/proc/self/fd", entry.Name()))
		if err != nil {
			continue
		}
		if link == target {
			return true, nil
		}
	}
	return false, nil
}

// verifyLoopbackPeerOwner checks /proc/net/tcp{,6} and /proc/self/fd to confirm
// that the server-side socket accepting our loopback probe connection
// (127.0.0.1:serverPort <- 127.0.0.1:clientPort) is owned by this process.
func verifyLoopbackPeerOwner(serverPort, clientPort uint16) error {
	v4 := procLoopbackV4Hex()
	wantLocalV4 := fmt.Sprintf("%s:%04X", v4, serverPort)
	wantRemoteV4 := fmt.Sprintf("%s:%04X", v4, clientPort)

	v6 := procLoopbackV4MappedHex()
	wantLocalV6 := fmt.Sprintf("%s:%04X", v6, serverPort)
	wantRemoteV6 := fmt.Sprintf("%s:%04X", v6, clientPort)

	var lastErr error
	for attempt := 0; attempt < 25; attempt++ {
		inode, found, err := findProcNetInode("/proc/net/tcp", wantLocalV4, wantRemoteV4)
		if err != nil {
			lastErr = err
		}
		if !found {
			if inode6, ok6, err6 := findProcNetInode("/proc/net/tcp6", wantLocalV6, wantRemoteV6); err6 == nil && ok6 {
				inode, found = inode6, true
			} else if err6 != nil && !os.IsNotExist(err6) {
				lastErr = err6
			}
		}
		// On Linux, a freshly handshaken socket sitting in the kernel accept
		// queue has inode "0" until Accept() installs its fd in userspace; wait
		// briefly for Accept() to assign the real socket inode.
		if found && inode != "" && inode != "0" {
			owned, err := currentProcessOwnsSocketInode(inode)
			if err != nil {
				return fmt.Errorf("check /proc/self/fd failed: %w", err)
			}
			if !owned {
				return fmt.Errorf("listener on 127.0.0.1:%d (inode %s) is owned by another process", serverPort, inode)
			}
			return nil
		}
		time.Sleep(10 * time.Millisecond)
	}
	if lastErr != nil {
		return fmt.Errorf("query /proc/net/tcp failed: %w", lastErr)
	}
	return fmt.Errorf("could not confirm loopback peer socket owner for 127.0.0.1:%d", serverPort)
}
