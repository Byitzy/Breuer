// An in-memory fake of the parts of Supabase the web app uses: auth (email
// code), PostgREST tables and RPCs, and storage. No realtime (websocket
// upgrades are refused, so clients fall back to polling).
//
// It implements the real semantics of supabase/migrations/*.sql that the
// encryption protocol depends on: row-level security of every table the app
// touches, the triggers that create family groups and keep group_members in
// step, post_mls_message (compare-and-set on the epoch, HTTP 409
// epoch_conflict), claim_key_package (one-time packages consumed, the
// last-resort package kept), publish_device_list / put_backup (no rollback),
// welcomes, link requests, and the encrypted-media bucket rules. Joint
// events (create, link codes, join/leave, remove, archive, the schedule and
// its event_feed / event_chat groups) and the good-terms tracker
// (family_settings, terms_entries with their audience rules, pair and
// circle groups) follow the same migration.
//
// Used by the unit tests (src/lib/crypto/*.test.ts) and the browser check
// (e2e/feed-e2e.mjs). Sign-in accepts any email with the code `otp`.

import { randomUUID } from "node:crypto";
import { createServer } from "node:http";

const TABLES = [
  "profiles",
  "families",
  "family_members",
  "invites",
  "posts",
  "events",
  "devices",
  "device_lists",
  "key_packages",
  "backups",
  "link_requests",
  "mls_groups",
  "group_members",
  "mls_messages",
  "mls_welcomes",
  "joint_events",
  "joint_event_families",
  "joint_event_members",
  "joint_event_schedule",
  "joint_event_links",
  "family_settings",
  "terms_entries",
];

class HttpError extends Error {
  constructor(status, code, message, details = null) {
    super(message);
    this.status = status;
    this.code = code;
    this.details = details;
  }
}

const deny = (msg = "permission denied") => new HttpError(403, "42501", msg);

function b64url(s) {
  return Buffer.from(s).toString("base64url");
}

function now() {
  return new Date().toISOString();
}

// Strictly increasing timestamps, so "newest" is well defined within a millisecond.
let lastTick = 0;
function tick() {
  lastTick = Math.max(Date.now(), lastTick + 1);
  return new Date(lastTick).toISOString();
}

function nowPlus(ms) {
  return new Date(Date.now() + ms).toISOString();
}

export function createFakeDb() {
  const db = Object.fromEntries(TABLES.map((t) => [t, []]));
  db.users = [];
  db.storage = new Map(); // "bucket/path" -> { bytes: Buffer, owner }
  db.seq = { mls_messages: 0 };
  return db;
}

// ---------------------------------------------------------------------------
// Helpers mirroring the SQL functions
// ---------------------------------------------------------------------------

function helpers(db) {
  const isFamilyMember = (fid, uid) => db.family_members.some((m) => m.family_id === fid && m.user_id === uid);
  const familyRole = (fid, uid) => db.family_members.find((m) => m.family_id === fid && m.user_id === uid)?.role ?? null;
  const isFamilyAdmin = (fid, uid) => familyRole(fid, uid) === "admin";
  const sharesFamilyWith = (uid, other) =>
    db.family_members.some((me) => me.user_id === uid && db.family_members.some((t) => t.family_id === me.family_id && t.user_id === other));
  const isGroupMember = (gid, uid) => db.group_members.some((g) => g.group_id === gid && g.user_id === uid);
  const groupJoinedAt = (gid, uid) => db.group_members.find((g) => g.group_id === gid && g.user_id === uid)?.added_at ?? null;
  const sharesGroupWith = (uid, other) =>
    db.group_members.some((me) => me.user_id === uid && db.group_members.some((t) => t.group_id === me.group_id && t.user_id === other));
  const ownsDevice = (did, uid) => db.devices.some((d) => d.id === did && d.user_id === uid);
  const ownsActiveDevice = (did, uid) => db.devices.some((d) => d.id === did && d.user_id === uid && !d.revoked_at);
  const deviceCanJoinGroup = (did, gid) => {
    const d = db.devices.find((x) => x.id === did);
    const g = db.mls_groups.find((x) => x.id === gid);
    if (!d || !g || d.revoked_at) return false;
    if (!isGroupMember(gid, d.user_id)) return false;
    return !(d.platform === "web" && (g.kind === "chat" || g.kind === "event_chat"));
  };
  const isJointEventMember = (eid, uid) => db.joint_event_members.some((m) => m.event_id === eid && m.user_id === uid);
  const linkedFamilies = (eid) => db.joint_event_families.filter((f) => f.event_id === eid).map((f) => f.family_id);
  const isLinkedFamilyMember = (eid, uid) => linkedFamilies(eid).some((fid) => isFamilyMember(fid, uid));
  const isLinkedFamilyAdmin = (eid, uid) => linkedFamilies(eid).some((fid) => isFamilyAdmin(fid, uid));
  const canSeeJointEvent = (eid, uid) => isJointEventMember(eid, uid) || isLinkedFamilyMember(eid, uid);
  // Admins of the family (family feed) or of a family linked to the event (event feed).
  const isGroupFamilyAdmin = (gid, uid) => {
    const g = db.mls_groups.find((x) => x.id === gid);
    if (!g) return false;
    if (g.kind === "family") return isFamilyAdmin(g.family_id, uid);
    if (g.kind === "event_feed") return isLinkedFamilyAdmin(g.joint_event_id, uid);
    return false;
  };
  // People who can see a joint event may read the names of the families linked to it.
  const sharesJointEventWithFamily = (fid, uid) =>
    db.joint_event_families.some((jf) => jf.family_id === fid && canSeeJointEvent(jf.event_id, uid));
  const eventActive = (eid) => db.joint_events.some((e) => e.id === eid && e.status === "active");
  const canEditJointSchedule = (eid, uid) =>
    eventActive(eid) &&
    isJointEventMember(eid, uid) &&
    linkedFamilies(eid).some((fid) => ["admin", "adult"].includes(familyRole(fid, uid)));
  const termsTrackerEnabled = (fid) => db.family_settings.find((x) => x.family_id === fid)?.terms_tracker_enabled === true;
  const termsAudienceOk = (aud, gid, fid, uid) => {
    const g = gid ? db.mls_groups.find((x) => x.id === gid) : null;
    switch (aud) {
      case "self":
        return gid === null || gid === undefined;
      case "family":
        return !!g && g.kind === "family" && g.family_id === fid;
      case "pair":
        return !!g && g.kind === "pair" && g.family_id === fid && isGroupMember(gid, uid);
      case "circle":
        return !!g && g.kind === "circle" && g.family_id === fid && g.owner_user_id === uid;
      default:
        return false;
    }
  };
  const storageGroupId = (name) => {
    const first = name.split("/")[0];
    return /^[0-9a-f-]{36}$/i.test(first) ? first : null;
  };
  return {
    isFamilyMember,
    familyRole,
    isFamilyAdmin,
    sharesFamilyWith,
    isGroupMember,
    groupJoinedAt,
    sharesGroupWith,
    ownsDevice,
    ownsActiveDevice,
    deviceCanJoinGroup,
    isGroupFamilyAdmin,
    sharesJointEventWithFamily,
    isJointEventMember,
    isLinkedFamilyMember,
    isLinkedFamilyAdmin,
    canSeeJointEvent,
    eventActive,
    canEditJointSchedule,
    termsTrackerEnabled,
    termsAudienceOk,
    storageGroupId,
  };
}

