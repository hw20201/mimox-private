package tools

import (
	"bytes"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/metacubex/mihomo/adapter"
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

func TestSealEmptyRoundTrip(t *testing.T) {
	s, err := Seal([]byte{}, "pw")
	if err != nil {
		t.Fatal(err)
	}
	if !IsSealed(s) {
		t.Fatal("empty sealed payload rejected by IsSealed")
	}
	got, err := Open(s, "pw")
	if err != nil || len(got) != 0 {
		t.Fatalf("open empty: len=%d err=%v", len(got), err)
	}
}

func TestRunScriptEdgeCases(t *testing.T) {
	// Shadowing global JSON / Array must not panic or break marshaling.
	r := RunScript(`var JSON = null; var Array = null; function main(c) { c.ok = true; return c; }`, []byte(`{}`), "p")
	if r.Error != "" || string(r.Config) != `{"ok":true}` {
		t.Fatalf("shadowed globals: %+v", r)
	}
	// Returning a function, Date, or object with toJSON() => undefined must fail cleanly.
	for _, js := range []string{
		`function main() { return function() {}; }`,
		`function main() { return new Date(0); }`,
		`function main() { return { toJSON: function() { return undefined; } }; }`,
	} {
		bad := RunScript(js, []byte(`{}`), "p")
		if bad.Error == "" {
			t.Fatalf("expected error for %s, got config=%s", js, string(bad.Config))
		}
	}
}

// JSON numbers reach the delay tool as float64; a whole hop-interval must
// still build (mihomo would read float64 30 as "3E+01").
func TestDelaysJSONNumbers(t *testing.T) {
	var m map[string]any
	if err := json.Unmarshal([]byte(`{"name":"h","type":"hysteria2","server":"example.com","port":443,"password":"p","ports":"20000-30000","hop-interval":30}`), &m); err != nil {
		t.Fatal(err)
	}
	if _, err := adapter.ParseProxy(m); err == nil {
		t.Fatal("expected the raw float64 map to fail; mihomo behaviour changed?")
	}
	if _, err := adapter.ParseProxy(wholeNumbersToInt(m).(map[string]any)); err != nil {
		t.Fatalf("normalized map: %v", err)
	}
	if v := wholeNumbersToInt(1.5); v != 1.5 {
		t.Fatalf("fraction changed: %v", v)
	}
	// Values > 2^31-1 (e.g. AmneziaWG uint32 H1..H4) must stay int64 so 32-bit
	// Android (armeabi-v7a) does not overflow int.
	if v, ok := wholeNumbersToInt(float64(3000000000)).(int64); !ok || v != 3000000000 {
		t.Fatalf("expected int64(3000000000), got %T(%v)", v, v)
	}
}
