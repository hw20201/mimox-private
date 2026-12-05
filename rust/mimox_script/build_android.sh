#!/usr/bin/env bash
# Builds libmimox_script.so for the Android ABIs and copies it into jniLibs.
#
# The script sandbox is a separate Rust library (not part of the core), so a
# core update never touches it. Run from the repo root:
#
#   rust/mimox_script/build_android.sh [ndk-dir] [abi...]
#
# Defaults to the NDK under $ANDROID_NDK_HOME and both shipped ABIs.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
ndk="${1:-${ANDROID_NDK_HOME:-}}"
if [[ -z "$ndk" || ! -d "$ndk" ]]; then
  echo "usage: $0 <ndk-dir> [abi...]" >&2
  exit 2
fi
shift || true
abis=("$@")
[[ ${#abis[@]} -eq 0 ]] && abis=(arm64-v8a x86_64)

ndkbin="$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin"
sysroot="$ndk/toolchains/llvm/prebuilt/linux-x86_64/sysroot"
export CC="$ndkbin/clang"
export AR="$ndkbin/llvm-ar"

target_of() {
  case "$1" in
    arm64-v8a) echo aarch64-linux-android ;;
    x86_64) echo x86_64-linux-android ;;
    armeabi-v7a) echo armv7-linux-androideabi ;;
    x86) echo i686-linux-android ;;
    *) echo "unknown abi $1" >&2; exit 2 ;;
  esac
}

for abi in "${abis[@]}"; do
  target="$(target_of "$abi")"
  upper="${target//-/_}"
  export "CC_$upper=$ndkbin/clang"
  export "AR_$upper=$ndkbin/llvm-ar"
  export "CARGO_TARGET_${upper^^}_LINKER=$ndkbin/${target}24-clang"
  export "CFLAGS_$upper=--target=${target}24 --sysroot=$sysroot -DNDEBUG"
  export "BINDGEN_EXTRA_CLANG_ARGS_$upper=--target=${target}24 --sysroot=$sysroot"
  echo "== $abi ($target)"
  cargo build --locked --release --target "$target" --manifest-path "$here/Cargo.toml"
  mkdir -p "$repo/android/app/src/main/jniLibs/$abi"
  cp "$here/target/$target/release/libmimox_script.so" "$repo/android/app/src/main/jniLibs/$abi/"
done
ls -l "$repo"/android/app/src/main/jniLibs/*/libmimox_script.so