/** A new mls_groups row (every column of the real table). */
function newGroup(fields) {
  return {
    id: randomUUID(),
    epoch: 0,
    family_id: null,
    chat_id: null,
    joint_event_id: null,
    owner_user_id: null,
    created_at: now(),
    ...fields,
  };
}

/** Deletes groups and everything that cascades from them. */
function dropGroups(db, ids) {
  const gone = new Set(ids);
  if (!gone.size) return;
  db.mls_groups = db.mls_groups.filter((g) => !gone.has(g.id));
  db.group_members = db.group_members.filter((m) => !gone.has(m.group_id));
  db.mls_messages = db.mls_messages.filter((m) => !gone.has(m.group_id));
  db.mls_welcomes = db.mls_welcomes.filter((w) => !gone.has(w.group_id));
  db.terms_entries = db.terms_entries.filter((t) => !gone.has(t.group_id));
}

/** Trigger sync_family_group_members (delete): out of the family's groups; own circle/pair groups and entries go. */
function onFamilyMemberDeleted(db, family_id, user_id) {
  const familyGroups = new Set(db.mls_groups.filter((g) => g.family_id === family_id).map((g) => g.id));
  db.group_members = db.group_members.filter((gm) => !(gm.user_id === user_id && familyGroups.has(gm.group_id)));
  dropGroups(
    db,
    db.mls_groups
      .filter((g) => g.family_id === family_id && ["circle", "pair"].includes(g.kind) && g.owner_user_id === user_id)
      .map((g) => g.id),
  );
  dropGroups(
    db,
    db.mls_groups
      .filter((g) => g.family_id === family_id && g.kind === "pair" && db.group_members.filter((m) => m.group_id === g.id).length < 2)
      .map((g) => g.id),
  );
  db.terms_entries = db.terms_entries.filter((t) => !(t.family_id === family_id && t.author_id === user_id));
}

// ---------------------------------------------------------------------------
// Row-level security (select / insert / update / delete), per table
// ---------------------------------------------------------------------------

