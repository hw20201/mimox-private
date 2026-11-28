package svc

import (
	"net"
	"sort"
	"strconv"
	"time"

	"github.com/metacubex/mihomo/tunnel/statistic"
)

// Conn is one connection through the service's TUN, with the program that
// made it (F-PXF-5): the user core only sees the service as its client, so
// the program is known here.
type Conn struct {
	Process string    `json:"process"`
	Path    string    `json:"path,omitempty"`
	Host    string    `json:"host"`
	Network string    `json:"network"`
	Rule    string    `json:"rule"`
	Payload string    `json:"payload,omitempty"`
	Target  string    `json:"target"`
	Up      int64     `json:"up"`
	Down    int64     `json:"down"`
	Start   time.Time `json:"start"`
}

// maxConns caps one reply.
const maxConns = 500

// MihomoConns lists the TUN's connections, newest first.
func MihomoConns() []Conn {
	var out []Conn
	statistic.DefaultManager.Range(func(t statistic.Tracker) bool {
		i := t.Info()
		m := i.Metadata
		if m == nil {
			return true
		}
		host := m.Host
		if host == "" {
			host = m.SniffHost
		}
		if host == "" {
			host = m.DstIP.String()
		}
		c := Conn{
			Process: m.Process,
			Path:    m.ProcessPath,
			Host:    net.JoinHostPort(host, strconv.Itoa(int(m.DstPort))),
			Network: m.NetWork.String(),
			Rule:    i.Rule,
			Payload: i.RulePayload,
			Up:      i.UploadTotal.Load(),
			Down:    i.DownloadTotal.Load(),
			Start:   i.Start,
		}
		if len(i.Chain) > 0 {
			c.Target = i.Chain[0]
		}
		out = append(out, c)
		return true
	})
	sort.Slice(out, func(a, b int) bool { return out[a].Start.After(out[b].Start) })
	if len(out) > maxConns {
		out = out[:maxConns]
	}
	return out
}
