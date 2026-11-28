package tools

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func run(t *testing.T, js, cfg string) ScriptResult {
	t.Helper()
	return RunScript(js, []byte(cfg), "机场A")
}

func TestScriptClashVergeRevStyle(t *testing.T) {
	// A typical community script: add a group, prepend rules, tweak dns.
	js := `
function main(config, profileName) {
  console.log("profile", profileName, {n: config.proxies.length});
  const names = config.proxies.map(p => p.name);
  config["proxy-groups"].unshift({name: "AI", type: "select", proxies: names});
  config.rules = ["DOMAIN-SUFFIX,openai.com,AI", ...config.rules];
  config.dns = {...(config.dns || {}), enable: true};
  return config;
}`
	cfg := `{"proxies":[{"name":"a"},{"name":"b"}],"proxy-groups":[{"name":"G","type":"select","proxies":["a"]}],"rules":["MATCH,G"]}`
	r := run(t, js, cfg)
	if r.Error != "" {
		t.Fatal(r.Error)
	}
	var out map[string]any
	if err := json.Unmarshal(r.Config, &out); err != nil {
		t.Fatal(err)
	}
	groups := out["proxy-groups"].([]any)
	if groups[0].(map[string]any)["name"] != "AI" || len(groups) != 2 {
		t.Fatalf("groups: %v", groups)
	}
	if out["rules"].([]any)[0] != "DOMAIN-SUFFIX,openai.com,AI" {
		t.Fatalf("rules: %v", out["rules"])
	}
	if len(r.Logs) != 1 || r.Logs[0] != `profile 机场A {"n":2}` {
		t.Fatalf("logs: %q", r.Logs)
	}
}

func TestScriptErrors(t *testing.T) {
	cases := map[string]string{
		"no main":      `var x = 1`,
		"syntax":       `function main(c) { return c `,
		"throws":       `function main(c) { throw new Error("boom") }`,
		"no return":    `function main(c) { c.x = 1 }`,
		"array":        `function main(c) { return [] }`,
		"timeout":      `function main(c) { while (true) {} }`,
		"no fs":        `function main(c) { require("fs"); return c }`,
		"no timers":    `function main(c) { setTimeout(()=>{}, 1); return c }`,
		"no fetch":     `function main(c) { fetch("http://x"); return c }`,
	}
	for name, js := range cases {
		r := run(t, js, `{}`)
		if r.Error == "" {
			t.Errorf("%s: expected an error", name)
		}
		if name == "throws" && !strings.Contains(r.Error, "boom") {
			t.Errorf("throws: %s", r.Error)
		}
		if name == "timeout" && !strings.Contains(r.Error, "longer than") {
			t.Errorf("timeout: %s", r.Error)
		}
	}
}

func TestScriptAsyncMain(t *testing.T) {
	r := run(t, `async function main(c) { c.ok = true; return c }`, `{}`)
	if r.Error != "" || string(r.Config) != `{"ok":true}` {
		t.Fatalf("%s %s", r.Error, r.Config)
	}
}

func TestSealRoundTrip(t *testing.T) {
	plain := bytes.Repeat([]byte("mimox backup "), 1000)
	s, err := Seal(plain, "口令 pass")
	if err != nil {
		t.Fatal(err)
	}
	if !IsSealed(s) || bytes.Contains(s, []byte("mimox backup")) {
		t.Fatal("not sealed")
	}
	got, err := Open(s, "口令 pass")
	if err != nil || !bytes.Equal(got, plain) {
		t.Fatalf("open: %v", err)
	}
	if _, err := Open(s, "wrong"); err != ErrBadPassphrase {
		t.Fatalf("wrong pass: %v", err)
	}
	s[len(s)-1] ^= 1
	if _, err := Open(s, "口令 pass"); err != ErrBadPassphrase {
		t.Fatalf("tampered: %v", err)
	}
	s[len(s)-1] ^= 1
	s[13] ^= 1 // header (memory parameter) is authenticated
	if _, err := Open(s, "口令 pass"); err == nil {
		t.Fatal("tampered header accepted")
	}
}

// A proxy that cannot be built, and one that answers nothing, both -1.
func TestDelaysFailures(t *testing.T) {
	r := Call(Request{Method: "delay", URL: "http://127.0.0.1:1/", TimeoutMs: 1500, Proxies: []map[string]any{
		{"name": "bad", "type": "nope"},
		{"name": "dead", "type": "socks5", "server": "127.0.0.1", "port": 1},
	}})
	if r.Error != "" || r.Delays["bad"] != -1 || r.Delays["dead"] != -1 || len(r.Delays) != 2 {
		t.Fatalf("%+v", r)
	}
}

// A working proxy (a direct one, to a local server) gets its delay.
func TestDelaysOK(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(204) }))
	defer srv.Close()
	r := Call(Request{Method: "delay", URL: srv.URL, TimeoutMs: 3000, Proxies: []map[string]any{{"name": "d", "type": "direct"}}})
	if r.Error != "" || r.Delays["d"] <= 0 {
		t.Fatalf("%+v", r)
	}
}
