// Protocol tests: the real WebAssembly crypto core in Node, several
// browsers (E2EE instances) and the in-memory fake of the Supabase
// endpoints with the migration's semantics.

import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { byteaToBuffer, startFakeSupabase } from "../../../e2e/fake-supabase.mjs";
import { contains, fromHex, toBytea, utf8 } from "./bytes";
import { E2EEError, KEY_PACKAGE_TARGET, decodeHistory, emptyKept, encodeHistory, mergeKept } from "./e2ee";
import { decodeLinkCode, decodePublishedList, encodeLinkCode, encodePublishedList, parsePost } from "./formats";
import { ConflictError, SupabaseServer } from "./server";
import { clientFor, loadCryptoForTests, openDevice, type FakeHandle } from "./testing";

interface FakeDb {
  mls_messages: { id: number; group_id: string; kind: string; epoch: number; ciphertext: string; sender_device: string }[];
  mls_groups: { id: string; family_id: string; epoch: number }[];
  mls_welcomes: { recipient_device: string }[];
  key_packages: { device_id: string; last_resort: boolean; key_package: string }[];
  device_lists: { user_id: string; version: number; signed_list: string }[];
  devices: { id: string; user_id: string; revoked_at: string | null }[];
  backups: { user_id: string; version: number }[];
  posts: unknown[];
  storage: Map<string, { bytes: Buffer }>;
}

let fake: FakeHandle & { db: FakeDb; close: () => Promise<void> };

beforeAll(async () => {
  loadCryptoForTests();
  fake = (await startFakeSupabase()) as unknown as typeof fake;
});

afterAll(async () => {
  await fake?.close();
});

async function createFamily(email: string, name: string): Promise<string> {
  const { sb } = clientFor(fake, email);
  const { data, error } = await sb.rpc("create_family", { family_name: name });
  if (error) throw error;
  return (data as { id: string }).id;
}

async function invite(adminEmail: string, familyId: string, joinerEmail: string) {
  const admin = clientFor(fake, adminEmail).sb;
  const { data, error } = await admin.rpc("create_invite", { fid: familyId, invite_role: "adult" });
  if (error) throw error;
  const joiner = clientFor(fake, joinerEmail).sb;
  const r = await joiner.rpc("accept_invite", { invite_code: (data as { code: string }).code });
  if (r.error) throw r.error;
}

const photo = (seed: number, size = 3000) => {
  const bytes = new Uint8Array(size);
  for (let i = 0; i < size; i++) bytes[i] = (i * 31 + seed) & 0xff;
  bytes[0] = 0xff;
  bytes[1] = 0xd8;
  return bytes;
};

describe("formats", () => {
  it("round-trips a published device list and rejects other formats", () => {
    const key = new Uint8Array(32).fill(7);
    const list = new Uint8Array([1, 2, 3]);
    const d = decodePublishedList(encodePublishedList(key, list));
    expect(d.identityPublicKey).toEqual(key);
    expect(d.signedList).toEqual(list);
    expect(() => decodePublishedList(list)).toThrow();
  });

  it("round-trips a link code and rejects junk", () => {
    const id = "0b3c1b8e-1d2a-4f5e-9a7b-112233445566";
    const req = new Uint8Array([1, 250, 3, 4]);
    expect(decodeLinkCode(encodeLinkCode(id, req))).toEqual({ requestId: id, request: req });
    expect(decodeLinkCode(` ${encodeLinkCode(id, req)}\n`)).toEqual({ requestId: id, request: req });
    expect(decodeLinkCode("hello")).toBeNull();
    expect(decodeLinkCode("BRLINK1.not-a-uuid.AQ")).toBeNull();
  });

  it("validates decrypted posts", () => {
    const gid = "0b3c1b8e-1d2a-4f5e-9a7b-112233445566";
    const key = Buffer.alloc(77, 1).toString("base64");
    const ok = {
      v: 1,
      type: "post",
      id: "1b3c1b8e-1d2a-4f5e-9a7b-112233445566",
      body: "hi",
      attachments: [{ path: `${gid}/x`, mime: "image/jpeg", w: 10, h: 10, key, role: "thumb" }],
      sent_at: new Date().toISOString(),
    };
    const enc = (o: unknown) => utf8.encode(JSON.stringify(o));
    expect(parsePost(enc(ok), gid)?.body).toBe("hi");
    expect(parsePost(enc({ ...ok, v: 2 }), gid)).toBeNull();
    expect(parsePost(enc({ ...ok, attachments: [{ ...ok.attachments[0], path: "other/x" }] }), gid)).toBeNull();
    expect(parsePost(enc({ ...ok, attachments: [{ ...ok.attachments[0], key: "AAAA" }] }), gid)).toBeNull();
    expect(parsePost(enc({ ...ok, body: " ", attachments: [] }), gid)).toBeNull();
    expect(parsePost(utf8.encode("not json"), gid)).toBeNull();
  });
});

