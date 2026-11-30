#!/usr/bin/env bash
# Regenerates the Swift and Kotlin bindings in bindings/ from the compiled
# library (UniFFI "library mode"). Run from anywhere.
set -euo pipefail
cd "$(dirname "$0")/.."

cargo build --lib
case "$(uname -s)" in
  Darwin) LIB=target/debug/libbreuer_crypto.dylib ;;
  *) LIB=target/debug/libbreuer_crypto.so ;;
esac

rm -rf bindings/swift bindings/kotlin
for lang in swift kotlin; do
  cargo run --quiet --features bindgen --bin uniffi-bindgen -- \
    generate --library "$LIB" --language "$lang" --out-dir "bindings/$lang" --no-format
done

# The repository allows no emoji characters. UniFFI's generated C header
# marks two comments with a warning-sign emoji; strip it.
python3 - bindings <<'PY'
import pathlib, re, sys
pattern = re.compile("[" + chr(0x2600) + "-" + chr(0x27BF) + chr(0xFE0F) + "] ?")
for path in pathlib.Path(sys.argv[1]).rglob("*"):
    if path.is_file():
        text = path.read_text(encoding="utf-8")
        cleaned = pattern.sub("", text)
        if cleaned != text:
            path.write_text(cleaned, encoding="utf-8")
PY
echo "Bindings written to bindings/swift and bindings/kotlin."
