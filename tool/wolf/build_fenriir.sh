#!/usr/bin/env bash
# Cross-compile fenriir-jni to Android .so files on an x86_64 CI runner.
set -euo pipefail

if [ -z "${1:-}" ]; then
  echo "usage: build_fenriir.sh <jniLibs-dir>" >&2
  exit 2
fi
# The caller passes a path relative to the repo root, but this script cd's
# into tool/wolf/fenriir-jni before staging. Resolve it to an absolute path
# up front or the .so files land in the wrong directory and the APK ships
# without the native library.
ORIGIN="$(pwd)"
case "$1" in
  /*) JNIROOT="$1" ;;
  *) JNIROOT="$ORIGIN/$1" ;;
esac

cd "$(dirname "$0")/fenriir-jni"

rustup target add aarch64-linux-android x86_64-linux-android

# Point the linker at the NDK clang for each ABI.
# Discover the NDK root across the env vars and paths used by the different
# setup actions on GitHub-hosted runners.
for candidate in \
    "${ANDROID_NDK_HOME:-}" \
    "${ANDROID_NDK_ROOT:-}" \
    "${ANDROID_SDK_ROOT:-}/ndk/27.2.12479018" \
    "${ANDROID_HOME:-}/ndk/27.2.12479018" \
    "/usr/local/lib/android/sdk/ndk/27.2.12479018" \
    "$HOME/Android/Sdk/ndk/27.2.12479018"; do
  if [ -n "$candidate" ] && [ -d "$candidate/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
    NDK="$candidate"
    break
  fi
done
if [ -z "${NDK:-}" ] || [ ! -d "${NDK}/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
  NDK="$(find "${ANDROID_SDK_ROOT:-/usr/local/lib/android/sdk}" "${ANDROID_HOME:-/usr/local/lib/android/sdk}" /usr/local/lib/android/sdk -maxdepth 3 -type d -name '27.2.12479018' 2>/dev/null | head -n1 || true)"
fi
if [ -z "${NDK:-}" ] || [ ! -d "${NDK}/toolchains/llvm/prebuilt/linux-x86_64/bin" ]; then
  echo "::error::NDK 27.2.12479018 not found" >&2
  exit 1
fi
NDK="${NDK}"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"

mkdir -p "$TOOLCHAIN" 2>/dev/null || true

cat > "$HOME/.cargo/config.toml" <<CFG
[target.aarch64-linux-android]
linker = "$TOOLCHAIN/aarch64-linux-android24-clang"

[target.x86_64-linux-android]
linker = "$TOOLCHAIN/x86_64-linux-android24-clang"
CFG

export AR_aarch64_linux_android="$TOOLCHAIN/llvm-ar"
export AR_x86_64_linux_android="$TOOLCHAIN/llvm-ar"
export CC_aarch64_linux_android="$TOOLCHAIN/aarch64-linux-android24-clang"
export CC_x86_64_linux_android="$TOOLCHAIN/x86_64-linux-android24-clang"

for target in aarch64-linux-android x86_64-linux-android; do
  cargo build --release --target "$target"
done

# Stage into jniLibs
mkdir -p "$JNIROOT/arm64-v8a" "$JNIROOT/x86_64"
cp "target/aarch64-linux-android/release/libfenriir_jni.so" "$JNIROOT/arm64-v8a/libfenriir_jni.so"
cp "target/x86_64-linux-android/release/libfenriir_jni.so" "$JNIROOT/x86_64/libfenriir_jni.so"
echo "staged fenriir_jni .so files to $JNIROOT"
