package main

import "testing"

// The test program against its own server on loopback (no proxy): every
// connection answered, every UDP reply on the right target.
func TestClientAgainstServer(t *testing.T) {
	ready := make(chan string, 1)
	go serve("127.0.0.1:0", ready)
	addr := <-ready
	rep := run(addr, 50, 20, 8)
	if rep.TCPOk != 50 || rep.TCPFail != 0 || rep.TCPExits["127.0.0.1"] != 50 {
		t.Fatalf("tcp %+v", rep)
	}
	if rep.UDPOk != 40 || rep.UDPCrossed != 0 || rep.UDPLost != 0 || rep.UDPExits["127.0.0.1"] != 40 {
		t.Fatalf("udp %+v", rep)
	}
}