function policies(db) {
  const h = helpers(db);
  return {
    profiles: {
      select: (r, u) => r.id === u || h.sharesFamilyWith(u, r.id) || h.sharesGroupWith(u, r.id),
      update: (r, u) => r.id === u,
    },
    families: {
      select: (r, u) => h.isFamilyMember(r.id, u) || h.sharesJointEventWithFamily(r.id, u),
      update: (r, u) => h.isFamilyAdmin(r.id, u),
      delete: (r, u) => h.isFamilyAdmin(r.id, u),
    },
    family_members: {
      select: (r, u) => h.isFamilyMember(r.family_id, u),
      update: (r, u) => h.isFamilyAdmin(r.family_id, u),
      delete: (r, u) => r.user_id === u || h.isFamilyAdmin(r.family_id, u),
    },
    invites: {
      select: (r, u) => h.isFamilyAdmin(r.family_id, u),
      delete: (r, u) => h.isFamilyAdmin(r.family_id, u),
    },
    posts: {
      select: (r, u) => h.isFamilyMember(r.family_id, u),
      insert: (r, u) => r.author_id === u && h.isFamilyMember(r.family_id, u),
      delete: (r, u) => r.author_id === u || h.isFamilyAdmin(r.family_id, u),
    },
    events: {
      select: (r, u) => h.isFamilyMember(r.family_id, u),
      insert: (r, u) => r.created_by === u && ["admin", "adult"].includes(h.familyRole(r.family_id, u)),
      update: (r, u) => r.created_by === u || h.isFamilyAdmin(r.family_id, u),
      delete: (r, u) => r.created_by === u || h.isFamilyAdmin(r.family_id, u),
    },
    devices: {
      select: (r, u) => r.user_id === u || h.sharesGroupWith(u, r.user_id),
      insert: (r, u) => r.user_id === u && !r.revoked_at,
      update: (r, u) => r.user_id === u,
    },
    device_lists: {
      select: (r, u) => r.user_id === u || h.sharesGroupWith(u, r.user_id),
    },
    key_packages: {
      select: (r, u) => h.ownsDevice(r.device_id, u),
      insert: (r, u) => h.ownsActiveDevice(r.device_id, u),
      delete: (r, u) => h.ownsDevice(r.device_id, u),
    },
    backups: {
      select: (r, u) => r.user_id === u,
    },
    link_requests: {
      select: (r, u) => r.user_id === u && r.expires_at > now(),
      insert: (r, u) => r.user_id === u && r.expires_at <= nowPlus(10 * 60_000 + 1000),
      update: (r, u) => r.user_id === u && r.expires_at > now(),
      delete: (r, u) => r.user_id === u,
    },
    mls_groups: {
      select: (r, u) => h.isGroupMember(r.id, u),
    },
    group_members: {
      select: (r, u) => h.isGroupMember(r.group_id, u),
    },
    mls_messages: {
      select: (r, u) => {
        const joined = h.groupJoinedAt(r.group_id, u);
        return !!joined && r.created_at >= joined;
      },
      delete: (r, u) => r.kind === "application" && (r.sender_user === u || h.isGroupFamilyAdmin(r.group_id, u)),
    },
    mls_welcomes: {
      select: (r, u) => h.ownsDevice(r.recipient_device, u),
      insert: (r, u) => r.sender_user === u && h.isGroupMember(r.group_id, u) && h.deviceCanJoinGroup(r.recipient_device, r.group_id),
      delete: (r, u) => h.ownsDevice(r.recipient_device, u),
    },
    joint_events: {
      select: (r, u) => h.canSeeJointEvent(r.id, u),
    },
    joint_event_families: {
      select: (r, u) => h.canSeeJointEvent(r.event_id, u),
    },
    joint_event_members: {
      select: (r, u) => h.canSeeJointEvent(r.event_id, u),
    },
    joint_event_schedule: {
      select: (r, u) => h.canSeeJointEvent(r.event_id, u),
      insert: (r, u) => r.created_by === u && h.canEditJointSchedule(r.event_id, u),
      update: (r, u) => h.canEditJointSchedule(r.event_id, u),
      delete: (r, u) => h.canEditJointSchedule(r.event_id, u),
    },
    joint_event_links: {
      select: (r, u) => h.isLinkedFamilyAdmin(r.event_id, u),
      delete: (r, u) => h.isLinkedFamilyAdmin(r.event_id, u),
    },
    family_settings: {
      select: (r, u) => h.isFamilyMember(r.family_id, u),
    },
    terms_entries: {
      select: (r, u) =>
        h.termsTrackerEnabled(r.family_id) && (r.author_id === u || (r.audience !== "self" && h.isGroupMember(r.group_id, u))),
      insert: (r, u) =>
        r.author_id === u &&
        h.isFamilyMember(r.family_id, u) &&
        h.termsTrackerEnabled(r.family_id) &&
        h.termsAudienceOk(r.audience, r.group_id, r.family_id, u),
      // "using" (author) and "with check" (the new row) of the update policy
      update: (r, u) =>
        r.author_id === u &&
        h.isFamilyMember(r.family_id, u) &&
        h.termsTrackerEnabled(r.family_id) &&
        h.termsAudienceOk(r.audience, r.group_id, r.family_id, u),
      delete: (r, u) => r.author_id === u,
    },
  };
}

// Column defaults and checks applied on insert.
function withDefaults(table, row, uid) {
  const r = { ...row };
  const id = () => r.id ?? randomUUID();
  switch (table) {
    case "devices":
      r.id = id();
      r.user_id ??= uid;
      r.label ??= null;
      r.created_at = now();
      r.revoked_at ??= null;
      if (!["ios", "android", "web"].includes(r.platform)) throw new HttpError(400, "23514", "check constraint");
      if (typeof r.mls_signature_key !== "string" || !r.mls_signature_key.startsWith("\\x")) {
        throw new HttpError(400, "22P02", "invalid bytea");
      }
      break;
    case "key_packages":
      r.id = id();
      r.last_resort ??= false;
      r.created_at = now();
      break;
    case "link_requests":
      r.id = id();
      r.user_id ??= uid;
      r.response ??= null;
      r.created_at = now();
      r.expires_at ??= nowPlus(10 * 60_000);
      break;
    case "mls_welcomes":
      r.id = id();
      r.sender_user ??= uid;
      r.created_at = now();
      break;
    case "posts":
      r.id = id();
      r.author_id ??= uid;
      r.created_at = now();
      break;
    case "events":
      r.id = id();
      r.created_by ??= uid;
      r.created_at = now();
      break;
    case "joint_event_schedule":
      r.id = id();
      r.created_by ??= uid;
      r.created_at = now();
      r.ends_at ??= null;
      r.location ??= "";
      r.notes ??= "";
      checkSchedule(r);
      break;
    case "terms_entries":
      r.id = id();
      r.author_id ??= uid;
      r.group_id ??= null;
      r.updated_at = tick();
      checkTerms(r);
      break;
    default:
      throw deny(`inserts into ${table} go through RPCs`);
  }
  return r;
}

function checkSchedule(r) {
  const title = String(r.title ?? "");
  if (title.length < 1 || title.length > 200) throw new HttpError(400, "23514", "check constraint (title)");
  if (!r.starts_at || Number.isNaN(Date.parse(r.starts_at))) throw new HttpError(400, "23502", "starts_at is required");
  if (r.ends_at && Date.parse(r.ends_at) < Date.parse(r.starts_at)) throw new HttpError(400, "23514", "check constraint (ends_at)");
  if (String(r.location).length > 500 || String(r.notes).length > 5000) throw new HttpError(400, "23514", "check constraint");
}

function checkTerms(r) {
  if (!["self", "pair", "family", "circle"].includes(r.audience)) throw new HttpError(400, "23514", "check constraint (audience)");
  if ((r.audience === "self") !== (r.group_id === null)) throw new HttpError(400, "23514", "check constraint (group)");
  if (typeof r.ciphertext !== "string" || !r.ciphertext.startsWith("\\x")) throw new HttpError(400, "22P02", "invalid bytea");
  const n = (r.ciphertext.length - 2) / 2;
  if (n < 1 || n > 65536) throw new HttpError(400, "23514", "check constraint (ciphertext)");
}

