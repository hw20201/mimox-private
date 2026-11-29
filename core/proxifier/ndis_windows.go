package proxifier

import (
	"encoding/binary"
	"errors"
	"fmt"
	"slices"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	ndisapi "github.com/wiresock/ndisapi-go"
	"golang.org/x/sys/windows"
)

// The process proxy on Windows Packet Filter (WinpkFilter, the NDIS filter
// driver ProxiFyre uses; SPEC #44). The driver is signed by its vendor and
// installed by the user from the vendor's own release (MimoX does not ship
// it, §6.5 licensing note). MimoX talks to it through ndisapi-go (MIT):
// outbound frames of every Ethernet adapter are tunnelled to this process,
// decided by the same Redirector as the WinDivert engine, and sent on to
// the adapter (pass), up the stack as received (reflect), or dropped.
//
// Differences from WinDivert: there is no SOCKET layer, so the owner of a
// new flow comes from the system tables (Redirector.TableFirst); frames are
// Ethernet (the MAC addresses are swapped on reflection).

// NdisVersion opens the driver and returns its version, or an error when it
// is not installed / not running.
func NdisVersion() (uint32, error) {
	api, err := ndisapi.NewNdisApi()
	if err != nil {
		return 0, fmt.Errorf("Windows Packet Filter driver not available: %w", err)
	}
	defer api.Close()
	if !api.IsDriverLoaded() {
		return 0, errors.New("Windows Packet Filter driver not loaded")
	}
	return api.GetVersion()
}

// NdisEngine is a running process proxy on Windows Packet Filter.
type NdisEngine struct {
	*relay
	api      *ndisapi.NdisApi
	adapters []ndisapi.Handle
	events   []windows.Handle
	// change: signalled by the driver when the adapter list changes.
	change windows.Handle
	// count of adapters taken over, for Stats (read from other goroutines).
	count atomic.Int32

	heldMu sync.Mutex
	held   []ndisHeld
}

var _ Runner = (*NdisEngine)(nil)

type ndisHeld struct {
	buf      *ndisapi.IntermediateBuffer
	adapter  ndisapi.Handle
	deadline time.Time
}

const (
	etherIPv4   = 0x0800
	etherIPv6   = 0x86dd
	etherHdrLen = 14
	medium8023  = 0 // NdisMedium802_3
)

// StartNdis puts every Ethernet adapter's outbound path into tunnel mode and
// starts redirecting the matching programs. Needs administrator rights (the
// service) and the driver.
func StartNdis(cfg Config) (*NdisEngine, error) {
	api, err := ndisapi.NewNdisApi()
	if err != nil {
		return nil, fmt.Errorf("Windows Packet Filter driver not available (install it first): %w", err)
	}
	if !api.IsDriverLoaded() {
		api.Close()
		return nil, errors.New("Windows Packet Filter driver not loaded")
	}
	list, err := api.GetTcpipBoundAdaptersInfo()
	if err != nil {
		api.Close()
		return nil, fmt.Errorf("Windows Packet Filter: adapter list: %w", err)
	}
	r, err := newRelay(cfg)
	if err != nil {
		api.Close()
		return nil, err
	}
	r.redir.TableFirst = true
	e := &NdisEngine{relay: r, api: api}
	e.attach(list)
	// Adapters that come later (a new Wi-Fi, a USB tether, wake from sleep)
	// are taken over too (review 0.7.5 #6): the driver signals list
	// changes, and the list is also read again every few seconds.
	if ev, err := windows.CreateEvent(nil, 1, 0, nil); err == nil {
		if api.SetAdapterListChangeEvent(ev) == nil {
			e.change = ev
		} else {
			windows.CloseHandle(ev)
		}
	}
	if len(e.adapters) == 0 {
		e.closeListeners()
		e.close()
		return nil, errors.New("Windows Packet Filter: no Ethernet / Wi-Fi adapter to filter")
	}
	e.wg.Add(2)
	go e.readLoop()
	go e.heldLoop()
	e.serve()
	return e, nil
}

func (e *NdisEngine) Stop() {
	if e.stopping() {
		return
	}
	// The listeners end their goroutines; the capture loops see done within
	// one wait period. Only then are the adapters and the driver let go.
	e.closeListeners()
	e.wg.Wait()
	e.close()
}

