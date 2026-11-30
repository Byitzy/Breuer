#!/usr/bin/env bash
# Builds the shared crypto core (../crypto, Rust) for iOS and puts it where
# project.yml expects it:
#
#   Vendor/BreuerCrypto.xcframework       static library, C header and module map
#                                         (Clang module BreuerCryptoFFI)
#   Vendor/BreuerCrypto/BreuerCrypto.swift the generated UniFFI Swift binding
#
# Run on a Mac with Xcode and rustup, then run `xcodegen`. Vendor/ is
# generated and not committed; run this again whenever crypto/ changes.
set -euo pipefail

cd "$(dirname "$0")/.."
IOS_DIR="$(pwd)"
CRYPTO_DIR="$(cd "$IOS_DIR/../crypto" && pwd)"
OUT="$IOS_DIR/Vendor"
DEVICE_TARGET=aarch64-apple-ios
SIM_TARGETS=(aarch64-apple-ios-sim x86_64-apple-ios)

for tool in cargo rustup xcodebuild lipo; do
  command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 1; }
done

rustup target add "$DEVICE_TARGET" "${SIM_TARGETS[@]}"

# Same minimum as the app (project.yml deploymentTarget).
export IPHONEOS_DEPLOYMENT_TARGET=17.0

for target in "$DEVICE_TARGET" "${SIM_TARGETS[@]}"; do
  echo "building $target"
  (cd "$CRYPTO_DIR" && cargo build --release --locked --lib --target "$target")
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/headers" "$WORK/sim"

cp "$CRYPTO_DIR/bindings/swift/BreuerCryptoFFI.h" "$WORK/headers/BreuerCryptoFFI.h"
cp "$CRYPTO_DIR/bindings/swift/BreuerCryptoFFI.modulemap" "$WORK/headers/module.modulemap"

SIM_LIBS=()
for target in "${SIM_TARGETS[@]}"; do
  SIM_LIBS+=("$CRYPTO_DIR/target/$target/release/libbreuer_crypto.a")
done
lipo -create "${SIM_LIBS[@]}" -output "$WORK/sim/libbreuer_crypto.a"

mkdir -p "$OUT/BreuerCrypto"
rm -rf "$OUT/BreuerCrypto.xcframework"
xcodebuild -create-xcframework \
  -library "$CRYPTO_DIR/target/$DEVICE_TARGET/release/libbreuer_crypto.a" -headers "$WORK/headers" \
  -library "$WORK/sim/libbreuer_crypto.a" -headers "$WORK/headers" \
  -output "$OUT/BreuerCrypto.xcframework"

cp "$CRYPTO_DIR/bindings/swift/BreuerCrypto.swift" "$OUT/BreuerCrypto/BreuerCrypto.swift"

echo "done: $OUT/BreuerCrypto.xcframework and $OUT/BreuerCrypto/BreuerCrypto.swift"
echo "next: xcodegen"
