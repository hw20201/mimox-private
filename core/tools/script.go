// Package tools holds the helpers the app calls through the core besides
// running mihomo: the script override engine (SPEC §3.11) and the backup
// encryption (SPEC F-SET-8). Both are pure Go, so every platform behaves
// the same way.
package tools

import (
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/dop251/goja"
)

// Script limits (SPEC §3.11).
const (
	ScriptTimeout   = time.Second
	ScriptMaxOutput = 16 << 20
	scriptMaxLogs   = 200
)

// ScriptResult is what RunScript hands back to the app.
type ScriptResult struct {
	Config json.RawMessage `json:"config,omitempty"`
	Logs   []string        `json:"logs"`
	Error  string          `json:"error,omitempty"`
}

// RunScript runs a Clash Verge Rev style override script:
//
//	function main(config, profileName) { return config }
//
// The sandbox has no file, network or timer access; only console.* exists.
func RunScript(js string, configJSON []byte, profileName string) ScriptResult {
	res := ScriptResult{Logs: []string{}}
	out, err := runScript(js, configJSON, profileName, &res.Logs)
	if err != nil {
		res.Error = err.Error()
		return res
	}
	res.Config = out
	return res
}

func runScript(js string, configJSON []byte, profileName string, logs *[]string) (out []byte, err error) {
	vm := goja.New()
	vm.SetFieldNameMapper(goja.TagFieldNameMapper("json", true))

	logf := func(level string) func(goja.FunctionCall) goja.Value {
		return func(call goja.FunctionCall) goja.Value {
			if len(*logs) >= scriptMaxLogs {
				return goja.Undefined()
			}
			parts := make([]string, 0, len(call.Arguments))
			for _, a := range call.Arguments {
				parts = append(parts, stringify(vm, a))
			}
			line := strings.Join(parts, " ")
			if level != "" {
				line = level + " " + line
			}
			*logs = append(*logs, line)
			return goja.Undefined()
		}
	}
	console := vm.NewObject()
	_ = console.Set("log", logf(""))
	_ = console.Set("info", logf(""))
	_ = console.Set("debug", logf(""))
	_ = console.Set("warn", logf("[warn]"))
	_ = console.Set("error", logf("[error]"))
	_ = vm.Set("console", console)

	timer := time.AfterFunc(ScriptTimeout, func() { vm.Interrupt("timeout") })
	defer timer.Stop()
	defer func() {
		if r := recover(); r != nil {
			err = fmt.Errorf("script panicked: %v", r)
		}
	}()

	if _, err := vm.RunScript("override.js", js); err != nil {
		return nil, scriptErr(err)
	}
	main, ok := goja.AssertFunction(vm.Get("main"))
	if !ok {
		return nil, errors.New("script must define function main(config, profileName)")
	}
	parse, _ := goja.AssertFunction(vm.Get("JSON").ToObject(vm).Get("parse"))
	cfg, err := parse(goja.Undefined(), vm.ToValue(string(configJSON)))
	if err != nil {
		return nil, fmt.Errorf("config is not valid JSON: %w", err)
	}
	ret, err := main(goja.Undefined(), cfg, vm.ToValue(profileName))
	if err != nil {
		return nil, scriptErr(err)
	}
	// An async main returns a promise; settle it (no timers exist, so the job
	// queue has already run when the call returned).
	if p, ok := ret.Export().(*goja.Promise); ok {
		switch p.State() {
		case goja.PromiseStateFulfilled:
			ret = p.Result()
		case goja.PromiseStateRejected:
			return nil, fmt.Errorf("main rejected: %s", stringify(vm, p.Result()))
		default:
			return nil, errors.New("main returned a promise that never settled")
		}
	}
	if goja.IsUndefined(ret) || goja.IsNull(ret) {
		return nil, errors.New("main must return the config object")
	}
	if _, isObj := ret.(*goja.Object); !isObj || isArray(vm, ret) {
		return nil, errors.New("main must return the config object")
	}
	stringifyFn, _ := goja.AssertFunction(vm.Get("JSON").ToObject(vm).Get("stringify"))
	s, err := stringifyFn(goja.Undefined(), ret)
	if err != nil {
		return nil, scriptErr(err)
	}
	str := s.String()
	if len(str) > ScriptMaxOutput {
		return nil, fmt.Errorf("script output is larger than %d MB", ScriptMaxOutput>>20)
	}
	return []byte(str), nil
}

func isArray(vm *goja.Runtime, v goja.Value) bool {
	f, _ := goja.AssertFunction(vm.Get("Array").ToObject(vm).Get("isArray"))
	r, err := f(goja.Undefined(), v)
	return err == nil && r.ToBoolean()
}

func scriptErr(err error) error {
	var ie *goja.InterruptedError
	if errors.As(err, &ie) {
		return fmt.Errorf("script ran longer than %v", ScriptTimeout)
	}
	var ex *goja.Exception
	if errors.As(err, &ex) {
		return errors.New(strings.TrimSpace(ex.String()))
	}
	return err
}

// stringify prints objects as JSON, everything else as JS would.
func stringify(vm *goja.Runtime, v goja.Value) string {
	if o, ok := v.(*goja.Object); ok {
		if _, isFn := goja.AssertFunction(o); !isFn {
			f, _ := goja.AssertFunction(vm.Get("JSON").ToObject(vm).Get("stringify"))
			if s, err := f(goja.Undefined(), o); err == nil && !goja.IsUndefined(s) {
				return s.String()
			}
		}
	}
	return v.String()
}