describe("backup history", () => {
  const gid = "0b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const user = "2b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const dev = "3b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const post = {
    groupId: gid,
    messageId: 12,
    id: "1b3c1b8e-1d2a-4f5e-9a7b-112233445566",
    author: user,
    authorDevice: dev,
    body: "hello",
    attachments: [],
    sentAt: "2026-11-29T10:00:00.000Z",
    createdAt: "2026-11-29T10:00:00.000Z",
  };

  it("uses the same shape as the phone apps and round-trips", () => {
    const bytes = encodeHistory([post], [7]);
    const raw = JSON.parse(new TextDecoder().decode(bytes));
    expect(raw.posts[0]).toEqual({
      message_id: 12,
      group_id: gid,
      sender_user: user,
      sender_device: dev,
      post: { v: 1, type: "post", id: post.id, body: "hello", attachments: [], sent_at: post.sentAt },
    });
    expect(raw.chats).toEqual([]);
    expect(raw.deleted).toEqual([7]);
    expect(raw.terms_keys).toEqual({});
    expect(decodeHistory(bytes)).toEqual({ posts: [post], deleted: [7], termsKeys: {}, kept: emptyKept() });
  });

  it("keeps tracker keys under terms_keys and skips invalid ones", () => {
    const entry = "4b3c1b8e-1d2a-4f5e-9a7b-112233445566";
    const key = Buffer.alloc(77, 3).toString("base64");
    const bytes = encodeHistory([], [], { [entry]: key });
    expect(JSON.parse(new TextDecoder().decode(bytes)).terms_keys).toEqual({ [entry]: key });
    expect(decodeHistory(bytes)?.termsKeys).toEqual({ [entry]: key });
    const junk = utf8.encode(JSON.stringify({ v: 1, posts: [], terms_keys: { [entry]: "AAAA", "not-a-uuid": key } }));
    expect(decodeHistory(junk)?.termsKeys).toEqual({});
    // Entries this app does not accept are still kept for re-upload.
    expect(decodeHistory(junk)?.kept.otherTermsKeys).toEqual({ [entry]: "AAAA", "not-a-uuid": key });
  });

  it("reads flat entries, skips invalid posts, and accepts an empty history", () => {
    const flat = utf8.encode(JSON.stringify({ v: 1, posts: [post, { ...post, messageId: "x" }] }));
    expect(decodeHistory(flat)?.posts).toEqual([post]);
    expect(decodeHistory(new Uint8Array())).toEqual({ posts: [], deleted: [], termsKeys: {}, kept: emptyKept() });
    expect(decodeHistory(utf8.encode('{"v":2}'))).toBeNull();
  });
});