// Unique constraints checked on insert.
function checkUnique(db, table, r) {
  if (db[table].some((x) => x.id !== undefined && x.id === r.id)) {
    throw new HttpError(409, "23505", "duplicate key value violates unique constraint");
  }
  if (table === "key_packages" && r.last_resort && db.key_packages.some((x) => x.device_id === r.device_id && x.last_resort)) {
    throw new HttpError(409, "23505", "duplicate key value violates unique constraint \"key_packages_one_last_resort\"");
  }
}

// Triggers on update.
function guardUpdate(table, oldRow, newRow) {
  if (table === "devices") {
    for (const c of ["id", "user_id", "platform", "mls_signature_key", "created_at"]) {
      if (newRow[c] !== oldRow[c]) throw deny("only a device's label and revocation can change");
    }
    if (oldRow.revoked_at && newRow.revoked_at !== oldRow.revoked_at) throw deny("a revoked device stays revoked");
  }
  if (table === "link_requests" && newRow.expires_at > nowPlus(10 * 60_000 + 1000)) throw deny();
  if (table === "joint_event_schedule") {
    for (const c of ["id", "event_id"]) if (newRow[c] !== oldRow[c]) throw deny();
    checkSchedule(newRow);
  }
  if (table === "terms_entries") {
    for (const c of ["id", "author_id", "family_id"]) if (newRow[c] !== oldRow[c]) throw deny();
    newRow.group_id ??= null;
    checkTerms(newRow);
    newRow.updated_at = tick(); // trigger: touch_terms_entry
  }
}

// ---------------------------------------------------------------------------
// RPCs
// ---------------------------------------------------------------------------

