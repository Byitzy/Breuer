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
// welcomes, link requests, and the encrypted-media bucket rules.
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
  const isGroupFamilyAdmin = (gid, uid) => {
    const g = db.mls_groups.find((x) => x.id === gid);
    return !!g && g.kind === "family" && isFamilyAdmin(g.family_id, uid);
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
    storageGroupId,
  };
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
      select: (r, u) => h.isFamilyMember(r.id, u),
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
    default:
      throw deny(`inserts into ${table} go through RPCs`);
  }
  return r;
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

  return {
    create_family(uid, { family_name }) {
      need(uid);
      const name = String(family_name ?? "").trim();
      if (name.length < 1 || name.length > 80) throw new HttpError(400, "23514", "check constraint");
      const f = { id: randomUUID(), name, created_by: uid, created_at: now() };
      db.families.push(f);
      // trigger: on_family_created
      db.mls_groups.push({ id: randomUUID(), kind: "family", epoch: 0, family_id: f.id, created_at: now() });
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
        for (const t of targets) {
          db.group_members = db.group_members.filter(
            (gm) => !(gm.user_id === t.user_id && db.mls_groups.some((g) => g.id === gm.group_id && g.family_id === t.family_id)),
          );
        }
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
        if (obj && obj.owner === uid) {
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
