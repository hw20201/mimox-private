package tools

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/binary"
	"errors"

	"golang.org/x/crypto/argon2"
)

// Backup encryption (SPEC F-SET-8): AES-256-GCM with a key derived from the
// passphrase by Argon2id.
//
//	magic "MIMOXBK1" | t u32 | m KiB u32 | p u8 | salt 16 | nonce 12 | ciphertext+tag
//
// The header is authenticated as additional data, so parameters cannot be
// swapped without failing the tag check.
var sealMagic = []byte("MIMOXBK1")

// Argon2id parameters: OWASP's 19 MiB / t=2 / p=1 baseline, fast enough on phones.
const (
	sealTime    = 2
	sealMemory  = 19 * 1024
	sealThreads = 1
	headerLen   = 8 + 4 + 4 + 1 + 16 + 12
)

// ErrBadPassphrase covers both a wrong passphrase and a damaged file:
// GCM cannot tell them apart.
var ErrBadPassphrase = errors.New("wrong passphrase or damaged backup")

// Seal encrypts plain with passphrase.
func Seal(plain []byte, passphrase string) ([]byte, error) {
	if passphrase == "" {
		return nil, errors.New("passphrase is empty")
	}
	h := make([]byte, headerLen)
	copy(h, sealMagic)
	binary.BigEndian.PutUint32(h[8:], sealTime)
	binary.BigEndian.PutUint32(h[12:], sealMemory)
	h[16] = sealThreads
	if _, err := rand.Read(h[17:]); err != nil {
		return nil, err
	}
	gcm, err := gcmFor(passphrase, h)
	if err != nil {
		return nil, err
	}
	return gcm.Seal(h, h[17+16:], plain, h), nil
}

// Open decrypts what Seal produced.
func Open(sealed []byte, passphrase string) ([]byte, error) {
	if !IsSealed(sealed) {
		return nil, errors.New("not an encrypted MimoX backup")
	}
	h := sealed[:headerLen]
	t := binary.BigEndian.Uint32(h[8:])
	m := binary.BigEndian.Uint32(h[12:])
	if t == 0 || t > 16 || m < 8*1024 || m > 1024*1024 || h[16] == 0 || h[16] > 16 {
		return nil, errors.New("unsupported backup parameters")
	}
	gcm, err := gcmFor(passphrase, h)
	if err != nil {
		return nil, err
	}
	plain, err := gcm.Open(nil, h[17+16:], sealed[headerLen:], h)
	if err != nil {
		return nil, ErrBadPassphrase
	}
	return plain, nil
}

// IsSealed reports whether data starts with the backup header.
func IsSealed(data []byte) bool {
	return len(data) >= headerLen+16 && bytes.Equal(data[:8], sealMagic)
}

func gcmFor(passphrase string, h []byte) (cipher.AEAD, error) {
	t := binary.BigEndian.Uint32(h[8:])
	m := binary.BigEndian.Uint32(h[12:])
	key := argon2.IDKey([]byte(passphrase), h[17:17+16], t, m, h[16], 32)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}