// close returns the adapters to normal (packets flow past the driver
// again), then lets go of the driver. The driver does the same by itself
// when the service dies and its handle closes.
func (e *NdisEngine) close() {
	for i, h := range e.adapters {
		e.api.SetAdapterMode(&ndisapi.AdapterMode{AdapterHandle: h, Flags: 0})
		e.api.SetPacketEvent(h, 0)
		e.api.FlushAdapterPacketQueue(h)
		windows.CloseHandle(e.events[i])
	}
	if e.change != 0 {
		e.api.SetAdapterListChangeEvent(0)
		windows.CloseHandle(e.change)
		e.change = 0
	}
	e.adapters, e.events = nil, nil
	e.api.Close()
}

// Stats adds what this engine knows to the relay's counters.
func (e *NdisEngine) Stats() map[string]int64 {
	m := e.relay.Stats()
	m["adapters"] = int64(e.count.Load())
	m["udp_seen"] = int64(e.redir.SeenLen())
	e.heldMu.Lock()
	m["held"] = int64(len(e.held))
	e.heldMu.Unlock()
	return m
}

// ioctl on the driver; ndisapi-go's ReadPacket reports its result the wrong
// way round, so the requests go through DeviceIoControl directly.
func (e *NdisEngine) ioctl(code uint32, req *ndisapi.EtherRequest, out bool) error {
	size := uint32(unsafe.Sizeof(*req))
	var n uint32
	var o unsafe.Pointer
	var osz uint32
	if out {
		o, osz = unsafe.Pointer(req), size
	}
	return e.api.DeviceIoControl(code, unsafe.Pointer(req), size, o, osz, &n, nil)
}

// attach puts every Ethernet / Wi-Fi adapter of [list] that is not taken
// over yet into tunnel mode, and lets go of those no longer listed. Runs
// before the loops start, then only in readLoop.
func (e *NdisEngine) attach(list *ndisapi.TcpAdapterList) {
	present := map[ndisapi.Handle]bool{}
	for i := 0; i < int(list.AdapterCount) && i < len(list.AdapterHandle); i++ {
		if list.AdapterMediumList[i] != medium8023 {
			continue // WAN / IP-only adapters (a TUN): frames are not Ethernet
		}
		h := list.AdapterHandle[i]
		present[h] = true
		if slices.Contains(e.adapters, h) {
			continue
		}
		ev, err := windows.CreateEvent(nil, 1, 0, nil) // manual reset
		if err != nil {
			continue
		}
		if err := e.api.SetPacketEvent(h, ev); err != nil {
			windows.CloseHandle(ev)
			continue
		}
		if err := e.api.SetAdapterMode(&ndisapi.AdapterMode{AdapterHandle: h, Flags: ndisapi.MSTCP_FLAG_SENT_TUNNEL}); err != nil {
			e.api.SetPacketEvent(h, 0)
			windows.CloseHandle(ev)
			continue
		}
		e.adapters = append(e.adapters, h)
		e.events = append(e.events, ev)
	}
	for i := len(e.adapters) - 1; i >= 0; i-- {
		if !present[e.adapters[i]] {
			windows.CloseHandle(e.events[i])
			e.adapters = slices.Delete(e.adapters, i, i+1)
			e.events = slices.Delete(e.events, i, i+1)
		}
	}
	e.count.Store(int32(len(e.adapters)))
}

func (e *NdisEngine) rescan() {
	if list, err := e.api.GetTcpipBoundAdaptersInfo(); err == nil {
		e.attach(list)
	}
}

func (e *NdisEngine) readLoop() {
	defer e.wg.Done()
	buf := new(ndisapi.IntermediateBuffer)
	lastScan := time.Now()
	for {
		select {
		case <-e.done:
			return
		default:
		}
		waits := e.events
		if e.change != 0 {
			waits = append([]windows.Handle{e.change}, e.events...)
		}
		r, err := windows.WaitForMultipleObjects(waits, false, 200)
		if e.change != 0 && err == nil && r == windows.WAIT_OBJECT_0 {
			windows.ResetEvent(e.change)
			e.rescan()
			lastScan = time.Now()
		} else if time.Since(lastScan) > 5*time.Second {
			e.rescan()
			lastScan = time.Now()
		}
		if err != nil && !errors.Is(err, windows.Errno(windows.WAIT_TIMEOUT)) {
			select {
			case <-e.done:
				return
			case <-time.After(50 * time.Millisecond):
			}
		}
		for i, h := range e.adapters {
			// Reset first, then drain: a frame arriving while draining sets
			// the event again instead of waiting for the timeout.
			windows.ResetEvent(e.events[i])
			for {
				req := ndisapi.EtherRequest{AdapterHandle: h, EthernetPacket: ndisapi.EthernetPacket{Buffer: buf}}
				if e.ioctl(ndisapi.IOCTL_NDISRD_READ_PACKET, &req, true) != nil {
					break
				}
				e.handle(h, buf)
			}
		}
	}
}