function rpcs(db) {
  const h = helpers(db);
  const need = (uid) => {
    if (!uid) throw deny("not signed in");
  };

  function addFamilyMember(family_id, user_id, role) {
    if (db.family_members.some((m) => m.family_id === family_id && m.user_id === user_id)) return false;
    db.family_members.push({ family_id, user_id, role, joined_at: now() });
    // trigger: sync_family_group_members
    for (const g of db.mls_groups.filter((x) => x.kind === "family" && x.family_id === family_id)) {
      if (!h.isGroupMember(g.id, user_id)) db.group_members.push({ group_id: g.id, user_id, added_at: now() });
    }
    return true;
  }

  function addJointEventMember(event_id, user_id) {
    if (h.isJointEventMember(event_id, user_id)) return;
    db.joint_event_members.push({ event_id, user_id, added_at: now() });
    // trigger: sync_joint_event_group_members
    for (const g of db.mls_groups.filter((x) => x.joint_event_id === event_id && ["event_feed", "event_chat"].includes(x.kind))) {
      if (!h.isGroupMember(g.id, user_id)) db.group_members.push({ group_id: g.id, user_id, added_at: now() });
    }
  }

  function removeJointEventMember(event_id, user_id) {
    db.joint_event_members = db.joint_event_members.filter((m) => !(m.event_id === event_id && m.user_id === user_id));
    const groups = new Set(
      db.mls_groups.filter((x) => x.joint_event_id === event_id && ["event_feed", "event_chat"].includes(x.kind)).map((g) => g.id),
    );
    db.group_members = db.group_members.filter((gm) => !(gm.user_id === user_id && groups.has(gm.group_id)));
  }

  const archived = () => deny("event_archived");
  const bad = (msg) => new HttpError(400, "22023", msg);

  return {
    create_joint_event(uid, { fid, event_title }) {
      if (!h.isFamilyAdmin(fid, uid)) throw deny("only family admins can create joint events");
      const title = String(event_title ?? "").trim();
      if (title.length < 1 || title.length > 200) throw new HttpError(400, "23514", "check constraint");
      const e = { id: randomUUID(), title, status: "active", created_by_family: fid, created_by: uid, created_at: now() };
      db.joint_events.push(e);
      // trigger: on_joint_event_created
      db.mls_groups.push(newGroup({ kind: "event_feed", joint_event_id: e.id }), newGroup({ kind: "event_chat", joint_event_id: e.id }));
      db.joint_event_families.push({ event_id: e.id, family_id: fid, linked_by: uid, linked_at: now() });
      addJointEventMember(e.id, uid);
      return e.id;
    },
    create_joint_event_link(uid, { eid }) {
      if (!h.isLinkedFamilyAdmin(eid, uid)) throw deny("only admins of a linked family can invite another family");
      if (!h.eventActive(eid)) throw archived();
      const alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
      let code;
      do {
        code = Array.from({ length: 8 }, () => alphabet[Math.floor(Math.random() * alphabet.length)]).join("");
      } while (db.joint_event_links.some((l) => l.code === code));
      db.joint_event_links.push({ code, event_id: eid, created_by: uid, expires_at: nowPlus(14 * 86_400_000), used_at: null, created_at: now() });
      return code;
    },
    accept_joint_event_link(uid, { link_code, fid }) {
      if (!h.isFamilyAdmin(fid, uid)) throw deny("only family admins can link a family to an event");
      const lnk = db.joint_event_links.find((l) => l.code === String(link_code ?? "").trim().toUpperCase());
      if (!lnk || lnk.used_at || lnk.expires_at < now()) throw bad("link code is invalid or expired");
      if (!h.eventActive(lnk.event_id)) throw archived();
      if (db.joint_event_families.some((f) => f.event_id === lnk.event_id && f.family_id === fid)) {
        throw bad("family is already linked to this event");
      }
      lnk.used_at = now();
      db.joint_event_families.push({ event_id: lnk.event_id, family_id: fid, linked_by: uid, linked_at: now() });
      return lnk.event_id;
    },
    join_joint_event(uid, { eid }) {
      if (!h.isLinkedFamilyMember(eid, uid)) throw deny("only members of a linked family can join");
      if (!h.eventActive(eid)) throw archived();
      addJointEventMember(eid, uid);
    },
    leave_joint_event(uid, { eid }) {
      need(uid);
      removeJointEventMember(eid, uid);
    },
    remove_joint_event_member(uid, { eid, member }) {
      if (!h.isLinkedFamilyAdmin(eid, uid)) throw deny("only admins of a linked family can remove people");
      removeJointEventMember(eid, member);
    },
    archive_joint_event(uid, { eid }) {
      if (!h.isLinkedFamilyAdmin(eid, uid)) throw deny("only admins of a linked family can archive the event");
      const e = db.joint_events.find((x) => x.id === eid);
      if (e) e.status = "archived";
    },
    set_terms_tracker(uid, { fid, enabled }) {
      if (!h.isFamilyAdmin(fid, uid)) throw deny("only family admins can change this setting");
      const row = db.family_settings.find((x) => x.family_id === fid);
      const next = { family_id: fid, terms_tracker_enabled: enabled === true, updated_by: uid, updated_at: now() };
      if (row) Object.assign(row, next);
      else db.family_settings.push(next);
    },
    create_circle_group(uid, { fid }) {
      if (!h.isFamilyMember(fid, uid) || !h.termsTrackerEnabled(fid)) throw deny("the tracker is not enabled for you in this family");
      let g = db.mls_groups.find((x) => x.kind === "circle" && x.family_id === fid && x.owner_user_id === uid);
      if (!g) {
        g = newGroup({ kind: "circle", family_id: fid, owner_user_id: uid });
        db.mls_groups.push(g);
      }
      if (!h.isGroupMember(g.id, uid)) db.group_members.push({ group_id: g.id, user_id: uid, added_at: now() });
      return g.id;
    },
    set_circle_members(uid, { p_group, user_ids }) {
      const g = db.mls_groups.find((x) => x.id === p_group);
      if (!g || g.kind !== "circle" || g.owner_user_id !== uid) throw deny("not your circle");
      const wanted = Array.isArray(user_ids) ? user_ids : [];
      if (wanted.some((u) => !u || !h.isFamilyMember(g.family_id, u))) throw deny("circle members must belong to the family");
      db.group_members = db.group_members.filter((m) => !(m.group_id === p_group && m.user_id !== uid && !wanted.includes(m.user_id)));
      for (const u of [...wanted, uid]) {
        if (!h.isGroupMember(p_group, u)) db.group_members.push({ group_id: p_group, user_id: u, added_at: now() });
      }
    },
    create_pair_group(uid, { fid, other }) {
      if (!h.isFamilyMember(fid, uid) || !h.termsTrackerEnabled(fid)) throw deny("the tracker is not enabled for you in this family");
      if (!other || other === uid || !h.isFamilyMember(fid, other)) throw deny("the other person must belong to the family");
      const g = db.mls_groups.find(
        (x) => x.kind === "pair" && x.family_id === fid && h.isGroupMember(x.id, uid) && h.isGroupMember(x.id, other),
      );
      if (g) return g.id;
      const ng = newGroup({ kind: "pair", family_id: fid, owner_user_id: uid });
      db.mls_groups.push(ng);
      db.group_members.push({ group_id: ng.id, user_id: uid, added_at: now() }, { group_id: ng.id, user_id: other, added_at: now() });
      return ng.id;
    },
    create_family(uid, { family_name }) {
      need(uid);
      const name = String(family_name ?? "").trim();
      if (name.length < 1 || name.length > 80) throw new HttpError(400, "23514", "check constraint");
      const f = { id: randomUUID(), name, created_by: uid, created_at: now() };
      db.families.push(f);
      // trigger: on_family_created
      db.mls_groups.push(newGroup({ kind: "family", family_id: f.id }));
      addFamilyMember(f.id, uid, "admin");
      return f;
    },
    create_invite(uid, { fid, invite_role = "adult" }) {
      if (!h.isFamilyAdmin(fid, uid)) throw new HttpError(400, "P0001", "only family admins can create invites");
      const alphabet = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
      let code;
      do {
        code = Array.from({ length: 8 }, () => alphabet[Math.floor(Math.random() * alphabet.length)]).join("");
      } while (db.invites.some((i) => i.code === code));
      const inv = {
        code,
        family_id: fid,
        role: invite_role,
        created_by: uid,
        expires_at: nowPlus(14 * 86_400_000),
        max_uses: 25,
        uses: 0,
        created_at: now(),
      };
      db.invites.push(inv);
      return inv;
    },
    accept_invite(uid, { invite_code }) {
      need(uid);
      const inv = db.invites.find((i) => i.code === String(invite_code).trim().toUpperCase());
      if (!inv || inv.expires_at < now() || inv.uses >= inv.max_uses) {
        throw new HttpError(400, "P0001", "invite code is invalid or expired");
      }
      if (addFamilyMember(inv.family_id, uid, inv.role)) inv.uses++;
      return inv.family_id;
    },
    publish_device_list(uid, { new_version, new_signed_list }) {
      need(uid);
      const cur = db.device_lists.find((d) => d.user_id === uid);
      if (cur && cur.version >= Number(new_version)) {
        throw new HttpError(409, "PT409", "version_rollback", "the device list version must be higher than the current one");
      }
      if (cur) Object.assign(cur, { version: Number(new_version), signed_list: new_signed_list, updated_at: now() });
      else db.device_lists.push({ user_id: uid, version: Number(new_version), signed_list: new_signed_list, updated_at: now() });
      return Number(new_version);
    },
    put_backup(uid, { new_version, new_blob }) {
      need(uid);
      const cur = db.backups.find((d) => d.user_id === uid);
      if (cur && cur.version >= Number(new_version)) {
        throw new HttpError(409, "PT409", "version_rollback", "the backup version must be higher than the current one");
      }
      if (cur) Object.assign(cur, { version: Number(new_version), blob: new_blob, updated_at: now() });
      else db.backups.push({ user_id: uid, version: Number(new_version), blob: new_blob, updated_at: now() });
      return Number(new_version);
    },
    claim_key_package(uid, { target_device, for_group }) {
      if (!uid || !h.isGroupMember(for_group, uid)) throw deny("not a member of this group");
      const g = db.mls_groups.find((x) => x.id === for_group);
      const d = db.devices.find((x) => x.id === target_device);
      if (!d || d.revoked_at) throw new HttpError(404, "P0002", "device not found or revoked");
      if (d.platform === "web" && (g.kind === "chat" || g.kind === "event_chat")) throw deny("chats are phones only");
      if (!h.isGroupMember(for_group, d.user_id)) throw deny("that device's owner is not in this group");
      const oneTime = db.key_packages
        .filter((k) => k.device_id === target_device && !k.last_resort)
        .sort((a, b) => (a.created_at < b.created_at ? -1 : 1))[0];
      if (oneTime) {
        db.key_packages.splice(db.key_packages.indexOf(oneTime), 1);
        return oneTime.key_package;
      }
      const lr = db.key_packages.find((k) => k.device_id === target_device && k.last_resort);
      if (lr) return lr.key_package;
      throw new HttpError(404, "P0002", "no_key_package");
    },
    post_mls_message(uid, { p_group, p_epoch, p_kind, p_ciphertext, p_sender_device }) {
      need(uid);
      if (!["commit", "application", "proposal"].includes(p_kind)) throw new HttpError(400, "22023", "unknown message kind");
      const g = db.mls_groups.find((x) => x.id === p_group);
      if (!g || !h.isGroupMember(p_group, uid)) throw deny("not a member of this group");
      const d = db.devices.find((x) => x.id === p_sender_device && x.user_id === uid && !x.revoked_at);
      if (!d) throw deny("sender device is not yours or is revoked");
      if (d.platform === "web" && (g.kind === "chat" || g.kind === "event_chat")) throw deny("chats are phones only");
      if (p_kind === "application" && g.joint_event_id && !h.eventActive(g.joint_event_id)) throw deny("event_archived");
      if (Number(p_epoch) !== g.epoch) {
        throw new HttpError(409, "PT409", "epoch_conflict", `current epoch is ${g.epoch}`);
      }
      if (typeof p_ciphertext !== "string" || !p_ciphertext.startsWith("\\x") || p_ciphertext.length < 4) {
        throw new HttpError(400, "22P02", "invalid bytea");
      }
      if (p_kind === "commit") g.epoch += 1;
      const id = ++db.seq.mls_messages;
      db.mls_messages.push({
        id,
        group_id: p_group,
        epoch: Number(p_epoch),
        kind: p_kind,
        sender_user: uid,
        sender_device: p_sender_device,
        ciphertext: p_ciphertext,
        created_at: now(),
      });
      return [{ id, epoch: g.epoch }];
    },
  };
}

