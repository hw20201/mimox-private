package tools

import (
	"encoding/json"
	"fmt"
	"os"
	"time"
)

// Request is the file-based call protocol shared by the desktop CLI
// (`mimox-core call -in F -out F`) and the Android `:core` process: payloads
// can be many MB, larger than a binder transaction allows, so they travel as
// files in the app's private directory.
type Request struct {
	Method string `json:"method"` // "script" | "seal" | "open"

	// script
	Script      string          `json:"script,omitempty"`
	Config      json.RawMessage `json:"config,omitempty"`
	ProfileName string          `json:"profileName,omitempty"`

	// seal / open: file paths and passphrase
	In         string `json:"in,omitempty"`
	Out        string `json:"out,omitempty"`
	Passphrase string `json:"passphrase,omitempty"`

	// delay: proxies (mihomo specs) tested without a running core
	Proxies     []map[string]any `json:"proxies,omitempty"`
	URL         string           `json:"url,omitempty"`
	TimeoutMs   int              `json:"timeoutMs,omitempty"`
	Concurrency int              `json:"concurrency,omitempty"`
}

// Response: Error is empty on success.
type Response struct {
	Config json.RawMessage `json:"config,omitempty"`
	Logs   []string        `json:"logs,omitempty"`
	Error  string          `json:"error,omitempty"`
	// delay: milliseconds by proxy name, -1 failed
	Delays map[string]int `json:"delays,omitempty"`
}

// CallFiles reads a Request from inPath and writes the Response to outPath.
func CallFiles(inPath, outPath string) error {
	buf, err := os.ReadFile(inPath)
	if err != nil {
		return err
	}
	var req Request
	resp := Response{}
	if err := json.Unmarshal(buf, &req); err != nil {
		resp.Error = fmt.Sprintf("bad request: %v", err)
	} else {
		resp = Call(req)
	}
	out, err := json.Marshal(resp)
	if err != nil {
		return err
	}
	return os.WriteFile(outPath, out, 0o600)
}

// Call dispatches one request.
func Call(req Request) Response {
	switch req.Method {
	case "script":
		r := RunScript(req.Script, req.Config, req.ProfileName)
		return Response{Config: r.Config, Logs: r.Logs, Error: r.Error}
	case "seal", "open":
		data, err := os.ReadFile(req.In)
		if err != nil {
			return Response{Error: err.Error()}
		}
		var out []byte
		if req.Method == "seal" {
			out, err = Seal(data, req.Passphrase)
		} else {
			out, err = Open(data, req.Passphrase)
		}
		if err != nil {
			return Response{Error: err.Error()}
		}
		if err := os.WriteFile(req.Out, out, 0o600); err != nil {
			return Response{Error: err.Error()}
		}
		return Response{}
	case "delay":
		if req.URL == "" {
			req.URL = "https://www.gstatic.com/generate_204"
		}
		if req.TimeoutMs <= 0 {
			req.TimeoutMs = 5000
		}
		return Response{Delays: Delays(req.Proxies, req.URL, time.Duration(req.TimeoutMs)*time.Millisecond, req.Concurrency)}
	default:
		return Response{Error: fmt.Sprintf("unknown method %q", req.Method)}
	}
}
