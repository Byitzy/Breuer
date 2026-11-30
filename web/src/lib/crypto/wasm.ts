// Lazy loader for the WebAssembly encryption core. Browser only: the glue
// is imported on demand (never during server rendering) and fetches the
// .wasm that the bundler emitted next to it (see scripts/sync-crypto.mjs).
// Node tests call `setCryptoModule` with a module initialized by `initSync`.

export type CryptoModule = typeof import("./pkg/breuer_crypto.js");

let loaded: Promise<CryptoModule> | undefined;

/** Tests (Node): provide an already initialized module. */
export function setCryptoModule(mod: CryptoModule) {
  loaded = Promise.resolve(mod);
}

export function loadCrypto(): Promise<CryptoModule> {
  if (!loaded) {
    if (typeof window === "undefined") {
      return Promise.reject(new Error("The encryption module runs in the browser only."));
    }
    const p = (async () => {
      const mod = await import("./pkg/breuer_crypto.js");
      await mod.default();
      return mod;
    })();
    p.catch(() => {
      if (loaded === p) loaded = undefined;
    });
    loaded = p;
  }
  return loaded;
}
