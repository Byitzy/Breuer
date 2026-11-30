// Browser factory for the encryption client: the lazily loaded WebAssembly
// core, IndexedDB, a non-extractable WebCrypto key, Supabase, and a Web Lock
// so several tabs never use the device state at the same time.

import { supabase } from "@/lib/supabase";
import { DEFAULT_TIMING, E2EE, FAST_TIMING } from "./e2ee";
import { IndexedDbKV } from "./kv";
import { SupabaseServer } from "./server";
import { WebCryptoBox } from "./vault";
import { loadCrypto } from "./wasm";

/** A short, non-identifying name for this browser, e.g. "Firefox, Windows". */
export function browserLabel(ua: string): string {
  const browser = /Edg\//.test(ua)
    ? "Edge"
    : /OPR\//.test(ua)
      ? "Opera"
      : /Firefox\//.test(ua)
        ? "Firefox"
        : /Chrome\//.test(ua)
          ? "Chrome"
          : /Safari\//.test(ua)
            ? "Safari"
            : "Browser";
  const os = /iPhone|iPad|iPod/.test(ua)
    ? "iOS"
    : /Android/.test(ua)
      ? "Android"
      : /Windows/.test(ua)
        ? "Windows"
        : /Mac OS X|Macintosh/.test(ua)
          ? "macOS"
          : /CrOS/.test(ua)
            ? "ChromeOS"
            : /Linux/.test(ua)
              ? "Linux"
              : "";
  return os ? `${browser}, ${os}` : browser;
}

export async function openBrowserE2EE(userId: string): Promise<E2EE> {
  const [crypto, kv] = await Promise.all([loadCrypto(), Promise.resolve(new IndexedDbKV())]);
  const box = await WebCryptoBox.load(kv);
  const locks = typeof navigator !== "undefined" ? navigator.locks : undefined;
  return E2EE.open({
    crypto,
    server: new SupabaseServer(supabase(), userId),
    kv,
    box,
    userId,
    label: browserLabel(navigator.userAgent),
    timing: process.env.NEXT_PUBLIC_BREUER_FAST_SYNC === "1" ? FAST_TIMING : DEFAULT_TIMING,
    lock: locks ? <T,>(fn: () => Promise<T>) => locks.request(`breuer-e2ee-${userId}`, fn) as Promise<T> : undefined,
  });
}
