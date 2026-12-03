// Package xraytest runs a test binary as a fake Xray plugin, for the tests of
// the plugin supervisor (core/xrayplug) and of the engine that drives it
// (core/engine). No real Xray is involved; TestXrayAcceptance (core/engine)
// is that check.
//
// The fake reads its config on stdin like Xray, listens on every inbound
// (answering the SOCKS5 password handshake with the inbound's account) and
// blocks; with an outbound tagged "boom", or mode "exit", it exits at once
// instead; mode "mute" listens without ever answering the handshake.
package xraytest

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"testing"
	"time"
)

// Env names the fake's mode. A TestMain that finds it set runs [Main]
// instead of the tests.
const Env = "MIMOX_FAKE_XRAY"

type inbound struct {
	Listen   string `json:"listen"`
	Port     int    `json:"port"`
	Settings struct {
		Accounts []struct {
			User string `json:"user"`
			Pass string `json:"pass"`
		} `json:"accounts"`
	} `json:"settings"`
}

// Main is the fake Xray process in mode.
func Main(mode string) {
	if len(os.Args) > 1 && os.Args[1] == "version" {
		switch mode {
		case "version-ok":
			fmt.Println("Xray 26.3.27 (Xray, Penetrates Everything.) Custom (go1.27.4 linux/amd64)")
			os.Exit(0)
		case "version-old":
			fmt.Println("Xray 1.8.24 (Xray, Penetrates Everything.) Custom (go1.22.0 linux/amd64)")
			os.Exit(0)
		case "version-future":
			fmt.Println("Xray 27.1.0 (Xray, Penetrates Everything.) Custom (go1.28.0 linux/amd64)")
			os.Exit(0)
		case "version-garbage":
			fmt.Println("custom-xray-wrapper build 42")
			os.Exit(0)
		case "version-hang":
			time.Sleep(30 * time.Second)
			os.Exit(0)
		case "version-nonzero-old-banner":
			// Non-zero exit even when stdout/stderr prints a version banner.
			fmt.Println("Xray 1.8.24 (Xray, Penetrates Everything.) unknown subcommand 'version'")
			os.Exit(1)
		case "version-nonzero-ok-banner":
			fmt.Println("Xray 26.3.27 (Xray, Penetrates Everything.) unknown subcommand 'version'")
			os.Exit(1)
		default:
			// Legacy/fake plugins that do not implement `version`.
			os.Exit(1)
		}
	}
	for _, arg := range os.Args[1:] {
		if arg == "-test" {
			if mode == "exit" {
				fmt.Println("fake xray: test rejected")
				os.Exit(1)
			}
			os.Exit(0)
		}
	}
	raw, _ := io.ReadAll(os.Stdin)
	var c struct {
		Inbounds  []inbound `json:"inbounds"`
		Outbounds []struct {
			Tag string `json:"tag"`
		} `json:"outbounds"`
	}
	_ = json.Unmarshal(raw, &c)
	for _, o := range c.Outbounds {
		if o.Tag == "boom" {
			mode = "exit"
		}
	}
	if mode == "exit" {
		fmt.Println("fake xray: boom")
		os.Exit(1)
	}
	for _, in := range c.Inbounds {
		l, err := net.Listen("tcp", net.JoinHostPort(in.Listen, fmt.Sprint(in.Port)))
		if err != nil {
			fmt.Println("fake xray:", err)
			os.Exit(1)
		}
		a := in.Settings.Accounts[0]
		go func() {
			for {
				conn, err := l.Accept()
				if err != nil {
					return
				}
				if mode == "mute" {
					_ = conn.Close()
					continue
				}
				go SocksAuth(conn, a.User, a.Pass)
			}
		}()
	}
	select {}
}

// SocksAuth answers the RFC 1928/1929 password handshake on c for the
// account user / pass.
func SocksAuth(c net.Conn, user, pass string) {
	defer c.Close()
	b := make([]byte, 3)
	if _, err := io.ReadFull(c, b); err != nil {
		return
	}
	_, _ = c.Write([]byte{5, 2})
	if _, err := io.ReadFull(c, b[:2]); err != nil {
		return
	}
	u := make([]byte, b[1])
	_, _ = io.ReadFull(c, u)
	if _, err := io.ReadFull(c, b[:1]); err != nil {
		return
	}
	p := make([]byte, b[0])
	_, _ = io.ReadFull(c, p)
	ok := byte(1)
	if string(u) == user && string(p) == pass {
		ok = 0
	}
	_, _ = c.Write([]byte{1, ok})
}

// Bin is the running test binary, to be started as the fake Xray in mode.
func Bin(t testing.TB, mode string) string {
	t.Helper()
	t.Setenv(Env, mode)
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	return exe
}
