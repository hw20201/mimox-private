# MimoX

A proxy client for Android and Windows: a Flutter UI on an embedded
[mihomo](https://github.com/MetaCubeX/mihomo) core, with an optional
[Xray](https://github.com/XTLS/Xray-core) plugin for nodes mihomo cannot run.

- Subscriptions, share links, Clash YAML and Xray JSON import; a node library
  with its own rules or rules borrowed from a subscription.
- Per-node engine (mihomo or Xray, chosen automatically), node form for
  VLESS / VMess / Trojan / Shadowsocks / Hysteria2 / TUIC / AnyTLS / WireGuard /
  SOCKS5 / HTTP checked against both cores.
- Earth home page, standard and advanced dashboards.
- Android: VpnService with per-app modes. Windows: system proxy, TUN through a
  restricted service (`mimox-svc`) with per-program policy groups, tray.
- In-app updates from this repository's GitHub Releases.
- Process proxy without TUN (WinDivert) — M6a prototype under test, see
  [`docs/M6a.md`](docs/M6a.md).

Design and status: [`docs/SPEC.md`](docs/SPEC.md) and one file per milestone
in [`docs/`](docs/).

## Build

Requirements: Flutter (stable), Go 1.27+, Android SDK + NDK, Visual Studio
(Desktop C++) for Windows.

```powershell
# Cores
pwsh core/build_android.ps1        # android/app/src/main/jniLibs/<abi>/libmimox_core.so
pwsh core/build_desktop.ps1        # build/core/mimox-core.exe, mimox-svc.exe
pwsh plugins/xray/build.ps1 -Android -Windows   # libxray.so, build/core/xray.exe

# Apps
flutter build apk --release --split-per-abi
flutter build windows --release    # build/windows/x64/runner/Release
```

Windows note: build from a path without non-ASCII characters (the Android
Gradle plugin refuses them).

Tests: `flutter test` and `go test ./...` in `core/` (the Xray acceptance tests
need `build/core/xray.exe`).

## Releases (what the in-app updater reads)

1. Set the same version in `pubspec.yaml` (`version: X.Y.Z+N`) and
   `lib/app/version.dart` (`appVersion`); a test keeps them equal.
2. Build as above and name the files:
   - `MimoX-X.Y.Z-android-arm64-v8a.apk`, `…-android-armeabi-v7a.apk`,
     `…-android-x86_64.apk` (optionally `…-android-universal.apk`);
   - `MimoX-X.Y.Z-windows-x64.zip` (the contents of the Release folder).
3. Create a GitHub release with the tag `vX.Y.Z`, the notes in the body (shown
   in the update dialog), and the files above as assets. The repository must
   be public: the app reads `releases/latest` without signing in.

The app checks after connecting (through its own proxy port, at most every
6 hours; can be switched off) and from 设置 → 关于 → 检查更新. Android hands the
APK to the system installer; Windows replaces the app folder after quitting
and starts the new version. A version can be skipped.

## License

GPL-3.0, see [LICENSE](LICENSE). Earth textures: NASA Blue Marble / Black
Marble (public domain); clouds: Solar System Scope (CC BY 4.0).
