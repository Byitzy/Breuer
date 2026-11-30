#!/usr/bin/env bash
# Builds the shared encryption core (../crypto) for Android and copies its
# Kotlin bindings into the app.
#
#   app/src/main/jniLibs/<abi>/libbreuer_crypto.so   (arm64-v8a, armeabi-v7a, x86_64, x86)
#   app/src/main/java/center/breuer/crypto/breuer_crypto.kt
#
# It also builds the host library (../crypto/target/release) that the JVM
# unit tests load through JNA.
#
# Needs: rustup, cargo-ndk (cargo install cargo-ndk) and an Android NDK
# (ANDROID_NDK_HOME, or the newest one under $ANDROID_HOME/ndk).
# The .so files are committed: rerun this script and commit them whenever
# the crypto crate or its bindings change.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
android="$(cd "$here/.." && pwd)"
crypto="$(cd "$android/../crypto" && pwd)"

if [ -z "${ANDROID_NDK_HOME:-}" ]; then
  sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  if [ -z "$sdk" ] && [ -f "$android/local.properties" ]; then
    sdk="$(sed -n 's/^sdk\.dir=//p' "$android/local.properties")"
  fi
  if [ -n "$sdk" ] && [ -d "$sdk/ndk" ]; then
    ANDROID_NDK_HOME="$sdk/ndk/$(ls "$sdk/ndk" | sort -V | tail -n 1)"
    export ANDROID_NDK_HOME
  fi
fi
if [ -z "${ANDROID_NDK_HOME:-}" ] || [ ! -d "$ANDROID_NDK_HOME" ]; then
  echo "No Android NDK found. Install one (sdkmanager \"ndk;<version>\") or set ANDROID_NDK_HOME." >&2
  exit 1
fi

rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android i686-linux-android >/dev/null

# Release profile from crypto/Cargo.toml (LTO, one codegen unit), plus
# stripped symbols so the libraries stay small.
export CARGO_PROFILE_RELEASE_STRIP=symbols

jni="$android/app/src/main/jniLibs"
rm -rf "$jni"
mkdir -p "$jni"
(cd "$crypto" && cargo ndk --platform 26 \
  -t arm64-v8a -t armeabi-v7a -t x86_64 -t x86 \
  -o "$jni" build --release)

# Host library for the JVM unit tests (not packaged into the app).
(cd "$crypto" && cargo build --release)

mkdir -p "$android/app/src/main/java/center/breuer/crypto"
cp "$crypto/bindings/kotlin/center/breuer/crypto/breuer_crypto.kt" \
  "$android/app/src/main/java/center/breuer/crypto/breuer_crypto.kt"

echo
echo "Native libraries:"
find "$jni" -name '*.so' -exec ls -l {} \; | awk '{print $5, $9}'