describe("backup history written by another app", () => {
  const gid = "0b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const user = "2b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const dev = "3b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const key = Buffer.alloc(77, 5).toString("base64");
  const chat = (id: number) => ({
    message_id: id,
    group_id: gid,
    sender_user: user,
    sender_device: dev,
    message: { v: 1, type: "chat", id: `c${id}`, body: `chat ${id}`, sent_at: "2026-11-29T10:00:00.000Z" },
  });
  const postEntry = {
    message_id: 12,
    group_id: gid,
    sender_user: user,
    sender_device: dev,
    phone_note: "entry field",
    post: {
      v: 1,
      type: "post",
      id: "1b3c1b8e-1d2a-4f5e-9a7b-112233445566",
      body: "hello",
      attachments: [{ path: `${gid}/a`, mime: "image/jpeg", w: 4, h: 3, key, blurhash: "LKO2" }],
      sent_at: "2026-11-29T10:00:00.000Z",
      reply_to: "x",
    },
  };
  const unreadable = { message_id: 13, group_id: gid, sender_user: user, sender_device: dev, post: { v: 2, type: "post" } };
  const phone = {
    v: 1,
    posts: [postEntry, unreadable],
    chats: [chat(14), chat(15), chat(9)],
    terms_keys: { "not-a-uuid": "kept" },
    deleted: [9],
    phone_settings: { theme: "dark" },
  };
  const bytes = (o: unknown) => utf8.encode(JSON.stringify(o));
  const json = (b: Uint8Array) => JSON.parse(new TextDecoder().decode(b));

  it("keeps chats, unknown keys and unknown fields through decode and encode", () => {
    const parsed = decodeHistory(bytes(phone))!;
    expect(parsed.posts.map((p) => p.messageId)).toEqual([12]);
    expect(parsed.kept.chats.map((c) => c.message_id)).toEqual([14, 15]); // 9 is deleted
    const out = json(encodeHistory(parsed.posts, parsed.deleted, parsed.termsKeys, parsed.kept));
    expect(out).toEqual({ ...phone, chats: [chat(14), chat(15)] });
  });

  it("applies deleted ids to posts and chats when merging", () => {
    const a = decodeHistory(bytes(phone))!.kept;
    const b = decodeHistory(bytes({ v: 1, chats: [chat(16)], extra_key: 1 }))!.kept;
    const merged = mergeKept(a, b, [14, 13, 12]);
    expect(merged.chats.map((c) => c.message_id)).toEqual([15, 16]);
    expect(merged.otherPosts).toEqual([]);
    expect(merged.postFields).toEqual({});
    expect(merged.extra).toEqual({ phone_settings: { theme: "dark" }, extra_key: 1 });
    const out = json(encodeHistory([], [12, 13, 14, 15], {}, a));
    expect(out.chats).toEqual([]);
    expect(out.posts).toEqual([]);
    expect(out.deleted).toEqual([12, 13, 14, 15]);
  });

  it("a phone's backup survives a web merge and re-upload", async () => {
    const C = "phone-backup-test@example.com";
    const c1 = await openDevice(fake, C, { label: "Chrome, Linux" });
    const code = await c1.e2ee.setupFirstDevice();
    const wasm = loadCryptoForTests();
    const backupKey = wasm.backupKeyFromRecoveryCode(code);
    const server = new SupabaseServer(c1.sb, c1.userId);
    const v1 = (await server.getBackup())!;
    const opened = wasm.openBackup(backupKey, v1.blob);
    const entry = "4b3c1b8e-1d2a-4f5e-9a7b-112233445566";
    const written = {
      v: 1,
      posts: [unreadable],
      chats: [chat(14), chat(15), chat(9)],
      terms_keys: { [entry]: key, "not-a-uuid": "kept" },
      deleted: [9],
      phone_settings: { theme: "dark" },
    };
    await server.putBackup(v1.version + 1, wasm.sealBackup(backupKey, c1.userId, opened.identity_secret_key, bytes(written)));

    await c1.e2ee.flushBackup();
    const v3 = (await server.getBackup())!;
    expect(v3.version).toBe(v1.version + 2);
    const out = json(wasm.openBackup(backupKey, v3.blob).history);
    // Unchanged apart from the deleted chat 9 the phone listed itself.
    expect(out).toEqual({ ...written, chats: [chat(14), chat(15)] });

    // A later deletion from another app removes the matching chat on the next merge.
    const v3Opened = wasm.openBackup(backupKey, v3.blob);
    const next = { ...out, deleted: [9, 14] };
    await server.putBackup(v3.version + 1, wasm.sealBackup(backupKey, c1.userId, v3Opened.identity_secret_key, bytes(next)));
    await c1.e2ee.flushBackup();
    const v5 = json(wasm.openBackup(backupKey, (await server.getBackup())!.blob).history);
    expect(v5.chats).toEqual([chat(15)]);
    expect(v5.deleted).toEqual([9, 14]);
    expect(v5.phone_settings).toEqual({ theme: "dark" });
  });
});

