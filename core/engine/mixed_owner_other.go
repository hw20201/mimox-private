//go:build (!windows && !linux) || android

package engine

const mixedPortOwnershipSupported = false

func verifyLoopbackPeerOwner(serverPort, clientPort uint16) error {
	return ErrMixedPortOwnerUnsupported
}
