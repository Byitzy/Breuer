// Copies the WebAssembly build of the shared encryption core (crypto/pkg-web)
// into the web app. Vercel builds only web/ and cannot run cargo, so the
// copies are committed. Run after crypto/scripts/build-web.sh:
//
//   npm run sync-crypto
//
// Everything goes to src/lib/crypto/pkg/: the JavaScript glue, its type
// declarations and the .wasm. The glue finds the .wasm with
// `new URL("breuer_crypto_bg.wasm", import.meta.url)`, which the bundler
// turns into a static asset with a content hash in its name (so a changed
// module is never served from a stale cache). src/lib/crypto/wasm.ts
// imports the glue lazily, in the browser only.

import { copyFileSync, existsSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const web = join(dirname(fileURLToPath(import.meta.url)), "..");
const src = join(web, "..", "crypto", "pkg-web");
const pkgDir = join(web, "src", "lib", "crypto", "pkg");

if (!existsSync(join(src, "breuer_crypto_bg.wasm"))) {
  console.error(`Missing ${src}. Build it first: cd crypto && ./scripts/build-web.sh`);
  process.exit(1);
}
mkdirSync(pkgDir, { recursive: true });

for (const f of ["breuer_crypto.js", "breuer_crypto.d.ts", "breuer_crypto_bg.wasm", "breuer_crypto_bg.wasm.d.ts"]) {
  copyFileSync(join(src, f), join(pkgDir, f));
}
console.log("Synced crypto/pkg-web into src/lib/crypto/pkg.");
