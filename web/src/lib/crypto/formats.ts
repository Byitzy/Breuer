// Wire formats the web app defines on top of the crypto core.

import { bytesEqual, concatBytes, fromBase64, fromBase64Url, isUuid, toBase64Url, utf8 } from "./bytes";

// ---------------------------------------------------------------------------
// Published device list
// ---------------------------------------------------------------------------
//
// The server schema has no column for a person's identity public key, but
// every other device needs it to verify that person's signed device list.
// Until the schema has one, `device_lists.signed_list` carries it in front of
// the signed list:
//
//   "BRDL" || 0x01 || identity public key (32 bytes) || signed device list
//
// The key is pinned on first sight (trust on first use); a different key for
// the same person later is refused and shown as a warning.

const DL_MAGIC = utf8.encode("BRDL");

export function encodePublishedList(identityPublicKey: Uint8Array, signedList: Uint8Array): Uint8Array {
  if (identityPublicKey.length !== 32) throw new Error("identity key must be 32 bytes");
  return concatBytes([DL_MAGIC, new Uint8Array([1]), identityPublicKey, signedList]);
}

export function decodePublishedList(bytes: Uint8Array): { identityPublicKey: Uint8Array; signedList: Uint8Array } {
  if (bytes.length < 5 + 32 + 1 || !bytesEqual(bytes.subarray(0, 4), DL_MAGIC) || bytes[4] !== 1) {
    throw new Error("unsupported device list format");
  }
  return { identityPublicKey: bytes.slice(5, 37), signedList: bytes.slice(37) };
}

// ---------------------------------------------------------------------------
// Link request QR code
// ---------------------------------------------------------------------------
//
//   BRLINK1.<link_requests row id>.<base64url LinkRequest bytes>
//
// The QR code carries the new device's key (the LinkRequest) so the
// approving device gets it by proximity, not from the server.

const LINK_PREFIX = "BRLINK1.";

export function encodeLinkCode(requestId: string, request: Uint8Array): string {
  return `${LINK_PREFIX}${requestId}.${toBase64Url(request)}`;
}

