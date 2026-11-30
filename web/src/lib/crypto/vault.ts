// Local secrets at rest. A non-extractable AES-256-GCM WebCrypto key is
// generated once per browser and kept in IndexedDB (the browser stores it;
// script can use it but never read its bytes). It wraps the 32-byte state
// key that seals the MLS device state, the backup key, and the local copy
// of decrypted posts.

import { concatBytes } from "./bytes";
import type { KV } from "./kv";

export interface SecretBox {
  seal(plaintext: Uint8Array): Promise<Uint8Array>;
  open(sealed: Uint8Array): Promise<Uint8Array>;
}

const AD = new TextEncoder().encode("breuer local v1");

function buf(b: Uint8Array): ArrayBuffer {
  return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) as ArrayBuffer;
}

export class WebCryptoBox implements SecretBox {
  constructor(private key: CryptoKey) {}

  static async load(kv: KV, name = "vault-key"): Promise<WebCryptoBox> {
    let key = await kv.get<CryptoKey>(name);
    if (!key) {
      key = await crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
      await kv.set(name, key);
    }
    return new WebCryptoBox(key);
  }

  async seal(plaintext: Uint8Array) {
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = new Uint8Array(
      await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: AD }, this.key, buf(plaintext)),
    );
    return concatBytes([iv, ct]);
  }

  async open(sealed: Uint8Array) {
    if (sealed.length < 12 + 16) throw new Error("sealed value too short");
    return new Uint8Array(
      await crypto.subtle.decrypt(
        { name: "AES-GCM", iv: buf(sealed.subarray(0, 12)), additionalData: AD },
        this.key,
        buf(sealed.subarray(12)),
      ),
    );
  }
}
