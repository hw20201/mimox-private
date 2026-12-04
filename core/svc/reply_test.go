package svc

import (
	"bufio"
	"encoding/json"
	"net"
	"os"
	"testing"
)

// replyOnce answers one request on a pipe with line, as a service would.
func replyOnce(t *testing.T, line string) net.Conn {
	t.Helper()
	client, server := net.Pipe()
	go func() {
		defer server.Close()
		if _, err := bufio.NewReader(server).ReadBytes('\n'); err != nil {
			return
		}
		server.Write([]byte(line + "\n"))
	}()
	return client
}

// The status replies of testdata/status_replies.json come out of the pipe
// as the service sent them: a field it left out stays out. The app decodes
// the same file (test/core_bridge/tun_service_capture_test.dart), so a reply
// that is not a status is unknown there, not off.
func TestCallRawKeepsTheReply(t *testing.T) {
	b, err := os.ReadFile("testdata/status_replies.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases []struct{ Name, Reply string }
	if err := json.Unmarshal(b, &cases); err != nil {
		t.Fatal(err)
	}
	for _, c := range cases {
		got, err := CallRaw(replyOnce(t, c.Reply), Request{Cmd: "status"})
		if err != nil || string(got) != c.Reply {
			t.Errorf("%s: got %s, %v; want %s", c.Name, got, err, c.Reply)
		}
	}
}

func TestCallRawRefusesAReplyThatIsNotJSON(t *testing.T) {
	for _, line := range []string{"not json", `{"ok":true`, ""} {
		if got, err := CallRaw(replyOnce(t, line), Request{Cmd: "status"}); err == nil {
			t.Errorf("%q: got %s", line, got)
		}
	}
}