export function decodeLinkCode(text: string): { requestId: string; request: Uint8Array } | null {
  const t = text.trim().replace(/\s+/g, "");
  if (!t.startsWith(LINK_PREFIX)) return null;
  const [id, data] = t.slice(LINK_PREFIX.length).split(".");
  if (!isUuid(id) || !data) return null;
  try {
    const request = fromBase64Url(data);
    return request.length ? { requestId: id, request } : null;
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Feed post (docs/CLIENT-PROTOCOL.md, section 5)
// ---------------------------------------------------------------------------

export interface PostAttachment {
  path: string;
  mime: string;
  w: number;
  h: number;
  /** base64 of the 77-byte AttachmentKey encoding */
  key: string;
  role?: "thumb";
}

export interface PostContent {
  v: 1;
  type: "post";
  id: string;
  body: string;
  attachments: PostAttachment[];
  sent_at: string;
}

export const MAX_BODY = 5000;

/** Parses and validates a decrypted post. Returns null for anything else. */
export function parsePost(plaintext: Uint8Array, groupId: string): PostContent | null {
  let raw: unknown;
  try {
    raw = JSON.parse(utf8.decode(plaintext));
  } catch {
    return null;
  }
  if (!raw || typeof raw !== "object") return null;
  const p = raw as Record<string, unknown>;
  if (p.v !== 1 || p.type !== "post" || !isUuid(p.id) || typeof p.body !== "string" || p.body.length > MAX_BODY) return null;
  if (typeof p.sent_at !== "string" || Number.isNaN(Date.parse(p.sent_at))) return null;
  const atts = p.attachments ?? [];
  if (!Array.isArray(atts) || atts.length > 20) return null;
  const attachments: PostAttachment[] = [];
  for (const a of atts) {
    if (!a || typeof a !== "object") return null;
    const x = a as Record<string, unknown>;
    if (typeof x.path !== "string" || !x.path.startsWith(`${groupId}/`) || x.path.includes("..")) return null;
    if (typeof x.mime !== "string" || !/^image\/(jpeg|png|webp)$/.test(x.mime)) return null;
    if (typeof x.w !== "number" || typeof x.h !== "number" || typeof x.key !== "string") return null;
    try {
      if (fromBase64(x.key).length !== 77) return null;
    } catch {
      return null;
    }
    if (x.role !== undefined && x.role !== "thumb") return null;
    attachments.push({
      path: x.path,
      mime: x.mime,
      w: x.w,
      h: x.h,
      key: x.key,
      ...(x.role === "thumb" ? { role: "thumb" as const } : {}),
    });
  }
  if (!p.body.trim() && attachments.length === 0) return null;
  return { v: 1, type: "post", id: p.id, body: p.body, attachments, sent_at: p.sent_at };
}

export function encodePost(p: PostContent): Uint8Array {
  return utf8.encode(JSON.stringify(p));
}

// ---------------------------------------------------------------------------
// Good-terms tracker (docs/CLIENT-PROTOCOL.md, section 9)
// ---------------------------------------------------------------------------

export const TERMS_STATUSES = ["great", "fine", "cool", "not_talking", "complicated"] as const;
export type TermsStatus = (typeof TERMS_STATUSES)[number];
/** Statuses that put someone in the author's "people I'm on good terms with" circle. */
export const GOOD_TERMS: readonly TermsStatus[] = ["great", "fine"];
export const MAX_TERMS_NOTE = 2000;

export interface TermsContent {
  v: 1;
  type: "terms";
  entry_id: string;
  subject_user: string;
  status: TermsStatus;
  note: string;
  since: string;
}

function parseJson(plaintext: Uint8Array): Record<string, unknown> | null {
  try {
    const raw = JSON.parse(utf8.decode(plaintext));
    return raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

/** Parses a decrypted tracker entry; null for anything else. */
export function parseTermsEntry(plaintext: Uint8Array): TermsContent | null {
  const p = parseJson(plaintext);
  if (!p || p.v !== 1 || p.type !== "terms" || !isUuid(p.entry_id) || !isUuid(p.subject_user)) return null;
  if (typeof p.status !== "string" || !(TERMS_STATUSES as readonly string[]).includes(p.status)) return null;
  const note = p.note ?? "";
  if (typeof note !== "string" || note.length > MAX_TERMS_NOTE) return null;
  const since = p.since ?? "";
  if (typeof since !== "string" || (since !== "" && !/^\d{4}-\d{2}-\d{2}$/.test(since))) return null;
  return {
    v: 1,
    type: "terms",
    entry_id: p.entry_id.toLowerCase(),
    subject_user: p.subject_user.toLowerCase(),
    status: p.status as TermsStatus,
    note,
    since,
  };
}

export function encodeTermsEntry(e: TermsContent): Uint8Array {
  return utf8.encode(JSON.stringify(e));
}

export interface TermsKeyContent {
  v: 1;
  type: "terms_key";
  entry_id: string;
  /** base64 of the AttachmentKey bytes */
  key: string;
}

/** Parses a decrypted `terms_key` application message; null for anything else. */
export function parseTermsKey(plaintext: Uint8Array): TermsKeyContent | null {
  const p = parseJson(plaintext);
  if (!p || p.v !== 1 || p.type !== "terms_key" || !isUuid(p.entry_id) || typeof p.key !== "string") return null;
  try {
    if (fromBase64(p.key).length !== 77) return null;
  } catch {
    return null;
  }
  return { v: 1, type: "terms_key", entry_id: p.entry_id.toLowerCase(), key: p.key };
}

export function encodeTermsKey(k: TermsKeyContent): Uint8Array {
  return utf8.encode(JSON.stringify(k));
}
