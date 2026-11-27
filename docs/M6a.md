# M6a — Process proxy feasibility (WinDivert)

SPEC §6.5.1–§6.5.3, §6.5.9. 2026-11-27. **M6b (user features) waits for the
numbers below** — §6.5.9: "M6a 不达标 → … 不进入 M6b".

## What is built

| Part | Where |
|------|-------|
| Packet parse / rewrite, checksums (IPv4 / IPv6, TCP / UDP) | `core/proxifier/packet.go` |
| Per-flow NAT for reflection, flow-owner table, rule matcher, per-packet decision + counters | `core/proxifier/redirect.go` |
| System-table fallback (`GetExtendedTcpTable` / `GetExtendedUdpTable`), PID → (creation time, path) | `core/proxifier/sys_windows.go` |
| WinDivert 2.2 binding (loaded at run time) | `core/proxifier/divert_windows.go` |
| Engine: SOCKET + NETWORK handles, hold-and-retry, TCP listener, UDP socket, socks5 hand-over | `core/proxifier/engine_windows.go` |
| Service commands `proxify` / `proxify_stop`, counters in `status` | `core/svc/server.go`, `cmd/mimox-svc` |
| Test program (both ends record the exit) | `core/cmd/m6a` |
| App: 设置 → 桌面 → TUN 与按程序分流 → 进程代理（不开 TUN，M6a 预览） | `lib/ui/tun_page.dart` |

### Data path (§6.5.2)

```
SOCKET layer (sniff): connect / bind / close → owner table  (FlowKey → PID, creation time, path)
NETWORK layer: outbound !loopback tcp|udp
  ├ reply from our listener (src port = listener)  → NAT[dst port] → back to the app as from the remote
  ├ flow in NAT                                    → reflect to the listener
  ├ new flow (SYN / UDP), owner unknown            → hold ≤ 50 ms for the SOCKET event,
  │                                                  then the system tables, then pass (miss)
  ├ owner matches a rule: core / listener          → NAT port p, reflect:  R:p → A:<listener>  (inbound)
  │                       direct → pass, reject → drop
  ├ TCP of a matching program without our SYN      → pass, counted "preexisting"
  └ everything else                                → pass
listener (in the service): peer (R, p) → NAT → original R:r → socks5 to the user core's
  listener (forced group) or main listener (its rules) — same listeners as the TUN (M5)
```

Every reflected flow gets its own NAT port, so one UDP socket talking to
several remotes (even on one IP) keeps its replies apart. The listeners serve
only reflected flows (anything else is closed).

Difference from §6.5.3: the hand-over is socks5 to the user core (as the TUN
in M5 does), not `tunnel.HandleTCPConn` in the same process. The forced group
is exact (a listener bound to the group); for "按配置规则" the core sees the
service as the source, so the core's own `PROCESS-NAME` rules do not apply to
these flows (the program rules in MimoX do).

## Verified here (no driver)

- `go test ./proxifier`: parse / rewrite / checksums for v4 and v6; TCP
  reflection both ways; one UDP socket, two remotes on the same IP → two NAT
  ports, replies to the right flow; hold → owner found; miss counting; system
  table fallback; pre-existing TCP not taken over; reject drops; NAT full and
  expiry; the system-table lookup finds this test's own TCP and UDP sockets.
- `go test ./svc`: `proxify` and the TUN exclude each other; rules update in
  place; a new account restarts; bad rules refused; the watchdog stops it too.
- `go test ./cmd/m6a`: the test program against its own server.

Not verified: anything with the driver loaded. WinDivert could not be fetched
here (Windows Defender blocks the official zip as potentially unwanted); the
WINDIVERT_ADDRESS layout and the SOCKET-layer address order follow the 2.2
headers and are checked by these runs.

## How to run M6a

1. Put `WinDivert.dll` and `WinDivert64.sys` (2.2.2, x64) into
   `plugins/windivert/` before building, or next to `mimox-svc.exe`, and
   reinstall the service (设置 → 桌面 → TUN 与按程序分流 → 卸载 / 安装服务).
2. On a machine outside (a VPS): `m6a server -listen :9000` (Linux build:
   `GOOS=linux go build ./cmd/m6a`); open TCP 9000 and UDP 9000–9001.
3. Locally: copy `m6a.exe` to `A.exe` and `B.exe`. In MimoX add a program rule
   `A.exe` → a policy group whose node exits elsewhere; switch on
   「进程代理（不开 TUN，M6a 预览）」; connect.
4. Run both at once:
   `A.exe client -server VPS:9000 -tcp 1000 -udp 200` and the same with `B.exe`.
   A's `tcp_exits` / `udp_exits` must be the node's IP, B's your own; `udp_crossed` 0.
5. Read the counters: 进程代理计数 on the page, or
   `mimox-core svc "{\"cmd\":\"status\"}"`.
6. Repeat with IPv6 (`-server [v6]:9000`), with A already connected before
   switching on (pre-existing), with the group deleted (A must fail, not go
   direct), and stop the service (A goes direct, §6.5.5 table).
7. Throughput / CPU of B with and without the process proxy (e.g. a large
   download), compare.

## Results (fill in)

| §6.5.9 item | Result |
|-------------|--------|
| A via node, B unchanged (exits) | |
| Short TCP: misses / misjudged (counters) | |
| One UDP socket, two targets: crossed replies | |
| IPv4 / IPv6 | |
| Connections from before: not taken over (`preexisting`) | |
| Forced group deleted → new connections refused | |
| Service stopped → as in §6.5.5 | |
| B's throughput / CPU with vs without | |
| Connections page / matched rule / server-side exit agree | |