// ---------------------------------------------------------------------------
// PostgREST query handling
// ---------------------------------------------------------------------------

function splitTop(s) {
  const out = [];
  let depth = 0;
  let cur = "";
  for (const ch of s) {
    if (ch === "(") depth++;
    if (ch === ")") depth--;
    if (ch === "," && depth === 0) {
      out.push(cur);
      cur = "";
    } else cur += ch;
  }
  if (cur) out.push(cur);
  return out.map((x) => x.trim()).filter(Boolean);
}

const EMBEDS = {
  family_members: { families: { table: "families", fk: "family_id" } },
};

function project(db, table, row, select, uid, pol) {
  if (!select || select === "*") return { ...row };
  const out = {};
  for (const part of splitTop(select)) {
    const m = part.match(/^(\w+)(?:!\w+)?\((.*)\)$/);
    if (m) {
      const rel = EMBEDS[table]?.[m[1]];
      if (!rel) throw new HttpError(400, "PGRST200", `no relationship ${m[1]}`);
      const target = db[rel.table].find((x) => x.id === row[rel.fk] && (!pol[rel.table]?.select || pol[rel.table].select(x, uid)));
      out[m[1]] = target ? project(db, rel.table, target, m[2], uid, pol) : null;
    } else if (part === "*") {
      Object.assign(out, row);
    } else {
      out[part] = row[part];
    }
  }
  return out;
}

function cmp(a, b) {
  if (typeof a === "number") return a - Number(b);
  const x = String(a);
  return x < b ? -1 : x > b ? 1 : 0;
}

function matchFilter(row, col, expr) {
  const v = row[col];
  const dot = expr.indexOf(".");
  const op = expr.slice(0, dot);
  const val = expr.slice(dot + 1);
  switch (op) {
    case "eq":
      return v !== null && v !== undefined && String(v) === val;
    case "neq":
      return String(v) !== val;
    case "gt":
      return v !== null && cmp(v, val) > 0;
    case "gte":
      return v !== null && cmp(v, val) >= 0;
    case "lt":
      return v !== null && cmp(v, val) < 0;
    case "lte":
      return v !== null && cmp(v, val) <= 0;
    case "is":
      return val === "null" ? v === null || v === undefined : String(v) === val;
    case "in": {
      const list = val
        .replace(/^\(/, "")
        .replace(/\)$/, "")
        .split(",")
        .map((x) => x.replace(/^"|"$/g, ""));
      return list.includes(String(v));
    }
    default:
      throw new HttpError(400, "PGRST100", `unsupported operator ${op}`);
  }
}

const RESERVED = new Set(["select", "order", "limit", "offset", "on_conflict", "columns"]);

function filterRows(rows, params) {
  let out = rows;
  for (const [k, v] of params) {
    if (RESERVED.has(k)) continue;
    out = out.filter((r) => matchFilter(r, k, v));
  }
  return out;
}

function orderRows(rows, order) {
  if (!order) return rows;
  const keys = order.split(",").map((o) => {
    const [col, dir] = o.split(".");
    return { col, desc: dir === "desc" };
  });
  return [...rows].sort((a, b) => {
    for (const { col, desc } of keys) {
      const x = a[col];
      const y = b[col];
      if (x === y) continue;
      const c = typeof x === "number" ? x - y : String(x) < String(y) ? -1 : 1;
      return desc ? -c : c;
    }
    return 0;
  });
}

