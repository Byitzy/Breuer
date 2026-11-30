// Protocol tests for joint events (section 8) and the good-terms tracker
// (section 9): the real WebAssembly crypto core in Node, several browsers
// and the in-memory fake of the Supabase endpoints with the migration's
// semantics.

import type { SupabaseClient } from "@supabase/supabase-js";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { byteaToBuffer, startFakeSupabase } from "../../../e2e/fake-supabase.mjs";
import { contains, utf8 } from "./bytes";
import { E2EEError, TERMS_RESEND_MS, eventScope, groupScope } from "./e2ee";
import { encodeTermsEntry, encodeTermsKey, parseTermsEntry, parseTermsKey } from "./formats";
import { clientFor, loadCryptoForTests, openDevice, type FakeHandle } from "./testing";

interface FakeDb {
  mls_messages: { id: number; group_id: string; kind: string; ciphertext: string }[];
  mls_groups: { id: string; kind: string; family_id: string | null; joint_event_id: string | null; owner_user_id: string | null; epoch: number }[];
  group_members: { group_id: string; user_id: string }[];
  joint_events: { id: string; status: string }[];
  joint_event_members: { event_id: string; user_id: string }[];
  joint_event_schedule: { event_id: string; title: string }[];
  terms_entries: { id: string; author_id: string; audience: string; group_id: string | null; ciphertext: string }[];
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

type Device = Awaited<ReturnType<typeof openDevice>>;

const sbOf = (email: string): SupabaseClient => clientFor(fake, email).sb;

async function rpc<T = unknown>(email: string, fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await sbOf(email).rpc(fn, args);
  if (error) throw Object.assign(new Error(error.message), { code: error.code });
  return data as T;
}

async function createFamily(email: string, name: string): Promise<string> {
  return (await rpc<{ id: string }>(email, "create_family", { family_name: name })).id;
}

async function invite(adminEmail: string, familyId: string, joinerEmail: string, role = "adult") {
  const inv = await rpc<{ code: string }>(adminEmail, "create_invite", { fid: familyId, invite_role: role });
  await rpc(joinerEmail, "accept_invite", { invite_code: inv.code });
}

async function device(email: string): Promise<Device> {
  const d = await openDevice(fake, email);
  await d.e2ee.setupFirstDevice();
  return d;
}

const photo = (seed: number, size = 2000) => {
  const bytes = new Uint8Array(size);
  for (let i = 0; i < size; i++) bytes[i] = (i * 17 + seed) & 0xff;
  return bytes;
};

function serverHolds(text: string): boolean {
  const needle = utf8.encode(text);
  for (const m of fake.db.mls_messages) if (contains(byteaToBuffer(m.ciphertext), needle)) return true;
  for (const t of fake.db.terms_entries) if (contains(byteaToBuffer(t.ciphertext), needle)) return true;
  for (const [, obj] of fake.db.storage) if (contains(obj.bytes, needle)) return true;
  return false;
}

describe("formats: tracker entries and keys", () => {
  const id = "4b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const subject = "5b3c1b8e-1d2a-4f5e-9a7b-112233445566";
  const entry = { v: 1, type: "terms", entry_id: id, subject_user: subject, status: "great", note: "n", since: "2026-11-01" } as const;

  it("round-trips and validates an entry", () => {
    expect(parseTermsEntry(encodeTermsEntry(entry))).toEqual(entry);
    const enc = (o: unknown) => utf8.encode(JSON.stringify(o));
    expect(parseTermsEntry(enc({ ...entry, status: "angry" }))).toBeNull();
    expect(parseTermsEntry(enc({ ...entry, since: "1 Nov" }))).toBeNull();
    expect(parseTermsEntry(enc({ ...entry, subject_user: "x" }))).toBeNull();
    expect(parseTermsEntry(enc({ ...entry, type: "post" }))).toBeNull();
    expect(parseTermsEntry(enc({ ...entry, since: "" }))?.since).toBe("");
  });

  it("round-trips and validates a terms_key message", () => {
    const key = Buffer.alloc(77, 5).toString("base64");
    const msg = { v: 1, type: "terms_key", entry_id: id, key } as const;
    expect(parseTermsKey(encodeTermsKey(msg))).toEqual(msg);
    expect(parseTermsKey(utf8.encode(JSON.stringify({ ...msg, key: "AAAA" })))).toBeNull();
    expect(parseTermsKey(utf8.encode(JSON.stringify({ ...msg, type: "terms" })))).toBeNull();
  });
});

describe("joint events: linking, joining, the encrypted event feed", () => {
  const ADA = "ada@a.example"; // admin, family A
  const ABE = "abe@a.example"; // adult, family A (does not join)
  const BEA = "bea@b.example"; // admin, family B
  const BEN = "ben@b.example"; // adult, family B
  const OZ = "oz@c.example"; // admin of an unlinked family C
  let famA: string;
  let famB: string;
  let famC: string;
  let eid: string;
  let ada: Device;
  let ben: Device;
  let abe: Device;
  const secret = "Chuppah moved to 6pm, secret 8e1f";

  it("an admin creates the event; another family's admin links it with a one-time code", async () => {
    famA = await createFamily(ADA, "Family A");
    famB = await createFamily(BEA, "Family B");
    famC = await createFamily(OZ, "Family C");
    await invite(ADA, famA, ABE);
    await invite(BEA, famB, BEN);

    await expect(rpc(ABE, "create_joint_event", { fid: famA, event_title: "Wedding" })).rejects.toMatchObject({ code: "42501" });
    eid = await rpc<string>(ADA, "create_joint_event", { fid: famA, event_title: "Wedding" });
    const groups = fake.db.mls_groups.filter((g) => g.joint_event_id === eid).map((g) => g.kind).sort();
    expect(groups).toEqual(["event_chat", "event_feed"]);

    await expect(rpc(ABE, "create_joint_event_link", { eid })).rejects.toMatchObject({ code: "42501" });
    const code = await rpc<string>(ADA, "create_joint_event_link", { eid });
    expect(code).toMatch(/^[A-Z2-9]{8}$/);
    // Only an admin of the accepting family.
    await expect(rpc(BEN, "accept_joint_event_link", { link_code: code, fid: famB })).rejects.toMatchObject({ code: "42501" });
    expect(await rpc(BEA, "accept_joint_event_link", { link_code: ` ${code.toLowerCase()} `, fid: famB })).toBe(eid);
    // One-time.
    await expect(rpc(OZ, "accept_joint_event_link", { link_code: code, fid: famC })).rejects.toMatchObject({ code: "22023" });
  });

  it("members of linked families see the event; others do not", async () => {
    const seen = async (email: string) => ((await sbOf(email).from("joint_events").select("id")).data ?? []).map((r) => r.id);
    expect(await seen(BEN)).toEqual([eid]);
    expect(await seen(ABE)).toEqual([eid]);
    expect(await seen(OZ)).toEqual([]);
    await expect(rpc(OZ, "join_joint_event", { eid })).rejects.toMatchObject({ code: "42501" });
    await rpc(BEN, "join_joint_event", { eid });
    const members = (await sbOf(ABE).from("joint_event_members").select("user_id").eq("event_id", eid)).data ?? [];
    expect(members).toHaveLength(2);
  });

  it("a post from family A is read by a member of family B; a non-member cannot read it", async () => {
    ada = await device(ADA);
    ben = await device(BEN);
    abe = await device(ABE);

    expect(await ada.e2ee.syncEvent(eid)).toEqual({ kind: "ready", unauthorized: false }); // founds the feed group
    expect(await ben.e2ee.syncEvent(eid)).toEqual({ kind: "waiting" });
    expect(await ada.e2ee.reconcile(eventScope(eid))).toBe("done");
    expect(await ben.e2ee.syncEvent(eid)).toEqual({ kind: "ready", unauthorized: false });

    const full = photo(1, 3000);
    const thumb = photo(2, 800);
    await ada.e2ee.sendPost(eventScope(eid), secret, [
      { full: { bytes: full, w: 2048, h: 1536, mime: "image/jpeg" }, thumb: { bytes: thumb, w: 400, h: 300, mime: "image/jpeg" } },
    ]);
    await ben.e2ee.syncEvent(eid);
    const { posts } = await ben.e2ee.listPosts(eventScope(eid), { limit: 10 });
    expect(posts.map((p) => p.body)).toEqual([secret]);
    expect(posts[0].author).toBe(ada.userId);
    expect(posts[0].attachments[0].path.startsWith(`${ada.e2ee.groupIdOf(eventScope(eid))}/`)).toBe(true);
    expect(await ben.e2ee.attachmentBytes(posts[0].attachments[0])).toEqual(full);
    // Event posts stay out of the family feed.
    expect((await ada.e2ee.listPosts(famA, { limit: 10 })).posts).toHaveLength(0);

    // Abe is in family A but did not join: not in the group, no rows, no files.
    expect(await abe.e2ee.syncEvent(eid)).toEqual({ kind: "not_member" });
    const gid = ada.e2ee.groupIdOf(eventScope(eid))!;
    expect((await sbOf(ABE).from("mls_messages").select("id").eq("group_id", gid)).data).toEqual([]);
    expect((await sbOf(ABE).from("mls_groups").select("id").eq("id", gid)).data).toEqual([]);
    expect((await sbOf(ABE).storage.from("encrypted-media").download(posts[0].attachments[0].path)).error).toBeTruthy();
    expect(serverHolds(secret)).toBe(false);
    expect(serverHolds("Chuppah")).toBe(false);
  });

  it("joining later adds the device; earlier posts stay unreadable, new ones are read", async () => {
    await rpc(ABE, "join_joint_event", { eid });
    expect(await abe.e2ee.syncEvent(eid)).toEqual({ kind: "waiting" });
    expect(await ben.e2ee.reconcile(eventScope(eid))).toBe("done"); // any member's device can add
    expect(await abe.e2ee.syncEvent(eid)).toEqual({ kind: "ready", unauthorized: false });
    expect((await abe.e2ee.listPosts(eventScope(eid), { limit: 10 })).posts).toHaveLength(0);
    await ben.e2ee.syncEvent(eid);
    await ben.e2ee.sendPost(eventScope(eid), "Hello from family B", []);
    await abe.e2ee.syncEvent(eid);
    await ada.e2ee.syncEvent(eid);
    expect((await abe.e2ee.listPosts(eventScope(eid), { limit: 10 })).posts.map((p) => p.body)).toEqual(["Hello from family B"]);
    expect((await ada.e2ee.listPosts(eventScope(eid), { limit: 10 })).posts.map((p) => p.body)).toEqual(["Hello from family B", secret]);
  });

  it("an admin of a linked family deletes other people's posts and photos in the event feed; other members cannot", async () => {
    const scope = eventScope(eid);
    const gid = ada.e2ee.groupIdOf(scope)!;
    await ben.e2ee.sendPost(scope, "Photo from Ben to remove", [
      { full: { bytes: photo(3, 2500), w: 800, h: 600, mime: "image/jpeg" }, thumb: { bytes: photo(4, 600), w: 400, h: 300, mime: "image/jpeg" } },
    ]);
    for (const d of [ada, abe]) await d.e2ee.syncEvent(eid);
    const find = async (d: Device, body: string) => (await d.e2ee.listPosts(scope, { limit: 20 })).posts.find((p) => p.body === body)!;

    // Abe (adult, joined) cannot delete Ben's post.
    const seenByAbe = await find(abe, "Photo from Ben to remove");
    await expect(abe.e2ee.deletePost(seenByAbe)).rejects.toThrow("not_allowed");
    expect(fake.db.mls_messages.some((m) => m.id === seenByAbe.messageId)).toBe(true);

    // Ada is an admin of family A, which is linked to the event: she can.
    const seenByAda = await find(ada, "Photo from Ben to remove");
    const paths = seenByAda.attachments.map((a) => `encrypted-media/${a.path}`);
    expect(paths.every((p) => fake.db.storage.has(p))).toBe(true);
    await ada.e2ee.deletePost(seenByAda);
    expect(fake.db.mls_messages.some((m) => m.id === seenByAda.messageId)).toBe(false);
    expect(paths.some((p) => fake.db.storage.has(p))).toBe(false);
    expect(fake.db.mls_messages.some((m) => m.group_id === gid)).toBe(true);
  });

  it("people who can see the event read the linked families' names, nothing more; others do not", async () => {
    const names = async (email: string, ids: string[]) =>
      (((await sbOf(email).from("families").select("id, name").in("id", ids)).data ?? []) as { name: string }[]).map((f) => f.name).sort();
    expect(await names(BEN, [famA, famB, famC])).toEqual(["Family A", "Family B"]);
    expect(await names(ABE, [famA, famB, famC])).toEqual(["Family A", "Family B"]);
    expect(await names(OZ, [famA, famB, famC])).toEqual(["Family C"]);
    // Only the names: not the other family's members.
    expect((await sbOf(BEN).from("family_members").select("user_id").eq("family_id", famA)).data).toEqual([]);
  });

  it("the schedule is editable by adult or admin members only", async () => {
    const add = (email: string, title: string) =>
      sbOf(email).from("joint_event_schedule").insert({ event_id: eid, title, starts_at: "2027-01-10T18:00:00Z", location: "Hall" });
    expect((await add(BEN, "Chuppah")).error).toBeNull();
    expect((await add(OZ, "Not allowed")).error).toBeTruthy();
    const { data } = await sbOf(ABE).from("joint_event_schedule").select("title").eq("event_id", eid);
    expect(data).toEqual([{ title: "Chuppah" }]);
    expect((await sbOf(OZ).from("joint_event_schedule").select("title").eq("event_id", eid)).data).toEqual([]);
  });

  it("an admin removes a member, and reconciliation removes their devices", async () => {
    await expect(rpc(BEN, "remove_joint_event_member", { eid, member: abe.userId })).rejects.toMatchObject({ code: "42501" });
    await rpc(BEA, "remove_joint_event_member", { eid, member: abe.userId });
    await ada.e2ee.syncEvent(eid);
    let r = await ada.e2ee.reconcile(eventScope(eid));
    if (r === "conflict") r = await ada.e2ee.reconcile(eventScope(eid));
    expect(r).toBe("done");
    expect((await ada.e2ee.groupMembersOf(eventScope(eid))).map((m) => m.userId)).not.toContain(abe.userId);
    expect(await abe.e2ee.syncEvent(eid)).toEqual({ kind: "not_member" });
  });

  it("archiving makes the event read-only", async () => {
    await expect(rpc(BEN, "archive_joint_event", { eid })).rejects.toMatchObject({ code: "42501" });
    await rpc(BEA, "archive_joint_event", { eid });
    expect(fake.db.joint_events.find((e) => e.id === eid)?.status).toBe("archived");
    await ben.e2ee.syncEvent(eid);
    await expect(ben.e2ee.sendPost(eventScope(eid), "too late", [])).rejects.toThrow("archived");
    const { error } = await sbOf(ADA)
      .from("joint_event_schedule")
      .insert({ event_id: eid, title: "Sheva brachos", starts_at: "2027-01-11T18:00:00Z" });
    expect(error).toBeTruthy();
    await expect(rpc(ABE, "join_joint_event", { eid })).rejects.toMatchObject({ code: "42501" });
    // Reading stays possible.
    expect((await ben.e2ee.listPosts(eventScope(eid), { limit: 10 })).posts.length).toBeGreaterThan(0);
  });

  it("leaving takes the person out of the event's groups", async () => {
    await rpc(BEN, "leave_joint_event", { eid });
    expect(fake.db.joint_event_members.some((m) => m.event_id === eid && m.user_id === ben.userId)).toBe(false);
    expect(await ben.e2ee.syncEvent(eid)).toEqual({ kind: "not_member" });
  });
});

describe("good-terms tracker", () => {
  const TOVA = "tova@t.example"; // admin
  const URI = "uri@t.example";
  const VERA = "vera@t.example";
  const WOLF = "wolf@t.example";
  let fid: string;
  let tova: Device;
  let uri: Device;
  let vera: Device;
  let wolf: Device;
  let selfEntry: string;
  let familyEntry: string;
  let circleEntry: string;

  const view = async (d: Device) => (await d.e2ee.listTerms(fid)).filter((e) => e.content);
  const notes = async (d: Device) => (await view(d)).map((e) => e.content!.note).sort();

  it("is off by default; only an admin turns it on", async () => {
    fid = await createFamily(TOVA, "Tracker family");
    await invite(TOVA, fid, URI);
    await invite(TOVA, fid, VERA);
    await invite(TOVA, fid, WOLF);
    tova = await device(TOVA);
    uri = await device(URI);
    vera = await device(VERA);
    wolf = await device(WOLF);
    await tova.e2ee.syncFamily(fid);
    expect(await tova.e2ee.reconcile(fid)).toBe("done");
    for (const d of [uri, vera, wolf]) expect(await d.e2ee.syncFamily(fid)).toEqual({ kind: "ready", unauthorized: false });

    const setting = await sbOf(URI).from("family_settings").select("terms_tracker_enabled").eq("family_id", fid);
    expect(setting.data).toEqual([]);
    await expect(
      uri.e2ee.saveTerms(fid, { subject: vera.userId, status: "great", note: "x", since: "", audience: "self" }),
    ).rejects.toBeTruthy();
    await expect(rpc(URI, "create_pair_group", { fid, other: vera.userId })).rejects.toMatchObject({ code: "42501" });
    await expect(rpc(URI, "set_terms_tracker", { fid, enabled: true })).rejects.toMatchObject({ code: "42501" });
    await rpc(TOVA, "set_terms_tracker", { fid, enabled: true });
    expect((await sbOf(URI).from("family_settings").select("terms_tracker_enabled").eq("family_id", fid)).data).toEqual([
      { terms_tracker_enabled: true },
    ]);
  });

  it("an 'only me' entry is readable by its author only, on all their devices (key in the backup)", async () => {
    selfEntry = await uri.e2ee.saveTerms(fid, {
      subject: vera.userId,
      status: "great",
      note: "self note 1a2b",
      since: "2026-10-01",
      audience: "self",
    });
    expect(await notes(uri)).toEqual(["self note 1a2b"]);
    const row = fake.db.terms_entries.find((t) => t.id === selfEntry)!;
    expect(row.audience).toBe("self");
    expect(row.group_id).toBeNull();
    for (const d of [tova, vera, wolf]) expect(await d.e2ee.listTerms(fid)).toEqual([]);

    // A second browser of Uri's reads it through the backup.
    const uri2 = await openDevice(fake, URI);
    const s = await uri2.e2ee.startLink();
    const { code } = await uri.e2ee.approveLink(s.text);
    expect(await s.poll()).toBe(code);
    await s.confirm();
    const seen = await view(uri2);
    expect(seen.map((e) => [e.content!.note, e.content!.status, e.content!.subject_user])).toEqual([["self note 1a2b", "great", vera.userId]]);
  });

  it("a 'whole family' entry is readable by the family", async () => {
    familyEntry = await uri.e2ee.saveTerms(fid, {
      subject: wolf.userId,
      status: "cool",
      note: "family note 3c4d",
      since: "",
      audience: "family",
    });
    for (const d of [tova, vera, wolf]) {
      const v = await view(d);
      expect(v.map((e) => e.content!.note)).toEqual(["family note 3c4d"]);
      expect(v[0].author).toBe(uri.userId);
      expect(v[0].content!.status).toBe("cool");
    }
  });

  it("a 'circle' entry is readable only by the people the author marked great or fine", async () => {
    circleEntry = await uri.e2ee.saveTerms(fid, {
      subject: tova.userId,
      status: "complicated",
      note: "circle note 5e6f",
      since: "",
      audience: "circle",
    });
    const circle = fake.db.mls_groups.find((g) => g.kind === "circle" && g.owner_user_id === uri.userId)!;
    const audience = fake.db.group_members.filter((m) => m.group_id === circle.id).map((m) => m.user_id).sort();
    expect(audience).toEqual([uri.userId, vera.userId].sort()); // Vera: great; Wolf: cool; Tova: complicated
    expect(await notes(vera)).toEqual(["circle note 5e6f", "family note 3c4d"]);
    expect(await notes(tova)).toEqual(["family note 3c4d"]);
    expect(await notes(wolf)).toEqual(["family note 3c4d"]);
  });

  it("the circle follows status changes: people added can read, people removed cannot", async () => {
    // Wolf goes from cool to fine: he joins the circle and gets the circle entry's new key.
    await uri.e2ee.saveTerms(fid, { id: familyEntry, subject: wolf.userId, status: "fine", note: "family note 3c4d", since: "", audience: "family" });
    expect(await notes(wolf)).toEqual(["circle note 5e6f", "family note 3c4d"]);
    // Vera goes to "not talking": she leaves the circle and the entry is re-keyed without her.
    await uri.e2ee.saveTerms(fid, { id: selfEntry, subject: vera.userId, status: "not_talking", note: "self note 1a2b", since: "", audience: "self" });
    const circle = fake.db.mls_groups.find((g) => g.kind === "circle" && g.owner_user_id === uri.userId)!;
    expect(fake.db.group_members.filter((m) => m.group_id === circle.id).map((m) => m.user_id).sort()).toEqual(
      [uri.userId, wolf.userId].sort(),
    );
    expect(await notes(vera)).toEqual(["family note 3c4d"]);
    expect(await notes(wolf)).toEqual(["circle note 5e6f", "family note 3c4d"]);
    expect((await uri.e2ee.groupMembersOf(groupScope(circle.id))).map((m) => m.userId)).not.toContain(vera.userId);
  });

  it("a 'me and them' entry is readable by the two people only", async () => {
    await vera.e2ee.saveTerms(fid, { subject: wolf.userId, status: "great", note: "pair note 7a8b", since: "", audience: "pair" });
    expect(await notes(wolf)).toContain("pair note 7a8b");
    expect(await notes(vera)).toContain("pair note 7a8b");
    expect(await notes(tova)).not.toContain("pair note 7a8b");
    expect(await notes(uri)).not.toContain("pair note 7a8b");
  });

  it("only the author edits or deletes; deleting removes the row", async () => {
    await expect(
      wolf.e2ee.saveTerms(fid, { id: familyEntry, subject: uri.userId, status: "great", note: "hijack", since: "", audience: "family" }),
    ).rejects.toBeTruthy();
    expect((await sbOf(WOLF).from("terms_entries").delete().eq("id", familyEntry).select("id")).data).toEqual([]);
    await uri.e2ee.deleteTerms(fid, circleEntry);
    expect(fake.db.terms_entries.some((t) => t.id === circleEntry)).toBe(false);
    expect(await notes(wolf)).not.toContain("circle note 5e6f");
  });

  it("the server never sees statuses, notes or subjects", async () => {
    for (const s of ["self note 1a2b", "family note 3c4d", "circle note 5e6f", "pair note 7a8b", "not_talking", "complicated"]) {
      expect(serverHolds(s)).toBe(false);
    }
    for (const t of fake.db.terms_entries) {
      for (const u of [tova, uri, vera, wolf]) expect(contains(byteaToBuffer(t.ciphertext), utf8.encode(u.userId))).toBe(false);
    }
  });

  it("turning the tracker off hides every entry", async () => {
    await rpc(TOVA, "set_terms_tracker", { fid, enabled: false });
    for (const d of [tova, uri, vera, wolf]) expect(await d.e2ee.listTerms(fid)).toEqual([]);
    await expect(
      uri.e2ee.saveTerms(fid, { subject: vera.userId, status: "fine", note: "", since: "", audience: "self" }),
    ).rejects.toBeTruthy();
    await rpc(TOVA, "set_terms_tracker", { fid, enabled: true });
  });

  it("refuses an entry about oneself", async () => {
    await expect(
      uri.e2ee.saveTerms(fid, { subject: uri.userId, status: "fine", note: "", since: "", audience: "self" }),
    ).rejects.toBeInstanceOf(E2EEError);
  });
});

describe("good-terms tracker: audience changes", () => {
  const RINA = "rina@r.example"; // admin
  const SAUL = "saul@r.example"; // author
  const TEDY = "tedy@r.example";
  const XENA = "xena@r.example"; // joins the family later
  let fid: string;
  let rina: Device;
  let saul: Device;
  let tedy: Device;
  let xena: Device;
  let familyEntry: string;
  let pairEntry: string;
  let pairScope: string;

  const noteOf = async (d: Device, id: string) => (await d.e2ee.listTerms(fid)).find((e) => e.id === id)?.content?.note ?? null;
  const keyMessages = (gid: string) => fake.db.mls_messages.filter((m) => m.group_id === gid && m.kind === "application").length;

  async function link(of: Device, email: string): Promise<Device> {
    const d = await openDevice(fake, email);
    const s = await d.e2ee.startLink();
    const { code } = await of.e2ee.approveLink(s.text);
    expect(await s.poll()).toBe(code);
    await s.confirm();
    return d;
  }

  async function reconcile(d: Device, scope: string) {
    await d.e2ee.syncFamily(scope);
    let r = await d.e2ee.reconcile(scope);
    for (let i = 0; i < 3 && r === "conflict"; i++) r = await d.e2ee.reconcile(scope);
    expect(r).toBe("done");
  }

  const currentId = async (d: Device) => (await d.e2ee.listDevices()).find((x) => x.current)!.id;

  it("sets up a family with a 'whole family' and a 'me and them' entry", async () => {
    fid = await createFamily(RINA, "Audience family");
    await invite(RINA, fid, SAUL);
    await invite(RINA, fid, TEDY);
    rina = await device(RINA);
    saul = await device(SAUL);
    tedy = await device(TEDY);
    await rina.e2ee.syncFamily(fid);
    await reconcile(rina, fid);
    for (const d of [saul, tedy]) expect(await d.e2ee.syncFamily(fid)).toEqual({ kind: "ready", unauthorized: false });
    await rpc(RINA, "set_terms_tracker", { fid, enabled: true });

    familyEntry = await saul.e2ee.saveTerms(fid, { subject: tedy.userId, status: "fine", note: "family v1", since: "", audience: "family" });
    familyEntry = await saul.e2ee.saveTerms(fid, { id: familyEntry, subject: tedy.userId, status: "great", note: "family v2", since: "", audience: "family" });
    pairEntry = await saul.e2ee.saveTerms(fid, { subject: tedy.userId, status: "cool", note: "pair v1", since: "", audience: "pair" });
    pairScope = groupScope(fake.db.terms_entries.find((t) => t.id === pairEntry)!.group_id!);
    expect(await noteOf(tedy, familyEntry)).toBe("family v2");
    expect(await noteOf(tedy, pairEntry)).toBe("pair v1");
    expect(await noteOf(rina, pairEntry)).toBeNull();
  });

  it("a family member who joins later reads the current 'family' entry", async () => {
    await invite(RINA, fid, XENA);
    xena = await device(XENA);
    expect(await xena.e2ee.syncFamily(fid)).toEqual({ kind: "waiting" });
    await reconcile(rina, fid); // another member's device adds Xena
    expect(await xena.e2ee.syncFamily(fid)).toEqual({ kind: "ready", unauthorized: false });
    expect(await noteOf(xena, familyEntry)).toBeNull(); // the key went out before she joined

    const gid = rina.e2ee.groupIdOf(fid)!;
    const before = keyMessages(gid);
    await saul.e2ee.syncFamily(fid); // the author's device sees the join and re-sends the current key
    expect(keyMessages(gid)).toBe(before + 1);
    expect(await noteOf(xena, familyEntry)).toBe("family v2");
    // Nothing new to send on the next sync.
    await saul.e2ee.syncFamily(fid);
    expect(keyMessages(gid)).toBe(before + 1);
  });

  it("a device removed from the family group cannot read the next version of a 'family' entry", async () => {
    const xena2 = await link(xena, XENA);
    expect(await xena2.e2ee.syncFamily(fid)).toEqual({ kind: "waiting" });
    await reconcile(rina, fid);
    await saul.e2ee.syncFamily(fid); // joined: current key re-sent
    expect(await noteOf(xena2, familyEntry)).toBe("family v2");
    const oldCiphertext = fake.db.terms_entries.find((t) => t.id === familyEntry)!.ciphertext;

    const xena2Id = await currentId(xena2);
    await xena.e2ee.removeDevice(xena2Id);
    await reconcile(rina, fid);
    expect((await rina.e2ee.groupMembersOf(fid)).map((m) => m.deviceId)).not.toContain(xena2Id);
    await saul.e2ee.syncFamily(fid); // left: the entry is re-encrypted with a new key
    expect(fake.db.terms_entries.find((t) => t.id === familyEntry)!.ciphertext).not.toEqual(oldCiphertext);
    expect(await noteOf(xena2, familyEntry)).toBeNull();
    for (const d of [xena, tedy, rina]) expect(await noteOf(d, familyEntry)).toBe("family v2");

    await saul.e2ee.saveTerms(fid, { id: familyEntry, subject: tedy.userId, status: "great", note: "family v3", since: "", audience: "family" });
    expect(await noteOf(xena2, familyEntry)).toBeNull();
    for (const d of [xena, tedy, rina]) expect(await noteOf(d, familyEntry)).toBe("family v3");
  });

  it("'me and them': a new device of the other person reads the current entry; a removed one cannot read the next version", async () => {
    const tedy2 = await link(tedy, TEDY);
    await tedy.e2ee.syncFamily(pairScope);
    const gid = tedy.e2ee.groupIdOf(pairScope)!;
    await reconcile(tedy, pairScope); // the other person's device adds their new device
    expect(await tedy2.e2ee.syncFamily(pairScope)).toEqual({ kind: "ready", unauthorized: false });
    const before = keyMessages(gid);
    await saul.e2ee.syncFamily(pairScope);
    expect(keyMessages(gid)).toBe(before + 1);
    expect(await noteOf(tedy2, pairEntry)).toBe("pair v1");

    const tedy2Id = await currentId(tedy2);
    await tedy.e2ee.removeDevice(tedy2Id);
    await reconcile(saul, pairScope); // the author's own reconciliation removes it and re-keys
    expect((await saul.e2ee.groupMembersOf(pairScope)).map((m) => m.deviceId)).not.toContain(tedy2Id);
    expect(await noteOf(tedy2, pairEntry)).toBeNull();
    expect(await noteOf(tedy, pairEntry)).toBe("pair v1");

    await saul.e2ee.saveTerms(fid, { id: pairEntry, subject: tedy.userId, status: "fine", note: "pair v2", since: "", audience: "pair" });
    expect(await noteOf(tedy2, pairEntry)).toBeNull();
    expect(await noteOf(tedy, pairEntry)).toBe("pair v2");
    expect(await noteOf(xena, pairEntry)).toBeNull();
  });

  it("re-sends every current key once a day after the membership changed", async () => {
    const gid = rina.e2ee.groupIdOf(fid)!;
    await saul.e2ee.syncFamily(fid);
    const before = keyMessages(gid);
    const now = Date.now();
    const spy = vi.spyOn(Date, "now").mockReturnValue(now + TERMS_RESEND_MS + 60_000);
    try {
      await saul.e2ee.syncFamily(fid);
      expect(keyMessages(gid)).toBe(before + 1); // the one 'family' entry
      await saul.e2ee.syncFamily(fid);
      expect(keyMessages(gid)).toBe(before + 1); // once a day, not on every sync
    } finally {
      spy.mockRestore();
    }
  });
});