// handle decides one outbound frame. [buf] is reused by the caller: a held
// frame is copied.
func (e *NdisEngine) handle(h ndisapi.Handle, buf *ndisapi.IntermediateBuffer) {
	if buf.DeviceFlags&ndisapi.PACKET_FLAG_ON_SEND == 0 {
		e.send(Pass, h, buf) // only the sent path is tunnelled; be safe
		return
	}
	p := framePacket(buf)
	if p == nil {
		e.send(Pass, h, buf)
		return
	}
	act := e.redir.Decide(p, false)
	if act == Hold {
		e.heldMu.Lock()
		if len(e.held) >= 4096 {
			e.heldMu.Unlock()
			e.send(Pass, h, buf)
			return
		}
		c := new(ndisapi.IntermediateBuffer)
		*c = *buf
		e.held = append(e.held, ndisHeld{buf: c, adapter: h, deadline: time.Now().Add(e.cfg.HoldWait)})
		e.heldMu.Unlock()
		return
	}
	e.send(act, h, buf)
}

// heldLoop retries frames whose owner was not in the tables yet.
func (e *NdisEngine) heldLoop() {
	defer e.wg.Done()
	t := time.NewTicker(3 * time.Millisecond)
	defer t.Stop()
	for {
		select {
		case <-e.done:
			return
		case <-t.C:
		}
		e.heldMu.Lock()
		q := e.held
		e.held = nil
		e.heldMu.Unlock()
		if len(q) == 0 {
			continue
		}
		now := time.Now()
		var keep []ndisHeld
		for _, x := range q {
			p := framePacket(x.buf)
			if p == nil {
				e.send(Pass, x.adapter, x.buf)
				continue
			}
			act := e.redir.Decide(p, now.After(x.deadline))
			if act == Hold {
				keep = append(keep, x)
				continue
			}
			e.send(act, x.adapter, x.buf)
		}
		if len(keep) > 0 {
			e.heldMu.Lock()
			e.held = append(keep, e.held...)
			e.heldMu.Unlock()
		}
	}
}

// send passes the frame on to the adapter, or reflects it up the stack as
// a received frame (the rewrite is already in the buffer), or drops it.
func (e *NdisEngine) send(act Action, h ndisapi.Handle, buf *ndisapi.IntermediateBuffer) {
	req := ndisapi.EtherRequest{AdapterHandle: h, EthernetPacket: ndisapi.EthernetPacket{Buffer: buf}}
	switch act {
	case Pass:
		e.ioctl(ndisapi.IOCTL_NDISRD_SEND_PACKET_TO_ADAPTER, &req, false)
	case Reflect:
		reflectFrame(buf.Buffer[:buf.Length])
		buf.DeviceFlags = ndisapi.PACKET_FLAG_ON_RECEIVE
		e.ioctl(ndisapi.IOCTL_NDISRD_SEND_PACKET_TO_MSTCP, &req, false)
	}
}

// framePacket parses the IP packet in an Ethernet frame (nil: not IPv4 /
// IPv6 TCP / UDP, or not one we can rewrite). The slice is cut to the IP
// length, so padding of short frames stays out of the checksums.
func framePacket(buf *ndisapi.IntermediateBuffer) *Packet {
	n := int(buf.Length)
	if n > len(buf.Buffer) {
		return nil
	}
	return ethPacket(buf.Buffer[:n])
}

func ethPacket(frame []byte) *Packet {
	if len(frame) < etherHdrLen+20 {
		return nil
	}
	ip := frame[etherHdrLen:]
	var total int
	switch binary.BigEndian.Uint16(frame[12:14]) {
	case etherIPv4:
		if ip[0]>>4 != 4 {
			return nil
		}
		total = int(binary.BigEndian.Uint16(ip[2:4]))
	case etherIPv6:
		if len(ip) < 40 || ip[0]>>4 != 6 {
			return nil
		}
		total = 40 + int(binary.BigEndian.Uint16(ip[4:6]))
	default:
		return nil
	}
	// A larger IP length than the frame (segmentation offload): leave it.
	if total < 20 || total > len(ip) {
		return nil
	}
	p, err := Parse(ip[:total])
	if err != nil {
		return nil
	}
	return p
}

// reflectFrame swaps the MAC addresses: the frame goes up the stack as if
// it had arrived from the other end.
func reflectFrame(frame []byte) {
	var t [6]byte
	copy(t[:], frame[0:6])
	copy(frame[0:6], frame[6:12])
	copy(frame[6:12], t[:])
}
