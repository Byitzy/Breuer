// The web app ships a copy of crypto/pkg-web (Vercel cannot build Rust).
// When the crypto sources are present, the copy must match them: run
// `npm run sync-crypto` after rebuilding the WebAssembly package.

import { existsSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const here = dirname(fileURLToPath(import.meta.url));
const source = join(here, "..", "..", "..", "..", "crypto", "pkg-web");
const files = ["breuer_crypto.js", "breuer_crypto.d.ts", "breuer_crypto_bg.wasm", "breuer_crypto_bg.wasm.d.ts"];

describe("crypto package copy", () => {
  it.skipIf(!existsSync(source)).each(files)("%s matches crypto/pkg-web", (f) => {
    expect(readFileSync(join(here, "pkg", f)).equals(readFileSync(join(source, f)))).toBe(true);
  });
});
