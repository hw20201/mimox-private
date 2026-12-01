//go:build android

// Command android builds libmimox_core.so for the Android app (SPEC §6.1).
//
// The JNI entry points live in jni.c and call the //export functions below.
// Kotlin side: io.github.seweratian.mimox.core.NativeCore.
package main

/*
#cgo LDFLAGS: -llog
#include <stdlib.h>
#include <stdint.h>

void mimox_logcat(int prio, const char *msg);
*/
import "C"

import (
	"os"
	"sync"
	"unsafe"

	"github.com/metacubex/mihomo/log"
	"github.com/seweratian/mimox/core/engine"
	"github.com/seweratian/mimox/core/tools"
)

func main() {}

// errOrNil returns a malloc'ed C string with the error text, or NULL.
// The C side frees it.
func errOrNil(err error) *C.char {
	if err == nil {
		return nil
	}
	return C.CString(err.Error())
}

var logOnce sync.Once

// forwardLogs pipes mihomo's log stream to logcat (tag "mimox-core").
func forwardLogs() {
	logOnce.Do(func() {
		sub := log.Subscribe()
		go func() {
			for ev := range sub {
				prio := C.int(4) // ANDROID_LOG_INFO
				switch ev.LogLevel {
				case log.DEBUG:
					prio = 3
				case log.WARNING:
					prio = 5
				case log.ERROR:
					prio = 6
				}
				msg := C.CString(ev.Payload)
				C.mimox_logcat(prio, msg)
				C.free(unsafe.Pointer(msg))
			}
		}()
	})
}

//export mimoxStart
func mimoxStart(homeDir, configPath *C.char, tunFd C.int, controllerUnix, secret, xrayBin *C.char) *C.char {
	forwardLogs()
	buf, err := os.ReadFile(C.GoString(configPath))
	if err != nil {
		return errOrNil(err)
	}
	return errOrNil(engine.Start(engine.Options{
		HomeDir:        C.GoString(homeDir),
		TunFd:          int(tunFd),
		ControllerUnix: C.GoString(controllerUnix),
		Secret:         C.GoString(secret),
		XrayBin:        C.GoString(xrayBin),
	}, buf))
}

//export mimoxReload
func mimoxReload(configPath *C.char) *C.char {
	buf, err := os.ReadFile(C.GoString(configPath))
	if err != nil {
		return errOrNil(err)
	}
	return errOrNil(engine.Reload(buf))
}

//export mimoxStop
func mimoxStop() {
	engine.Stop()
}

//export mimoxValidate
func mimoxValidate(homeDir, configPath, xrayBin *C.char) *C.char {
	buf, err := os.ReadFile(C.GoString(configPath))
	if err != nil {
		return errOrNil(err)
	}
	return errOrNil(engine.ValidateWithXray(C.GoString(homeDir), C.GoString(xrayBin), buf))
}

//export mimoxTraffic
func mimoxTraffic(out *C.int64_t) {
	up, down, upTotal, downTotal := engine.Traffic()
	arr := (*[4]C.int64_t)(unsafe.Pointer(out))
	arr[0], arr[1], arr[2], arr[3] = C.int64_t(up), C.int64_t(down), C.int64_t(upTotal), C.int64_t(downTotal)
}

//export mimoxCloseConnections
func mimoxCloseConnections() {
	engine.CloseConnections()
}

//export mimoxUpdateSystemDns
func mimoxUpdateSystemDns(servers *C.char) {
	engine.UpdateSystemDNS(C.GoString(servers))
}

//export mimoxVersion
func mimoxVersion() *C.char {
	return C.CString(engine.Version())
}

// mimoxCall runs a tools request (script override, backup seal/open) read
// from inPath; the response is written to outPath (see core/tools/call.go).
//
//export mimoxCall
func mimoxCall(inPath, outPath *C.char) *C.char {
	return errOrNil(tools.CallFiles(C.GoString(inPath), C.GoString(outPath)))
}