describe("device setup, family group and encrypted feed", () => {
  const A = "avi@example.com";
  const B = "bina@example.com";
  let familyId: string;
  let a1: Awaited<ReturnType<typeof openDevice>>;
  let b1: Awaited<ReturnType<typeof openDevice>>;
  let recoveryA = "";

  it("first device: identity, signed list, recovery code, backup, key packages", async () => {
    familyId = await createFamily(A, "Breuer test");
    await invite(A, familyId, B);
    a1 = await openDevice(fake, A, { label: "Chrome, Linux" });
    expect(a1.e2ee.status).toBe("new");
    recoveryA = await a1.e2ee.setupFirstDevice();
    expect(recoveryA.split(" ")).toHaveLength(24);
    expect(a1.e2ee.status).toBe("ready");

    const dl = fake.db.device_lists.find((d) => d.user_id === a1.userId)!;
    expect(dl.version).toBe(1);
    const published = decodePublishedList(fromHex(dl.signed_list.slice(2)));
    const list = loadCryptoForTests().verifyDeviceList(published.signedList, published.identityPublicKey);
    expect(list.devices.map((d) => d.deviceId)).toEqual([a1.e2ee.deviceId]);

    const kps = fake.db.key_packages.filter((k) => k.device_id === a1.e2ee.deviceId);
    expect(kps.filter((k) => !k.last_resort)).toHaveLength(KEY_PACKAGE_TARGET);
    expect(kps.filter((k) => k.last_resort)).toHaveLength(1);
    expect(fake.db.backups.find((b) => b.user_id === a1.userId)?.version).toBe(1);
    // A second setup attempt is refused.
    await expect(a1.e2ee.setupFirstDevice()).rejects.toThrow("already_set_up");
  });

  it("founds the family group at epoch 0 with a self-update", async () => {
    const s = await a1.e2ee.syncFamily(familyId);
    expect(s).toEqual({ kind: "ready", unauthorized: false });
    const g = fake.db.mls_groups.find((x) => x.family_id === familyId)!;
    expect(g.epoch).toBe(1);
    expect(a1.e2ee.groupIdOf(familyId)).toBe(g.id);
  });

  it("a member's new browser waits, is added by reconciliation, and joins from the welcome", async () => {
    b1 = await openDevice(fake, B);
    expect(b1.e2ee.status).toBe("new");
    await b1.e2ee.setupFirstDevice();
    expect(await b1.e2ee.syncFamily(familyId)).toEqual({ kind: "waiting" });

    const before = fake.db.key_packages.filter((k) => k.device_id === b1.e2ee.deviceId && !k.last_resort).length;
    expect(await a1.e2ee.reconcile(familyId)).toBe("done");
    expect(fake.db.key_packages.filter((k) => k.device_id === b1.e2ee.deviceId && !k.last_resort).length).toBe(before - 1);
    expect(fake.db.mls_welcomes.filter((w) => w.recipient_device === b1.e2ee.deviceId)).toHaveLength(1);

    expect(await b1.e2ee.syncFamily(familyId)).toEqual({ kind: "ready", unauthorized: false });
    expect(fake.db.mls_welcomes.filter((w) => w.recipient_device === b1.e2ee.deviceId)).toHaveLength(0);
    const members = (await b1.e2ee.groupMembersOf(familyId)).map((m) => m.deviceId).sort();
    expect(members).toEqual([a1.e2ee.deviceId, b1.e2ee.deviceId].sort());
    // Nothing left to do.
    expect(await a1.e2ee.reconcile(familyId)).toBe("done");
    expect(fake.db.mls_groups.find((x) => x.family_id === familyId)!.epoch).toBe(2);
  });

  it("posts are encrypted, photos too, and the server never sees plaintext", async () => {
    const text = "Mazel tov from Avi, secret 4f1c";
    const full = photo(1, 4000);
    const thumb = photo(2, 900);
    const sent = await a1.e2ee.sendPost(familyId, text, [
      { full: { bytes: full, w: 2048, h: 1536, mime: "image/jpeg" }, thumb: { bytes: thumb, w: 400, h: 300, mime: "image/jpeg" } },
    ]);
    expect(sent.attachments).toHaveLength(2);
    expect(sent.attachments[1].role).toBe("thumb");

    await b1.e2ee.syncFamily(familyId);
    const { posts } = await b1.e2ee.listPosts(familyId, { limit: 30 });
    expect(posts).toHaveLength(1);
    expect(posts[0].body).toBe(text);
    expect(posts[0].author).toBe(a1.userId);
    expect(posts[0].authorDevice).toBe(a1.e2ee.deviceId);
    expect(await b1.e2ee.attachmentBytes(posts[0].attachments[0])).toEqual(full);
    expect(await b1.e2ee.attachmentBytes(posts[0].attachments[1])).toEqual(thumb);

    for (const m of fake.db.mls_messages) expect(contains(byteaToBuffer(m.ciphertext), utf8.encode(text))).toBe(false);
    for (const [key, obj] of fake.db.storage) {
      expect(key.startsWith("encrypted-media/")).toBe(true);
      expect(contains(obj.bytes, full.subarray(0, 64))).toBe(false);
    }
    expect(fake.db.posts).toHaveLength(0);

    await b1.e2ee.sendPost(familyId, "Reply from Bina", []);
    await a1.e2ee.syncFamily(familyId);
    const seen = (await a1.e2ee.listPosts(familyId, { limit: 30 })).posts.map((p) => p.body);
    expect(seen).toEqual(["Reply from Bina", text]);
  });

  it("pages through the local store newest first", async () => {
    for (let i = 0; i < 4; i++) await a1.e2ee.sendPost(familyId, `page post ${i}`, []);
    const first = await a1.e2ee.listPosts(familyId, { limit: 3 });
    expect(first.posts.map((p) => p.body)).toEqual(["page post 3", "page post 2", "page post 1"]);
    expect(first.more).toBe(true);
    const second = await a1.e2ee.listPosts(familyId, { limit: 3, beforeMessageId: first.posts[2].messageId });
    expect(second.posts.map((p) => p.body)).toEqual(["page post 0", "Reply from Bina", "Mazel tov from Avi, secret 4f1c"]);
  });

  it("deletes a post (row and files); other devices drop it", async () => {
    await b1.e2ee.syncFamily(familyId);
    const target = (await a1.e2ee.listPosts(familyId, { limit: 50 })).posts.find((p) => p.attachments.length)!;
    const filesBefore = fake.db.storage.size;
    // Bina is not an admin and not the author: refused.
    const bCopy = (await b1.e2ee.listPosts(familyId, { limit: 50 })).posts.find((p) => p.id === target.id)!;
    await expect(b1.e2ee.deletePost(bCopy)).rejects.toThrow("not_allowed");
    await a1.e2ee.deletePost(target);
    expect(fake.db.mls_messages.some((m) => m.id === target.messageId)).toBe(false);
    expect(fake.db.storage.size).toBe(filesBefore - 2);
    const bPosts = (await b1.e2ee.listPosts(familyId, { limit: 50 })).posts;
    expect(await b1.e2ee.pruneDeleted(familyId, bPosts)).toBe(1);
    expect((await b1.e2ee.listPosts(familyId, { limit: 50 })).posts.some((p) => p.id === target.id)).toBe(false);
  });

  let a2: Awaited<ReturnType<typeof openDevice>>;

  it("adds a browser with the recovery code and restores history from the backup", async () => {
    await a1.e2ee.flushBackup();
    a2 = await openDevice(fake, A, { label: "Firefox, Windows" });
    expect(a2.e2ee.status).toBe("untrusted");
    await expect(a2.e2ee.restoreWithRecoveryCode("abandon ".repeat(24).trim())).rejects.toBeInstanceOf(E2EEError);
    await a2.e2ee.restoreWithRecoveryCode(recoveryA.toUpperCase().replace(/ /g, "  "));
    expect(a2.e2ee.status).toBe("ready");
    expect(fake.db.device_lists.find((d) => d.user_id === a2.userId)!.version).toBe(2);
    // History from before this browser existed comes from the backup.
    await a2.e2ee.syncFamily(familyId); // waiting for a welcome, but the group id is known
    const restored = (await a2.e2ee.listPosts(familyId, { limit: 50 })).posts.map((p) => p.body);
    expect(restored).toContain("Reply from Bina");

    // Bina's browser adds Avi's new browser (any member's device can).
    expect(await b1.e2ee.reconcile(familyId)).toBe("done");
    expect(await a2.e2ee.syncFamily(familyId)).toEqual({ kind: "ready", unauthorized: false });
    await a1.e2ee.syncFamily(familyId);
    await a1.e2ee.sendPost(familyId, "to all three browsers", []);
    await a2.e2ee.syncFamily(familyId);
    await b1.e2ee.syncFamily(familyId);
    expect((await a2.e2ee.listPosts(familyId, { limit: 1 })).posts[0].body).toBe("to all three browsers");
    expect((await b1.e2ee.listPosts(familyId, { limit: 1 })).posts[0].body).toBe("to all three browsers");
  });

  let a3: Awaited<ReturnType<typeof openDevice>>;

  it("adds a browser by approval from another device (both show the same code)", async () => {
    a3 = await openDevice(fake, A, { label: "Safari, macOS" });
    expect(a3.e2ee.status).toBe("untrusted");
    const session = await a3.e2ee.startLink();
    expect(await session.poll()).toBeNull();
    // Something that is not a link request, or a tampered one, is refused.
    await expect(a1.e2ee.approveLink("hello")).rejects.toThrow("link_invalid");
    const parsed = decodeLinkCode(session.text)!;
    const tampered = encodeLinkCode(parsed.requestId, parsed.request.map((x, i) => (i === 5 ? x ^ 1 : x)));
    await expect(a1.e2ee.approveLink(tampered)).rejects.toThrow("link_invalid");

    const { code } = await a1.e2ee.approveLink(session.text);
    expect(code).toMatch(/^\d{6}$/);
    expect(await session.poll()).toBe(code);
    await session.confirm();
    expect(a3.e2ee.status).toBe("ready");
    const devices = await a1.e2ee.listDevices();
    expect(devices.filter((d) => d.trusted)).toHaveLength(3);
    expect(devices.find((d) => d.current)?.id).toBe(a1.e2ee.deviceId);
  });

  it("removing a device revokes it, drops it from the list, and reconciliation removes it from the group", async () => {
    await a1.e2ee.syncFamily(familyId);
    await a1.e2ee.reconcile(familyId); // adds a3
    expect(await a3.e2ee.syncFamily(familyId)).toEqual({ kind: "ready", unauthorized: false });
    expect((await a1.e2ee.groupMembersOf(familyId)).length).toBe(4);

    await expect(a1.e2ee.removeDevice(a1.e2ee.deviceId!)).rejects.toThrow("not_allowed");
    await a1.e2ee.removeDevice(a3.e2ee.deviceId!);
    expect(fake.db.devices.find((d) => d.id === a3.e2ee.deviceId)?.revoked_at).toBeTruthy();
    // Avi's browser reconciles right away; Bina's may lose that race once.
    let r = await b1.e2ee.reconcile(familyId);
    if (r === "conflict") r = await b1.e2ee.reconcile(familyId);
    expect(r).toBe("done");
    expect((await b1.e2ee.groupMembersOf(familyId)).map((m) => m.deviceId)).not.toContain(a3.e2ee.deviceId);

    await b1.e2ee.sendPost(familyId, "after removal", []);
    // The removed browser learns it was removed and starts over.
    expect(await a3.e2ee.refreshStatus()).toBe("untrusted");
    expect(a3.e2ee.deviceId).toBeNull();
  });

  it("refuses an identity key that differs from the pinned one", async () => {
    const row = fake.db.device_lists.find((d) => d.user_id === b1.userId)!;
    const original = row.signed_list;
    const published = decodePublishedList(fromHex(original.slice(2)));
    row.signed_list = toBytea(encodePublishedList(new Uint8Array(32).fill(9), published.signedList));
    row.version += 1;
    const lists = await a1.e2ee.listDevices(); // touches only Avi's list
    expect(lists.length).toBeGreaterThan(0);
    // Reconciliation cannot verify Bina's list any more: her device is not trusted and is removed.
    await a1.e2ee.syncFamily(familyId);
    expect(await a1.e2ee.reconcile(familyId)).toBe("done");
    expect(a1.e2ee.identityWarning).toBe(true);
    expect((await a1.e2ee.groupMembersOf(familyId)).map((m) => m.userId)).not.toContain(b1.userId);
    row.signed_list = original;
    row.version -= 1;
  });
});

