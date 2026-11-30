// Test helpers (Node): loads the real WebAssembly module from disk and builds
// E2EE instances against the in-memory fake server (e2e/fake-supabase.mjs).

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { createClient } from "@supabase/supabase-js";
import { E2EE, FAST_TIMING, type Timing } from "./e2ee";
import { MemoryKV } from "./kv";
import * as wasm from "./pkg/breuer_crypto.js";
import { SupabaseServer } from "./server";
import { WebCryptoBox } from "./vault";
import { setCryptoModule, type CryptoModule } from "./wasm";

let ready: CryptoModule | null = null;

export function loadCryptoForTests(): CryptoModule {
  if (!ready) {
    wasm.initSync({ module: readFileSync(join(dirname(fileURLToPath(import.meta.url)), "pkg", "breuer_crypto_bg.wasm")) });
    setCryptoModule(wasm);
    ready = wasm;
  }
  return ready;
}

export interface FakeHandle {
  url: string;
  signIn: (email: string) => { access_token: string; user: { id: string } };
}

export function clientFor(fake: FakeHandle, email: string) {
  const s = fake.signIn(email);
  const sb = createClient(fake.url, "anon-key", {
    accessToken: async () => s.access_token,
    realtime: { params: {} },
  });
  return { sb, userId: s.user.id };
}

/** One browser: its own local storage, the same person's server account. */
export async function openDevice(
  fake: FakeHandle,
  email: string,
  opts: { kv?: MemoryKV; timing?: Timing; label?: string } = {},
) {
  const c = loadCryptoForTests();
  const { sb, userId } = clientFor(fake, email);
  const kv = opts.kv ?? new MemoryKV();
  const e2ee = await E2EE.open({
    crypto: c,
    server: new SupabaseServer(sb, userId),
    kv,
    box: await WebCryptoBox.load(kv),
    userId,
    label: opts.label ?? "Test browser",
    timing: opts.timing ?? FAST_TIMING,
    random: () => 0,
  });
  return { e2ee, sb, userId, kv };
}
