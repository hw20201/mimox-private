# mimox_script

The override-script sandbox (SPEC §3.11): QuickJS through rquickjs, exposed
through a small C ABI and loaded by `lib/core_bridge/script_bridge.dart`.

It lives outside the core on purpose: the core can be updated without touching
the script engine, and the engine is the same whatever core runs the tunnel.
The sandbox matches what the Go core's goja version did: `main(config,
profileName)`, `console.*` only, one second, 16 MB of output.

```sh
# Android (both ABIs) - needs the NDK:
rust/mimox_script/build_android.sh "$ANDROID_NDK_HOME"

# Host build for `tool/verify_script_bridge.dart` and the bridge tests:
cargo build --release --manifest-path rust/mimox_script/Cargo.toml
MIMOX_SCRIPT_LIB=$PWD/rust/mimox_script/target/release/libmimox_script.so \
  dart run tool/verify_script_bridge.dart
```

Without the library the app falls back to the core's own script engine, so a
build that skips this step still works.
