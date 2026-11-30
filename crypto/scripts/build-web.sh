#!/usr/bin/env bash
# Builds the WebAssembly package for the web app into pkg-web/:
# breuer_crypto.js (ES module, wasm-bindgen "web" target),
# breuer_crypto_bg.wasm and the TypeScript declarations. The output is
# committed: the web app's build (Vercel) cannot run cargo.
#
# Needs the wasm32-unknown-unknown target and wasm-bindgen-cli at exactly the
# wasm-bindgen version in Cargo.lock (installed into ~/.cargo/bin if missing).
# If wasm-opt (binaryen) is on PATH, the .wasm is also optimized for size.
# Run from anywhere.
set -euo pipefail
cd "$(dirname "$0")/.."

WASM_BINDGEN_VERSION=0.2.130
OUT=pkg-web

rustup target add wasm32-unknown-unknown >/dev/null 2>&1 || true

if ! command -v wasm-bindgen >/dev/null 2>&1 \
  || [ "$(wasm-bindgen --version | awk '{print $2}')" != "$WASM_BINDGEN_VERSION" ]; then
  cargo install wasm-bindgen-cli --version "$WASM_BINDGEN_VERSION" --locked
fi

cargo build --release --target wasm32-unknown-unknown --features wasm

rm -rf "$OUT"
wasm-bindgen --target web --out-dir "$OUT" \
  target/wasm32-unknown-unknown/release/breuer_crypto.wasm

if command -v wasm-opt >/dev/null 2>&1; then
  wasm-opt -Oz \
    -o "$OUT/breuer_crypto_bg.opt.wasm" "$OUT/breuer_crypto_bg.wasm"
  mv "$OUT/breuer_crypto_bg.opt.wasm" "$OUT/breuer_crypto_bg.wasm"
else
  echo "wasm-opt not found; skipping size optimization."
fi

# wasm-bindgen writes a .gitignore ("*") into the output directory; the
# files are meant to be committed, so remove it.
rm -f "$OUT/.gitignore"

ls -l "$OUT"
