//go:build !windows && !linux

package engine

func verifyLoopbackPeerOwner(serverPort, clientPort uint16) error {
	return nil
}
