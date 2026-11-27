# WinDivert (M6 process proxy)

The process proxy without TUN (`core/proxifier`, M6a) loads `WinDivert.dll`
and `WinDivert64.sys` from the TUN service's folder.

Put the two files from the official **WinDivert 2.2.2** release here:
https://github.com/basil00/WinDivert/releases/tag/v2.2.2 → `WinDivert-2.2.2-A.zip`
→ `x64/WinDivert.dll`, `x64/WinDivert64.sys` (signed by the author; LGPLv3 /
GPLv2). The Windows build copies them next to `mimox-svc.exe`, and
`mimox-svc install` copies them into `%ProgramFiles%\MimoX`.

They are not committed: antivirus products often flag WinDivert (the same
driver is used by cheat tools). Whether to allow it on a machine is the
owner's decision.
