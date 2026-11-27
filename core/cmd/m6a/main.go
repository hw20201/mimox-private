// Command m6a is the controllable test program for the M6a feasibility
// check of the process proxy (SPEC §6.5.9): both ends record the real exit.
//
//	m6a server -listen :9000            (on a machine outside, e.g. a VPS)
//	    TCP :9000 and UDP :9000 / :9001 answer with the source address they saw.
//	m6a client -server HOST:9000 [-tcp 300] [-udp 100] [-parallel 16]
//	    Many short TCP connections, and one UDP socket talking to both UDP
//	    ports at once; prints a JSON report: exits seen by the server, errors,
//	    crossed UDP replies, latency.
//
// Run two copies with different names (A.exe matched by a rule, B.exe not)
// at the same time and compare their exits; read the service's counters with
// `mimox-core svc '{"cmd":"status"}'`.
package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"net"
	"os"
	"sort"
	"strings"
	"sync"
	"time"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: m6a server -listen :9000 | m6a client -server HOST:9000")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "server":
		fs := flag.NewFlagSet("server", flag.ExitOnError)
		listen := fs.String("listen", ":9000", "TCP / UDP address (UDP also on port+1)")
		fs.Parse(os.Args[2:])
		if err := serve(*listen, nil); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	case "client":
		fs := flag.NewFlagSet("client", flag.ExitOnError)
		server := fs.String("server", "", "the m6a server, HOST:PORT")
		nTCP := fs.Int("tcp", 300, "short TCP connections")
		nUDP := fs.Int("udp", 100, "UDP round trips per target (2 targets, 1 socket)")
		par := fs.Int("parallel", 16, "TCP connections at once")
		fs.Parse(os.Args[2:])
		rep := run(*server, *nTCP, *nUDP, *par)
		b, _ := json.MarshalIndent(rep, "", "  ")
		fmt.Println(string(b))
	default:
		os.Exit(2)
	}
}

// serve answers until it fails; ready gets the TCP address once listening.
func serve(listen string, ready chan<- string) error {
	l, err := net.Listen("tcp", listen)
	if err != nil {
		return err
	}
	port := l.Addr().(*net.TCPAddr).Port
	host, _, _ := net.SplitHostPort(listen)
	var udps []*net.UDPConn
	for _, p := range []int{port, port + 1} {
		u, err := net.ListenUDP("udp", &net.UDPAddr{IP: net.ParseIP(host), Port: p})
		if err != nil {
			return err
		}
		udps = append(udps, u)
	}
	for i, u := range udps {
		go func(u *net.UDPConn, tag string) {
			b := make([]byte, 2048)
			for {
				n, from, err := u.ReadFromUDP(b)
				if err != nil {
					return
				}
				u.WriteToUDP([]byte(fmt.Sprintf("SRC %s %s %s", from, tag, b[:n])), from)
			}
		}(u, fmt.Sprintf("port%d", i))
	}
	if ready != nil {
		ready <- l.Addr().String()
	}
	for {
		c, err := l.Accept()
		if err != nil {
			return err
		}
		go func(c net.Conn) {
			defer c.Close()
			fmt.Fprintf(c, "SRC %s\n", c.RemoteAddr())
		}(c)
	}
}

type report struct {
	Program     string         `json:"program"`
	TCPOk       int            `json:"tcp_ok"`
	TCPFail     int            `json:"tcp_fail"`
	TCPExits    map[string]int `json:"tcp_exits"` // exit IP seen by the server → count
	TCPp50ms    float64        `json:"tcp_p50_ms"`
	TCPp99ms    float64        `json:"tcp_p99_ms"`
	UDPOk       int            `json:"udp_ok"`
	UDPLost     int            `json:"udp_lost"`
	UDPCrossed  int            `json:"udp_crossed"` // a reply for the other target
	UDPExits    map[string]int `json:"udp_exits"`
	FirstErrors []string       `json:"first_errors,omitempty"`
}

func ipOf(addr string) string {
	h, _, err := net.SplitHostPort(addr)
	if err != nil {
		return addr
	}
	return h
}

func run(server string, nTCP, nUDP, par int) *report {
	exe, _ := os.Executable()
	rep := &report{Program: exe, TCPExits: map[string]int{}, UDPExits: map[string]int{}}
	var mu sync.Mutex
	fail := func(err error) {
		mu.Lock()
		defer mu.Unlock()
		if len(rep.FirstErrors) < 5 {
			rep.FirstErrors = append(rep.FirstErrors, err.Error())
		}
	}
	var lat []time.Duration
	sem := make(chan struct{}, par)
	var wg sync.WaitGroup
	for i := 0; i < nTCP; i++ {
		wg.Add(1)
		sem <- struct{}{}
		go func() {
			defer wg.Done()
			defer func() { <-sem }()
			t0 := time.Now()
			c, err := net.DialTimeout("tcp", server, 10*time.Second)
			if err != nil {
				mu.Lock()
				rep.TCPFail++
				mu.Unlock()
				fail(err)
				return
			}
			defer c.Close()
			c.SetDeadline(time.Now().Add(10 * time.Second))
			line, err := bufio.NewReader(c).ReadString('\n')
			mu.Lock()
			defer mu.Unlock()
			if err != nil || !strings.HasPrefix(line, "SRC ") {
				rep.TCPFail++
				if err != nil {
					go fail(err)
				}
				return
			}
			rep.TCPOk++
			rep.TCPExits[ipOf(strings.TrimSpace(line[4:]))]++
			lat = append(lat, time.Since(t0))
		}()
	}
	wg.Wait()
	if len(lat) > 0 {
		sort.Slice(lat, func(i, j int) bool { return lat[i] < lat[j] })
		ms := func(d time.Duration) float64 { return float64(d.Microseconds()) / 1000 }
		rep.TCPp50ms = ms(lat[len(lat)/2])
		rep.TCPp99ms = ms(lat[len(lat)*99/100])
	}

	// One UDP socket, two targets (§6.5.9: replies must not cross).
	host, portStr, err := net.SplitHostPort(server)
	if err != nil {
		fail(err)
		return rep
	}
	var port int
	fmt.Sscan(portStr, &port)
	u, err := net.ListenUDP("udp", nil)
	if err != nil {
		fail(err)
		return rep
	}
	defer u.Close()
	targets := []*net.UDPAddr{}
	for _, p := range []int{port, port + 1} {
		a, err := net.ResolveUDPAddr("udp", net.JoinHostPort(host, fmt.Sprint(p)))
		if err != nil {
			fail(err)
			return rep
		}
		targets = append(targets, a)
	}
	pending := map[string]int{} // payload → target index
	b := make([]byte, 2048)
	for i := 0; i < nUDP; i++ {
		for ti, t := range targets {
			payload := fmt.Sprintf("m6a-%d-%d", ti, i)
			pending[payload] = ti
			u.WriteToUDP([]byte(payload), t)
		}
		u.SetReadDeadline(time.Now().Add(2 * time.Second))
		for got := 0; got < len(targets); got++ {
			n, _, err := u.ReadFromUDP(b)
			if err != nil {
				break
			}
			// "SRC <addr> port<k> <payload>"
			f := strings.Fields(string(b[:n]))
			if len(f) != 4 {
				continue
			}
			want, ok := pending[f[3]]
			if !ok {
				continue
			}
			delete(pending, f[3])
			if f[2] != fmt.Sprintf("port%d", want) {
				rep.UDPCrossed++
				continue
			}
			rep.UDPOk++
			rep.UDPExits[ipOf(f[1])]++
		}
	}
	rep.UDPLost = len(pending)
	return rep
}