describe("founding race and commit conflicts", () => {
  it("two browsers found the same group at once: one wins, the other waits for its welcome", async () => {
    const C = "chana@example.com";
    const D = "dovid@example.com";
    const fid = await createFamily(C, "Race");
    await invite(C, fid, D);
    const c = await openDevice(fake, C);
    const d = await openDevice(fake, D);
    await c.e2ee.setupFirstDevice();
    await d.e2ee.setupFirstDevice();
    const [sc, sd] = await Promise.all([c.e2ee.syncFamily(fid), d.e2ee.syncFamily(fid)]);
    const kinds = [sc.kind, sd.kind].sort();
    expect(kinds).toEqual(["ready", "waiting"]);
    const [winner, loser] = sc.kind === "ready" ? [c, d] : [d, c];
    expect(fake.db.mls_groups.find((g) => g.family_id === fid)!.epoch).toBe(1);

    // Both reconcile on the same epoch: only one commit is accepted.
    expect(await winner.e2ee.reconcile(fid)).toBe("done");
    expect(await loser.e2ee.syncFamily(fid)).toEqual({ kind: "ready", unauthorized: false });
    await winner.e2ee.sendPost(fid, "race won", []);
    await loser.e2ee.syncFamily(fid);
    expect((await loser.e2ee.listPosts(fid, { limit: 5 })).posts[0].body).toBe("race won");
  });

  it("a key package the server substitutes with garbage does not block adding other devices", async () => {
    const E = "esther@example.com";
    const F = "faigy@example.com";
    const G = "gitty@example.com";
    const fid = await createFamily(E, "Garbage");
    await invite(E, fid, F);
    await invite(E, fid, G);
    const e = await openDevice(fake, E);
    const f = await openDevice(fake, F);
    const g = await openDevice(fake, G);
    await e.e2ee.setupFirstDevice();
    await f.e2ee.setupFirstDevice();
    await g.e2ee.setupFirstDevice();
    await e.e2ee.syncFamily(fid);
    for (const k of fake.db.key_packages.filter((x) => x.device_id === f.e2ee.deviceId)) {
      k.key_package = toBytea(new Uint8Array([1, 2, 3, 4]));
    }
    expect(await e.e2ee.reconcile(fid)).toBe("done");
    expect(await g.e2ee.syncFamily(fid)).toEqual({ kind: "ready", unauthorized: false });
    expect(await f.e2ee.syncFamily(fid)).toEqual({ kind: "waiting" });
  });

  it("post_mls_message refuses a stale epoch with epoch_conflict", async () => {
    const H = "hindy@example.com";
    const fid = await createFamily(H, "Conflict");
    const h = await openDevice(fake, H);
    await h.e2ee.setupFirstDevice();
    await h.e2ee.syncFamily(fid);
    const server = new SupabaseServer(h.sb, h.userId);
    const gid = h.e2ee.groupIdOf(fid)!;
    await expect(server.postMessage(gid, 0, "application", new Uint8Array([1, 2]), h.e2ee.deviceId!)).rejects.toBeInstanceOf(
      ConflictError,
    );
    await expect(server.postMessage(gid, 0, "commit", new Uint8Array([1, 2]), h.e2ee.deviceId!)).rejects.toBeInstanceOf(
      ConflictError,
    );
  });

  it("a browser that is behind by a commit catches up before posting", async () => {
    const H = "hindy2@example.com";
    const fid = await createFamily(H, "Retry");
    const h1 = await openDevice(fake, H);
    await h1.e2ee.setupFirstDevice();
    await h1.e2ee.syncFamily(fid);
    const h2 = await openDevice(fake, H);
    const s = await h2.e2ee.startLink();
    const { code } = await h1.e2ee.approveLink(s.text);
    expect(await s.poll()).toBe(code);
    await s.confirm();
    await h1.e2ee.reconcile(fid);
    await h2.e2ee.syncFamily(fid);
    // h1 commits (an empty reconciliation does not), so move the epoch with h2's device list change:
    const h3 = await openDevice(fake, H);
    const s3 = await h3.e2ee.startLink();
    await h1.e2ee.approveLink(s3.text);
    await s3.poll();
    await s3.confirm();
    await h1.e2ee.reconcile(fid); // epoch moves; h2 has not caught up
    const post = await h2.e2ee.sendPost(fid, "sent after catching up", []);
    expect(post.messageId).toBeGreaterThan(0);
    await h1.e2ee.syncFamily(fid);
    expect((await h1.e2ee.listPosts(fid, { limit: 1 })).posts[0].body).toBe("sent after catching up");
  });
});