// ---------------------------------------------------------------------------
// HTTP server
// ---------------------------------------------------------------------------

export async function startFakeSupabase({ port = 0, otp = "123456", db = createFakeDb() } = {}) {
  const pol = policies(db);
  const rpc = rpcs(db);
  const h = helpers(db);

  function userFor(email) {
    let u = db.users.find((x) => x.email === email);
    if (!u) {
      u = {
        id: randomUUID(),
        aud: "authenticated",
        role: "authenticated",
        email,
        email_confirmed_at: now(),
        phone: "",
        app_metadata: { provider: "email", providers: ["email"] },
        user_metadata: {},
        identities: [],
        created_at: now(),
        updated_at: now(),
      };
      db.users.push(u);
      // trigger: handle_new_user
      db.profiles.push({ id: u.id, display_name: email.split("@")[0], avatar_path: null, created_at: now() });
    }
    return u;
  }

  function session(u) {
    const exp = Math.floor(Date.now() / 1000) + 3600;
    const token = [
      b64url(JSON.stringify({ alg: "HS256", typ: "JWT" })),
      b64url(JSON.stringify({ sub: u.id, email: u.email, role: "authenticated", aud: "authenticated", exp, iat: exp - 3600 })),
      b64url("fake-signature"),
    ].join(".");
    return {
      access_token: token,
      token_type: "bearer",
      expires_in: 3600,
      expires_at: exp,
      refresh_token: `refresh-${u.id}`,
      user: u,
    };
  }

  function uidFrom(req) {
    const auth = req.headers.authorization ?? "";
    const m = auth.match(/^Bearer (.+)$/);
    if (!m) return null;
    const parts = m[1].split(".");
    if (parts.length !== 3) return null;
    try {
      const payload = JSON.parse(Buffer.from(parts[1], "base64url").toString());
      return db.users.some((u) => u.id === payload.sub) ? payload.sub : null;
    } catch {
      return null;
    }
  }

  async function body(req) {
    const chunks = [];
    for await (const c of req) chunks.push(c);
    return Buffer.concat(chunks);
  }

  function send(res, status, data, headers = {}) {
    if (data === undefined || data === null) {
      res.writeHead(status, headers);
      res.end();
      return;
    }
    if (Buffer.isBuffer(data)) {
      res.writeHead(status, { "Content-Type": "application/octet-stream", ...headers });
      res.end(data);
      return;
    }
    res.writeHead(status, { "Content-Type": "application/json", ...headers });
    res.end(JSON.stringify(data));
  }

  async function handleAuth(req, res, path, url) {
    if (path === "/auth/v1/otp" && req.method === "POST") return send(res, 200, {});
    if (path === "/auth/v1/verify" && req.method === "POST") {
      const b = JSON.parse((await body(req)).toString() || "{}");
      if (b.token !== otp || !b.email) return send(res, 403, { code: "otp_expired", message: "Token has expired or is invalid" });
      return send(res, 200, session(userFor(String(b.email).toLowerCase())));
    }
    if (path === "/auth/v1/token" && req.method === "POST") {
      const b = JSON.parse((await body(req)).toString() || "{}");
      if (url.searchParams.get("grant_type") === "refresh_token") {
        const u = db.users.find((x) => `refresh-${x.id}` === b.refresh_token);
        if (!u) return send(res, 400, { code: "refresh_token_not_found", message: "Invalid Refresh Token" });
        return send(res, 200, session(u));
      }
      return send(res, 400, { message: "unsupported grant" });
    }
    if (path === "/auth/v1/user" && req.method === "GET") {
      const uid = uidFrom(req);
      const u = db.users.find((x) => x.id === uid);
      return u ? send(res, 200, u) : send(res, 401, { message: "invalid token" });
    }
    if (path === "/auth/v1/logout") return send(res, 204);
    return send(res, 404, { message: "not found" });
  }

  async function handleRest(req, res, path, url) {
    const uid = uidFrom(req);
    if (path.startsWith("/rest/v1/rpc/")) {
      const fn = path.slice("/rest/v1/rpc/".length);
      if (!rpc[fn]) throw new HttpError(404, "PGRST202", `function ${fn} not found`);
      const args = JSON.parse((await body(req)).toString() || "{}");
      return send(res, 200, rpc[fn](uid, args) ?? null);
    }
    const table = path.slice("/rest/v1/".length);
    if (!db[table] || !pol[table]) throw new HttpError(404, "42P01", `relation ${table} does not exist`);
    if (!uid) throw deny();
    const p = pol[table];
    const params = [...url.searchParams.entries()];
    const select = url.searchParams.get("select");
    const prefer = req.headers.prefer ?? "";
    const wantsObject = (req.headers.accept ?? "").includes("application/vnd.pgrst.object+json");
    const representation = prefer.includes("return=representation");
    const visible = () => db[table].filter((r) => p.select?.(r, uid));

    const reply = (rows, status = 200) => {
      const projected = rows.map((r) => project(db, table, r, select, uid, pol));
      const headers = {};
      if (prefer.includes("count=exact")) headers["Content-Range"] = `0-${Math.max(rows.length - 1, 0)}/${rows.length}`;
      if (req.method === "HEAD") return send(res, status, null, headers);
      if (wantsObject) {
        if (projected.length !== 1) {
          throw new HttpError(406, "PGRST116", "JSON object requested, multiple (or no) rows returned");
        }
        return send(res, status, projected[0], headers);
      }
      return send(res, status, projected, headers);
    };

    if (req.method === "GET" || req.method === "HEAD") {
      let rows = orderRows(filterRows(visible(), params), url.searchParams.get("order"));
      const offset = Number(url.searchParams.get("offset") ?? 0);
      const limit = url.searchParams.get("limit");
      const total = rows.length;
      rows = rows.slice(offset, limit ? offset + Number(limit) : undefined);
      if (prefer.includes("count=exact") && req.method === "HEAD") {
        return send(res, 200, null, { "Content-Range": `*/${total}` });
      }
      return reply(rows);
    }

    if (req.method === "POST") {
      const raw = JSON.parse((await body(req)).toString() || "[]");
      const input = Array.isArray(raw) ? raw : [raw];
      const rows = input.map((r) => withDefaults(table, r, uid));
      for (const r of rows) {
        if (!p.insert || !p.insert(r, uid)) throw deny(`new row violates row-level security policy for table "${table}"`);
      }
      for (const r of rows) {
        checkUnique(db, table, r);
        db[table].push(r);
      }
      return representation ? reply(rows, 201) : send(res, 201, null);
    }

    if (req.method === "PATCH") {
      const patch = JSON.parse((await body(req)).toString() || "{}");
      const targets = filterRows(visible(), params).filter((r) => p.update?.(r, uid));
      const updated = [];
      for (const r of targets) {
        const next = { ...r, ...patch };
        guardUpdate(table, r, next);
        if (!p.update(next, uid)) throw deny(`new row violates row-level security policy for table "${table}"`);
        updated.push([r, next]);
      }
      for (const [r, next] of updated) Object.assign(r, next);
      return representation ? reply(updated.map(([r]) => r)) : send(res, 204);
    }

    if (req.method === "DELETE") {
      const targets = filterRows(visible(), params).filter((r) => p.delete?.(r, uid));
      db[table] = db[table].filter((r) => !targets.includes(r));
      if (table === "family_members") {
        for (const t of targets) onFamilyMemberDeleted(db, t.family_id, t.user_id);
      }
      return representation ? reply(targets) : send(res, 204);
    }
    throw new HttpError(405, "PGRST105", "method not allowed");
  }

  async function handleStorage(req, res, path) {
    const uid = uidFrom(req);
    if (!uid) throw deny();
    const m = path.match(/^\/storage\/v1\/object\/(?:authenticated\/)?([^/]+)(?:\/(.+))?$/);
    if (!m) throw new HttpError(404, "404", "not found");
    const bucket = m[1];
    const name = m[2] ? decodeURIComponent(m[2]) : null;
    const allowed = (n) => {
      if (bucket === "encrypted-media") return h.isGroupMember(h.storageGroupId(n), uid);
      if (bucket === "family-media") return h.isFamilyMember(n.split("/")[0], uid);
      return false;
    };
    if (req.method === "POST" && name) {
      const bytes = await body(req);
      if (!allowed(name)) return send(res, 400, { statusCode: "403", error: "Unauthorized", message: "new row violates row-level security policy" });
      const key = `${bucket}/${name}`;
      if (db.storage.has(key)) return send(res, 400, { statusCode: "409", error: "Duplicate", message: "The resource already exists" });
      db.storage.set(key, { bytes, owner: uid, contentType: req.headers["content-type"] ?? "" });
      return send(res, 200, { Key: key, Id: randomUUID() });
    }
    if (req.method === "GET" && name) {
      const obj = db.storage.get(`${bucket}/${name}`);
      if (!obj || !allowed(name)) return send(res, 400, { statusCode: "404", error: "not_found", message: "Object not found" });
      return send(res, 200, obj.bytes);
    }
    if (req.method === "DELETE" && !name) {
      const { prefixes = [] } = JSON.parse((await body(req)).toString() || "{}");
      const removed = [];
      for (const n of prefixes) {
        const key = `${bucket}/${n}`;
        const obj = db.storage.get(key);
        const gid = h.storageGroupId(n);
        if (obj && (obj.owner === uid || (bucket === "encrypted-media" && h.isGroupFamilyAdmin(gid, uid)))) {
          db.storage.delete(key);
          removed.push({ name: n });
        }
      }
      return send(res, 200, removed);
    }
    throw new HttpError(405, "405", "method not allowed");
  }

  const server = createServer(async (req, res) => {
    res.setHeader("Access-Control-Allow-Origin", "*");
    res.setHeader("Access-Control-Expose-Headers", "Content-Range, X-Total-Count");
    if (req.method === "OPTIONS") {
      res.writeHead(204, {
        "Access-Control-Allow-Methods": "GET,POST,PATCH,DELETE,PUT,HEAD,OPTIONS",
        "Access-Control-Allow-Headers": req.headers["access-control-request-headers"] ?? "*",
        "Access-Control-Max-Age": "600",
      });
      return res.end();
    }
    const url = new URL(req.url, "http://localhost");
    const path = url.pathname;
    try {
      if (path.startsWith("/auth/v1/")) return await handleAuth(req, res, path, url);
      if (path.startsWith("/rest/v1/")) return await handleRest(req, res, path, url);
      if (path.startsWith("/storage/v1/")) return await handleStorage(req, res, path);
      send(res, 404, { message: "not found" });
    } catch (e) {
      if (e instanceof HttpError) {
        send(res, e.status, { code: e.code, message: e.message, details: e.details, hint: null });
      } else {
        send(res, 500, { code: "XX000", message: String(e?.message ?? e), details: null, hint: null });
      }
    }
  });
  // No realtime: refuse websocket upgrades so clients fall back to polling.
  server.on("upgrade", (_req, socket) => socket.destroy());

  await new Promise((resolve) => server.listen(port, "127.0.0.1", resolve));
  const actualPort = server.address().port;
  return {
    url: `http://127.0.0.1:${actualPort}`,
    port: actualPort,
    db,
    /** A session for `email` without going through the UI (tests). */
    signIn: (email) => session(userFor(email)),
    close: () =>
      new Promise((resolve) => {
        server.closeAllConnections?.();
        server.close(() => resolve());
      }),
  };
}

/** Decodes a stored "\x..." bytea value. */
export function byteaToBuffer(v) {
  return Buffer.from(String(v).slice(2), "hex");
}
