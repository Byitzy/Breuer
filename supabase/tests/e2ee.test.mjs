// Security rules for end-to-end encryption, chats, joint events and the
// good-terms tracker (supabase/migrations/*_encryption.sql). Runs all
// migrations in PGlite (in-process Postgres) with minimal stubs of
// Supabase's auth/storage schemas, the same way as rls.test.mjs.
//   cd supabase/tests && npm install && npm test
import { PGlite } from '@electric-sql/pglite';
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto';
import { readFileSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import assert from 'node:assert/strict';

const here = dirname(fileURLToPath(import.meta.url));
const migDir = join(here, '..', 'migrations');

const STUBS = `
create role anon nologin; create role authenticated nologin;
create schema auth; create schema storage;
create table auth.users (id uuid primary key, email text, raw_user_meta_data jsonb default '{}');
create function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create table storage.buckets (id text primary key, name text, public boolean);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, owner uuid default auth.uid());
alter table storage.objects enable row level security;
create publication supabase_realtime;
grant usage on schema public, auth, storage to authenticated, anon;
`;
// Like Supabase: signed-in users have table privileges; RLS decides.
const GRANTS = `
grant select, insert, update, delete on all tables in schema public to authenticated;
grant select, insert, update, delete on storage.objects to authenticated;
`;

const db = await PGlite.create({ extensions: { pgcrypto } });
await db.exec(STUBS);
for (const f of readdirSync(migDir).sort()) await db.exec(readFileSync(join(migDir, f), 'utf8'));
await db.exec(GRANTS);

// Family A (Breuer): ana admin, ben adult, kid child, lou joins later.
// Family B (Klein): bob admin, bea adult. eve is a stranger to everyone.
const ids = {
  ana: '00000000-0000-0000-0000-00000000000a',
  ben: '00000000-0000-0000-0000-00000000000b',
  kid: '00000000-0000-0000-0000-00000000000c',
  lou: '00000000-0000-0000-0000-00000000000d',
  eve: '00000000-0000-0000-0000-00000000000e',
  bob: '00000000-0000-0000-0000-0000000000b0',
  bea: '00000000-0000-0000-0000-0000000000b1',
};
for (const [n, id] of Object.entries(ids))
  await db.query(`insert into auth.users (id, email) values ($1, $2)`, [id, `${n}@example.com`]);

async function as(user, sql, params = []) {
  await db.exec(`reset role`);
  await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [user]);
  await db.exec(`set role authenticated`);
  try { return await db.query(sql, params); } finally { await db.exec(`reset role`); }
}
async function fails(p, pattern, code) {
  let err;
  try { await p; } catch (e) { err = e; }
  assert.ok(err, `expected an error${pattern ? ` matching ${pattern}` : ''}`);
  if (pattern) assert.match(err.message, pattern);
  if (code) assert.equal(err.code, code);
}
const bytes = (s) => new TextEncoder().encode(s);
const text = (b) => new TextDecoder().decode(b);
const one = async (user, sql, params) => (await as(user, sql, params)).rows[0];
const count = async (user, sql, params) => (await as(user, `select count(*)::int as n from (${sql}) q`, params)).rows[0].n;

let passed = 0;
const t = async (name, fn) => { await fn(); passed++; console.log('ok -', name); };

// --- fixtures ---------------------------------------------------------------

const famA = (await one(ids.ana, `select * from public.create_family('Breuer')`)).id;
const famB = (await one(ids.bob, `select * from public.create_family('Klein')`)).id;
async function invite(admin, fid, role, user) {
  const inv = await one(admin, `select * from public.create_invite($1, $2)`, [fid, role]);
  await as(user, `select public.accept_invite($1)`, [inv.code]);
}
await invite(ids.ana, famA, 'adult', ids.ben);
await invite(ids.ana, famA, 'child', ids.kid);
await invite(ids.bob, famB, 'adult', ids.bea);

const groupA = (await one(ids.ana, `select id from public.mls_groups where kind = 'family' and family_id = $1`, [famA])).id;

async function device(user, platform = 'ios', label = null) {
  return (await one(user,
    `insert into public.devices (platform, label, mls_signature_key) values ($1, $2, $3) returning id`,
    [platform, label, bytes(`sig-${user}-${platform}-${Math.random()}`)])).id;
}
async function post(user, group, epoch, kind, dev, body = 'ct') {
  return one(user,
    `select id::int as id, epoch::int as epoch from public.post_mls_message($1, $2, $3, $4, $5)`,
    [group, epoch, kind, bytes(body), dev]);
}
const epochOf = async (gid) =>
  (await db.query(`select epoch::int as e from public.mls_groups where id = $1`, [gid])).rows[0].e;

const dev = {
  ana: await device(ids.ana, 'ios', 'iPhone'),
  ben: await device(ids.ben, 'android'),
  benWeb: await device(ids.ben, 'web'),
  kid: await device(ids.kid, 'ios'),
  eve: await device(ids.eve, 'ios'),
  bob: await device(ids.bob, 'ios'),
  bea: await device(ids.bea, 'android'),
};

// --- groups -----------------------------------------------------------------

await t('family group created by trigger and kept in step with family_members', async () => {
  const r = await as(ids.ben, `select user_id from public.group_members where group_id = $1 order by user_id`, [groupA]);
  assert.deepEqual(r.rows.map((x) => x.user_id), [ids.ana, ids.ben, ids.kid]);
  assert.equal(await count(ids.eve, `select * from public.mls_groups`), 0);
  assert.equal(await count(ids.eve, `select * from public.group_members`), 0);
});

await t('nobody writes groups or audiences directly', async () => {
  await fails(as(ids.eve, `insert into public.group_members (group_id, user_id) values ($1, $2)`, [groupA, ids.eve]));
  await fails(as(ids.ana, `insert into public.mls_groups (kind, family_id) values ('family', $1)`, [famB]));
  const r = await as(ids.ana, `update public.mls_groups set epoch = 99 where id = $1 returning id`, [groupA]);
  assert.equal(r.rows.length, 0);
});

// --- devices and identity ---------------------------------------------------

await t('devices: owner registers own only; relatives see them, strangers do not', async () => {
  await fails(as(ids.ben, `insert into public.devices (user_id, platform, mls_signature_key) values ($1, 'ios', $2)`, [ids.ana, bytes('x')]));
  await fails(as(ids.ben, `insert into public.devices (platform, mls_signature_key) values ('desktop', $1)`, [bytes('x')]));
  assert.equal(await count(ids.kid, `select * from public.devices where user_id = $1`, [ids.ana]), 1);
  assert.equal(await count(ids.eve, `select * from public.devices where user_id <> $1`, [ids.eve]), 0);
  assert.equal(await count(ids.bob, `select * from public.devices where user_id = $1`, [ids.ana]), 0);
});

await t('devices: only the owner renames or revokes; revoked stays revoked; keys immutable', async () => {
  const old = await device(ids.ana, 'ios', 'old phone');
  assert.equal((await as(ids.ben, `update public.devices set label = 'x' where id = $1 returning id`, [old])).rows.length, 0);
  await as(ids.ana, `update public.devices set label = 'Old iPhone' where id = $1`, [old]);
  await fails(as(ids.ana, `update public.devices set mls_signature_key = $2 where id = $1`, [old, bytes('evil')]));
  await fails(as(ids.ana, `update public.devices set user_id = $2 where id = $1`, [old, ids.ben]));
  await as(ids.ana, `update public.devices set revoked_at = now() where id = $1`, [old]);
  await fails(as(ids.ana, `update public.devices set revoked_at = null where id = $1`, [old]), /revoked/);
  await fails(post(ids.ana, groupA, await epochOf(groupA), 'application', old), /revoked/);
  assert.equal((await as(ids.ana, `delete from public.devices where id = $1 returning id`, [old])).rows.length, 0);
});

await t('device list: newer versions only (rollback rejected); readable by relatives', async () => {
  await as(ids.ana, `select public.publish_device_list(1, $1)`, [bytes('list v1')]);
  await as(ids.ana, `select public.publish_device_list(2, $1)`, [bytes('list v2')]);
  await fails(as(ids.ana, `select public.publish_device_list(2, $1)`, [bytes('again')]), /version_rollback/, 'PT409');
  await fails(as(ids.ana, `select public.publish_device_list(1, $1)`, [bytes('old')]), /version_rollback/, 'PT409');
  await fails(as(ids.ana, `insert into public.device_lists (user_id, version, signed_list) values ($1, 9, $2)`, [ids.ana, bytes('x')]));
  assert.equal((await as(ids.ana, `update public.device_lists set version = 1 returning user_id`)).rows.length, 0);
  const r = await one(ids.ben, `select version::int as v, signed_list from public.device_lists where user_id = $1`, [ids.ana]);
  assert.equal(r.v, 2);
  assert.equal(text(r.signed_list), 'list v2');
  assert.equal(await count(ids.eve, `select * from public.device_lists`), 0);
});

// --- key packages -----------------------------------------------------------

await t('key packages: claim is one-time, last resort is kept', async () => {
  for (const [kp, lr] of [['kp1', false], ['kp2', false], ['last', true]])
    await as(ids.ben, `insert into public.key_packages (device_id, key_package, last_resort) values ($1, $2, $3)`, [dev.ben, bytes(kp), lr]);
  await fails(as(ids.ben, `insert into public.key_packages (device_id, key_package, last_resort) values ($1, $2, true)`, [dev.ben, bytes('2nd last')]));
  await fails(as(ids.ana, `insert into public.key_packages (device_id, key_package) values ($1, $2)`, [dev.ben, bytes('forged')]));
  assert.equal(await count(ids.ana, `select * from public.key_packages where device_id = $1`, [dev.ben]), 0);
  const claim = async () => text((await one(ids.ana, `select public.claim_key_package($1, $2) as kp`, [dev.ben, groupA])).kp);
  assert.deepEqual([await claim(), await claim(), await claim(), await claim()], ['kp1', 'kp2', 'last', 'last']);
  assert.equal(await count(ids.ben, `select * from public.key_packages where device_id = $1`, [dev.ben]), 1);
});

await t('key packages: refused outside the group audience', async () => {
  await as(ids.eve, `insert into public.key_packages (device_id, key_package) values ($1, $2)`, [dev.eve, bytes('eve kp')]);
  await fails(as(ids.eve, `select public.claim_key_package($1, $2)`, [dev.ben, groupA]), /not a member/);
  await fails(as(ids.ana, `select public.claim_key_package($1, $2)`, [dev.eve, groupA]), /not in this group/);
  assert.equal(await count(ids.eve, `select * from public.key_packages`), 1);
});

const direct = await one(ids.ana, `select * from public.create_chat($1, true)`, [[ids.ben]]);

await t('key packages: web devices cannot be added to chats, only to feeds', async () => {
  await as(ids.ben, `insert into public.key_packages (device_id, key_package) values ($1, $2), ($1, $3)`, [dev.benWeb, bytes('web1'), bytes('web2')]);
  await fails(as(ids.ana, `select public.claim_key_package($1, $2)`, [dev.benWeb, direct.group_id]), /phones only/);
  const r = await one(ids.ana, `select public.claim_key_package($1, $2) as kp`, [dev.benWeb, groupA]);
  assert.equal(text(r.kp), 'web1');
  await fails(as(ids.ana, `insert into public.mls_welcomes (recipient_device, group_id, welcome) values ($1, $2, $3)`, [dev.benWeb, direct.group_id, bytes('w')]));
  await fails(post(ids.ben, direct.group_id, 0, 'application', dev.benWeb), /phones only/);
});

// --- MLS messages -----------------------------------------------------------

await t('commit compare-and-set: one commit per epoch, the loser gets epoch_conflict', async () => {
  assert.equal(await epochOf(groupA), 0);
  const first = await post(ids.ana, groupA, 0, 'commit', dev.ana);
  assert.equal(first.epoch, 1);
  await fails(post(ids.ben, groupA, 0, 'commit', dev.ben), /epoch_conflict/, 'PT409');
  assert.equal(await epochOf(groupA), 1);
  const second = await post(ids.ben, groupA, 1, 'commit', dev.ben);
  assert.equal(second.epoch, 2);
  assert.ok(second.id > first.id);
});

await t('application and proposal messages must use the current epoch', async () => {
  await fails(post(ids.ana, groupA, 1, 'application', dev.ana), /epoch_conflict/, 'PT409');
  await fails(post(ids.ana, groupA, 3, 'proposal', dev.ana), /epoch_conflict/, 'PT409');
  const r = await post(ids.ana, groupA, 2, 'application', dev.ana, 'hello family');
  assert.equal(r.epoch, 2);
  assert.equal(await epochOf(groupA), 2);
  await fails(post(ids.ana, groupA, 2, 'banter', dev.ana), /kind/);
});

await t('posting: members only, from their own active device; no direct inserts', async () => {
  await fails(post(ids.eve, groupA, 2, 'application', dev.eve), /not a member/);
  await fails(post(ids.ben, groupA, 2, 'application', dev.ana), /not yours/);
  await fails(as(ids.ana, `insert into public.mls_messages (group_id, epoch, kind, sender_device, ciphertext) values ($1, 2, 'application', $2, $3)`, [groupA, dev.ana, bytes('x')]));
  assert.equal(await count(ids.eve, `select * from public.mls_messages`), 0);
  const r = await one(ids.kid, `select sender_user, ciphertext from public.mls_messages where kind = 'application'`);
  assert.equal(r.sender_user, ids.ana);
  assert.equal(text(r.ciphertext), 'hello family');
});

const lateInv = await one(ids.ana, `select * from public.create_invite($1, 'adult')`, [famA]);
await as(ids.lou, `select public.accept_invite($1)`, [lateInv.code]);
dev.lou = await device(ids.lou, 'ios');

await t('a member added later sees only messages from the day they join', async () => {
  assert.equal(await count(ids.lou, `select * from public.mls_messages where group_id = $1`, [groupA]), 0);
  await post(ids.ana, groupA, 2, 'commit', dev.ana, 'add lou');
  await post(ids.ben, groupA, 3, 'application', dev.ben, 'welcome lou');
  const seen = await as(ids.lou, `select ciphertext from public.mls_messages where group_id = $1 order by id`, [groupA]);
  assert.deepEqual(seen.rows.map((r) => text(r.ciphertext)), ['add lou', 'welcome lou']);
  assert.equal(await count(ids.ben, `select * from public.mls_messages where group_id = $1`, [groupA]), 5);
});

await t('welcomes: sent by members to audience devices, visible only to the recipient', async () => {
  await as(ids.ana, `insert into public.mls_welcomes (recipient_device, group_id, welcome) values ($1, $2, $3)`, [dev.lou, groupA, bytes('welcome')]);
  await fails(as(ids.ana, `insert into public.mls_welcomes (recipient_device, group_id, welcome) values ($1, $2, $3)`, [dev.eve, groupA, bytes('w')]));
  await fails(as(ids.eve, `insert into public.mls_welcomes (recipient_device, group_id, welcome) values ($1, $2, $3)`, [dev.lou, groupA, bytes('w')]));
  assert.equal(await count(ids.lou, `select * from public.mls_welcomes`), 1);
  assert.equal(await count(ids.ana, `select * from public.mls_welcomes`), 0);
  assert.equal(await count(ids.ben, `select * from public.mls_welcomes`), 0);
  assert.equal((await as(ids.ben, `delete from public.mls_welcomes returning id`)).rows.length, 0);
  assert.equal((await as(ids.lou, `delete from public.mls_welcomes returning id`)).rows.length, 1);
});

await t('feed deletion: sender or family admin removes application messages; commits stay', async () => {
  const e = await epochOf(groupA);
  const kidPost = await post(ids.kid, groupA, e, 'application', dev.kid, 'kid post');
  const benPost = await post(ids.ben, groupA, e, 'application', dev.ben, 'ben post');
  assert.equal((await as(ids.kid, `delete from public.mls_messages where id = $1 returning id`, [benPost.id])).rows.length, 0);
  assert.equal((await as(ids.lou, `delete from public.mls_messages where id = $1 returning id`, [kidPost.id])).rows.length, 0);
  assert.equal((await as(ids.ben, `delete from public.mls_messages where id = $1 returning id`, [benPost.id])).rows.length, 1);
  assert.equal((await as(ids.ana, `delete from public.mls_messages where id = $1 returning id`, [kidPost.id])).rows.length, 1);
  assert.equal((await as(ids.ana, `delete from public.mls_messages where kind = 'commit' returning id`)).rows.length, 0);
  assert.equal((await as(ids.ben, `delete from public.mls_messages where kind = 'commit' and sender_user = $1 returning id`, [ids.ben])).rows.length, 0);
});

// --- chats ------------------------------------------------------------------

await t('direct chat: unique per pair, members only, no titles on the server', async () => {
  const again = await one(ids.ben, `select * from public.create_chat($1, true)`, [[ids.ana]]);
  assert.equal(again.chat_id, direct.chat_id);
  assert.equal(again.group_id, direct.group_id);
  assert.equal(await count(ids.kid, `select * from public.chats`), 0);
  assert.equal(await count(ids.ben, `select * from public.chat_members where chat_id = $1`, [direct.chat_id]), 2);
  await fails(as(ids.ana, `select * from public.create_chat($1, true)`, [[ids.ben, ids.kid]]), /exactly two/);
  await fails(as(ids.ana, `select public.add_chat_member($1, $2)`, [direct.chat_id, ids.kid]), /exactly two/);
  const cols = await db.query(`select column_name from information_schema.columns where table_schema = 'public' and table_name = 'chats'`);
  assert.ok(!cols.rows.some((c) => /title|name/.test(c.column_name)));
});

await t('chats: only with people who share a family or joint event', async () => {
  await fails(as(ids.ana, `select * from public.create_chat($1, false)`, [[ids.ben, ids.eve]]), /share a family/);
  await fails(as(ids.ana, `select * from public.create_chat($1, true)`, [[ids.bob]]), /share a family/);
  await fails(as(ids.ana, `insert into public.chats (is_direct) values (false)`));
  const g = await one(ids.ana, `select * from public.create_chat($1, false)`, [[ids.ben, ids.kid]]);
  assert.equal(await count(ids.kid, `select * from public.group_members where group_id = $1`, [g.group_id]), 3);
  await fails(as(ids.ben, `select public.add_chat_member($1, $2)`, [g.chat_id, ids.eve]), /share a family/);
  await fails(as(ids.eve, `select public.add_chat_member($1, $2)`, [g.chat_id, ids.eve]), /not a member/);
  await as(ids.ben, `select public.add_chat_member($1, $2)`, [g.chat_id, ids.lou]);
  await as(ids.kid, `select public.leave_chat($1)`, [g.chat_id]);
  assert.equal(await count(ids.kid, `select * from public.chats where id = $1`, [g.chat_id]), 0);
  assert.equal(await count(ids.kid, `select * from public.group_members where group_id = $1`, [g.group_id]), 0);
  assert.equal(await count(ids.ana, `select * from public.group_members where group_id = $1`, [g.group_id]), 3);
});

// --- joint events -----------------------------------------------------------

let eventId, linkCode, feed, evChat;

await t('joint event: admin creates it with its own feed and chat groups', async () => {
  await fails(as(ids.ben, `select public.create_joint_event($1, 'Chasunah')`, [famA]), /admins/);
  await fails(as(ids.bob, `select public.create_joint_event($1, 'Chasunah')`, [famA]), /admins/);
  eventId = (await one(ids.ana, `select public.create_joint_event($1, 'Chasunah') as id`, [famA])).id;
  const groups = await as(ids.ana, `select id, kind from public.mls_groups where joint_event_id = $1 order by kind`, [eventId]);
  assert.deepEqual(groups.rows.map((r) => r.kind), ['event_chat', 'event_feed']);
  [evChat, feed] = groups.rows.map((r) => r.id);
  assert.equal(await count(ids.ben, `select * from public.joint_events where id = $1`, [eventId]), 1);
  assert.equal(await count(ids.bob, `select * from public.joint_events`), 0);
  await fails(as(ids.ana, `insert into public.joint_event_members (event_id, user_id) values ($1, $2)`, [eventId, ids.eve]));
});

await t('joint event: link code from a linked admin, accepted by the other family admin', async () => {
  await fails(as(ids.ben, `select public.create_joint_event_link($1)`, [eventId]), /admins/);
  await fails(as(ids.bob, `select public.create_joint_event_link($1)`, [eventId]), /admins/);
  linkCode = (await one(ids.ana, `select public.create_joint_event_link($1) as code`, [eventId])).code;
  assert.match(linkCode, /^[A-HJKMNP-Z2-9]{8}$/);
  assert.equal(await count(ids.ana, `select * from public.joint_event_links`), 1);
  assert.equal(await count(ids.ben, `select * from public.joint_event_links`), 0);
  await fails(as(ids.bea, `select public.accept_joint_event_link($1, $2)`, [linkCode, famB]), /admins/);
  await fails(as(ids.bob, `select public.accept_joint_event_link($1, $2)`, [linkCode, famA]), /admins/);
  await fails(as(ids.bob, `select public.accept_joint_event_link('NOPE2345', $1)`, [famB]), /invalid/);
  const r = await one(ids.bob, `select public.accept_joint_event_link($1, $2) as id`, [linkCode.toLowerCase(), famB]);
  assert.equal(r.id, eventId);
  await fails(as(ids.eve, `select * from public.create_family('Other')`).then(async () => {
    const other = (await one(ids.eve, `select id from public.families`)).id;
    return as(ids.eve, `select public.accept_joint_event_link($1, $2)`, [linkCode, other]);
  }), /invalid/);
  assert.equal(await count(ids.bea, `select * from public.joint_event_families where event_id = $1`, [eventId]), 2);
});

await t('joint event: members of either family add themselves; outsiders cannot', async () => {
  await as(ids.ben, `select public.join_joint_event($1)`, [eventId]);
  await as(ids.bea, `select public.join_joint_event($1)`, [eventId]);
  await as(ids.kid, `select public.join_joint_event($1)`, [eventId]);
  await fails(as(ids.eve, `select public.join_joint_event($1)`, [eventId]), /linked family/);
  assert.equal(await count(ids.eve, `select * from public.joint_events`), 0);
  assert.equal(await count(ids.bea, `select * from public.group_members where group_id = $1`, [feed]), 4);
  assert.equal(await count(ids.bea, `select * from public.group_members where group_id = $1`, [evChat]), 4);
  assert.equal(await count(ids.bob, `select * from public.mls_groups where id = $1`, [feed]), 0);
  // People from the other family now see each other's names and devices.
  assert.equal(await count(ids.bea, `select * from public.profiles where id = $1`, [ids.ben]), 1);
  assert.equal(await count(ids.bea, `select * from public.devices where user_id = $1`, [ids.ben]), 2);
  assert.equal(await count(ids.bob, `select * from public.profiles where id = $1`, [ids.ben]), 0);
});

await t('joint event: chat allowed across families through the shared event', async () => {
  const c = await one(ids.ben, `select * from public.create_chat($1, true)`, [[ids.bea]]);
  assert.ok(c.group_id);
  await as(ids.bea, `insert into public.key_packages (device_id, key_package) values ($1, $2)`, [dev.bea, bytes('bea kp')]);
  assert.equal(text((await one(ids.ben, `select public.claim_key_package($1, $2) as kp`, [dev.bea, c.group_id])).kp), 'bea kp');
  await fails(as(ids.ben, `select * from public.create_chat($1, true)`, [[ids.bob]]), /share a family/);
});

await t('joint schedule: adult members edit; members and linked families read', async () => {
  const sql = `insert into public.joint_event_schedule (event_id, title, starts_at, location) values ($1, $2, now() + interval '30 days', 'Hall') returning id`;
  const item = (await one(ids.bea, sql, [eventId, 'Chuppah'])).id;
  await fails(as(ids.kid, sql, [eventId, 'Kid item']));
  await fails(as(ids.bob, sql, [eventId, 'Not a member yet']));
  await fails(as(ids.eve, sql, [eventId, 'Stranger']));
  assert.equal(await count(ids.bob, `select * from public.joint_event_schedule`), 1);
  assert.equal(await count(ids.kid, `select * from public.joint_event_schedule`), 1);
  assert.equal(await count(ids.eve, `select * from public.joint_event_schedule`), 0);
  assert.equal((await as(ids.kid, `update public.joint_event_schedule set title = 'x' where id = $1 returning id`, [item])).rows.length, 0);
  assert.equal((await as(ids.ben, `update public.joint_event_schedule set title = 'Chuppah (outside)' where id = $1 returning id`, [item])).rows.length, 1);
});

await t('joint event: linked admins remove people; members leave', async () => {
  await fails(as(ids.ben, `select public.remove_joint_event_member($1, $2)`, [eventId, ids.kid]), /admins/);
  await as(ids.bob, `select public.remove_joint_event_member($1, $2)`, [eventId, ids.kid]);
  assert.equal(await count(ids.ana, `select * from public.group_members where group_id = $1 and user_id = $2`, [feed, ids.kid]), 0);
  await as(ids.kid, `select public.join_joint_event($1)`, [eventId]);
  await as(ids.kid, `select public.leave_joint_event($1)`, [eventId]);
  assert.equal(await count(ids.ana, `select * from public.joint_event_members where event_id = $1`, [eventId]), 3);
});

await t('joint event: archive blocks new members, schedule edits and application messages', async () => {
  const e = await epochOf(feed);
  await post(ids.bea, feed, e, 'application', dev.bea, 'mazel tov');
  await fails(as(ids.ben, `select public.archive_joint_event($1)`, [eventId]), /admins/);
  await as(ids.bob, `select public.archive_joint_event($1)`, [eventId]);
  await fails(as(ids.lou, `select public.join_joint_event($1)`, [eventId]), /event_archived/);
  await fails(as(ids.bea, `insert into public.joint_event_schedule (event_id, title, starts_at) values ($1, 'Sheva brachos', now())`, [eventId]));
  assert.equal((await as(ids.bea, `update public.joint_event_schedule set title = 'x' returning id`)).rows.length, 0);
  await fails(post(ids.bea, feed, e, 'application', dev.bea, 'too late'), /event_archived/);
  await fails(as(ids.ana, `select public.create_joint_event_link($1)`, [eventId]), /event_archived/);
  assert.equal(await count(ids.ben, `select * from public.mls_messages where group_id = $1`, [feed]), 1);
  assert.equal(await count(ids.bea, `select * from public.joint_event_schedule`), 1);
  // The families stay separate, and an archived event no longer counts for new chats.
  await fails(as(ids.bea, `select * from public.create_chat($1, false)`, [[ids.ana]]), /share a family/);
});

// --- good-terms tracker -----------------------------------------------------

const termsSql = `insert into public.terms_entries (family_id, audience, group_id, ciphertext) values ($1, $2, $3, $4) returning id`;
let circle, pair;

await t('tracker: off by default, only admins switch it on', async () => {
  assert.equal(await count(ids.ben, `select * from public.family_settings where terms_tracker_enabled`), 0);
  await fails(as(ids.ben, termsSql, [famA, 'self', null, bytes('x')]));
  await fails(as(ids.ben, `select public.set_terms_tracker($1, true)`, [famA]), /admins/);
  await fails(as(ids.bob, `select public.set_terms_tracker($1, true)`, [famA]), /admins/);
  await fails(as(ids.ana, `insert into public.family_settings (family_id, terms_tracker_enabled) values ($1, true)`, [famA]));
  await as(ids.ana, `select public.set_terms_tracker($1, true)`, [famA]);
  assert.equal((await one(ids.kid, `select terms_tracker_enabled as on from public.family_settings where family_id = $1`, [famA])).on, true);
  assert.equal(await count(ids.bob, `select * from public.family_settings`), 0);
});

await t('tracker: "only me" entries are invisible to everyone else', async () => {
  await as(ids.ben, termsSql, [famA, 'self', null, bytes('self note')]);
  await fails(as(ids.ben, termsSql, [famA, 'self', groupA, bytes('x')]));
  await fails(as(ids.eve, termsSql, [famA, 'self', null, bytes('x')]));
  await fails(as(ids.ben, `insert into public.terms_entries (author_id, family_id, audience, ciphertext) values ($1, $2, 'self', $3)`, [ids.ana, famA, bytes('x')]));
  assert.equal(await count(ids.ben, `select * from public.terms_entries`), 1);
  assert.equal(await count(ids.ana, `select * from public.terms_entries`), 0);
  const cols = await db.query(`select column_name from information_schema.columns where table_schema = 'public' and table_name = 'terms_entries'`);
  assert.ok(!cols.rows.some((c) => /subject|status|note|about/.test(c.column_name)));
});

await t('tracker: "whole family" entries use the family group and reach the family', async () => {
  await as(ids.ben, termsSql, [famA, 'family', groupA, bytes('family note')]);
  await fails(as(ids.ben, termsSql, [famA, 'family', direct.group_id, bytes('x')]));
  await fails(as(ids.ben, termsSql, [famA, 'family', null, bytes('x')]));
  assert.equal(await count(ids.kid, `select * from public.terms_entries where audience = 'family'`), 1);
  assert.equal(await count(ids.bob, `select * from public.terms_entries`), 0);
});

await t('tracker: "good terms" circle entries reach only circle members', async () => {
  circle = (await one(ids.ben, `select public.create_circle_group($1) as id`, [famA])).id;
  assert.equal((await one(ids.ben, `select public.create_circle_group($1) as id`, [famA])).id, circle);
  await fails(as(ids.ben, `select public.set_circle_members($1, $2)`, [circle, [ids.kid, ids.eve]]), /belong to the family/);
  await fails(as(ids.ana, `select public.set_circle_members($1, $2)`, [circle, [ids.ana]]), /not your circle/);
  await as(ids.ben, `select public.set_circle_members($1, $2)`, [circle, [ids.kid, ids.lou]]);
  await as(ids.ben, `select public.set_circle_members($1, $2)`, [circle, [ids.kid]]);
  assert.equal(await count(ids.kid, `select * from public.group_members where group_id = $1`, [circle]), 2);
  await as(ids.ben, termsSql, [famA, 'circle', circle, bytes('circle note')]);
  await fails(as(ids.ana, termsSql, [famA, 'circle', circle, bytes('not my circle')]));
  assert.equal(await count(ids.kid, `select * from public.terms_entries where audience = 'circle'`), 1);
  assert.equal(await count(ids.ana, `select * from public.terms_entries where audience = 'circle'`), 0);
  assert.equal(await count(ids.lou, `select * from public.terms_entries where audience = 'circle'`), 0);
});

await t('tracker: "me and them" pair entries reach just the two', async () => {
  await fails(as(ids.ana, `select public.create_pair_group($1, $2)`, [famA, ids.eve]), /belong to the family/);
  pair = (await one(ids.ana, `select public.create_pair_group($1, $2) as id`, [famA, ids.ben])).id;
  assert.equal((await one(ids.ben, `select public.create_pair_group($1, $2) as id`, [famA, ids.ana])).id, pair);
  await as(ids.ana, termsSql, [famA, 'pair', pair, bytes('pair note')]);
  await fails(as(ids.kid, termsSql, [famA, 'pair', pair, bytes('x')]));
  assert.equal(await count(ids.ben, `select * from public.terms_entries where audience = 'pair'`), 1);
  assert.equal(await count(ids.kid, `select * from public.terms_entries where audience = 'pair'`), 0);
});

await t('tracker: only the author edits or deletes; switching off hides entries', async () => {
  assert.equal((await as(ids.kid, `update public.terms_entries set ciphertext = $1 returning id`, [bytes('x')])).rows.length, 0);
  assert.equal((await as(ids.kid, `delete from public.terms_entries returning id`)).rows.length, 0);
  await fails(as(ids.ben, `update public.terms_entries set audience = 'circle', group_id = $1 where audience = 'family'`, [pair]));
  assert.equal((await as(ids.ben, `update public.terms_entries set ciphertext = $1 where audience = 'family' returning id`, [bytes('v2')])).rows.length, 1);
  await as(ids.ana, `select public.set_terms_tracker($1, false)`, [famA]);
  assert.equal(await count(ids.ben, `select * from public.terms_entries`), 0);
  await fails(as(ids.ben, termsSql, [famA, 'self', null, bytes('x')]));
  await as(ids.ana, `select public.set_terms_tracker($1, true)`, [famA]);
  assert.equal(await count(ids.ben, `select * from public.terms_entries`), 4);
});

// --- backups and device approval ---------------------------------------------

await t('backups: owner only, newer versions only', async () => {
  await as(ids.ben, `select public.put_backup(1, $1)`, [bytes('b1')]);
  await as(ids.ben, `select public.put_backup(5, $1)`, [bytes('b5')]);
  await fails(as(ids.ben, `select public.put_backup(4, $1)`, [bytes('old')]), /version_rollback/, 'PT409');
  await fails(as(ids.ben, `select public.put_backup(5, $1)`, [bytes('same')]), /version_rollback/, 'PT409');
  await fails(as(ids.ben, `insert into public.backups (user_id, version, blob) values ($1, 9, $2)`, [ids.ben, bytes('x')]));
  assert.equal((await as(ids.ben, `update public.backups set version = 1 returning user_id`)).rows.length, 0);
  assert.equal(text((await one(ids.ben, `select blob from public.backups`)).blob), 'b5');
  assert.equal(await count(ids.ana, `select * from public.backups`), 0);
});

await t('link requests: same person only, short-lived, expired rows unreadable', async () => {
  const id = (await one(ids.ben, `insert into public.link_requests (new_device_public_key) values ($1) returning id`, [bytes('pk')])).id;
  await fails(as(ids.ben, `insert into public.link_requests (new_device_public_key, expires_at) values ($1, now() + interval '1 day')`, [bytes('pk')]));
  await fails(as(ids.ana, `insert into public.link_requests (user_id, new_device_public_key) values ($1, $2)`, [ids.ben, bytes('pk')]));
  assert.equal(await count(ids.ana, `select * from public.link_requests`), 0);
  assert.equal((await as(ids.ana, `update public.link_requests set response = $1 returning id`, [bytes('evil')])).rows.length, 0);
  assert.equal((await as(ids.ben, `update public.link_requests set response = $2 where id = $1 returning id`, [id, bytes('sealed keys')])).rows.length, 1);
  await fails(as(ids.ben, `update public.link_requests set expires_at = now() + interval '1 day' where id = $1`, [id]));
  await db.query(`insert into public.link_requests (user_id, new_device_public_key, created_at, expires_at) values ($1, $2, now() - interval '1 hour', now() - interval '50 minutes')`, [ids.ben, bytes('old')]);
  assert.equal(await count(ids.ben, `select * from public.link_requests`), 1);
  assert.equal((await as(ids.ben, `update public.link_requests set response = $1 where new_device_public_key = $2 returning id`, [bytes('x'), bytes('old')])).rows.length, 0);
});

// --- encrypted media ----------------------------------------------------------

await t('encrypted-media: group members upload and read; uploader deletes', async () => {
  const bucket = (await db.query(`select public from storage.buckets where id = 'encrypted-media'`)).rows[0];
  assert.equal(bucket.public, false);
  const ins = `insert into storage.objects (bucket_id, name) values ('encrypted-media', $1)`;
  await as(ids.ben, ins, [`${groupA}/abc.bin`]);
  await fails(as(ids.eve, ins, [`${groupA}/evil.bin`]));
  await fails(as(ids.ben, ins, [`not-a-uuid/x.bin`]));
  await fails(as(ids.bob, ins, [`${direct.group_id}/x.bin`]));
  await as(ids.ana, ins, [`${direct.group_id}/chat.bin`]);
  assert.equal(await count(ids.kid, `select * from storage.objects where bucket_id = 'encrypted-media'`), 1);
  assert.equal(await count(ids.eve, `select * from storage.objects`), 0);
  assert.equal(await count(ids.ben, `select * from storage.objects where bucket_id = 'encrypted-media'`), 2);
  assert.equal((await as(ids.kid, `delete from storage.objects where bucket_id = 'encrypted-media' returning id`)).rows.length, 0);
  assert.equal((await as(ids.ben, `delete from storage.objects where name = $1 returning id`, [`${groupA}/abc.bin`])).rows.length, 1);
});

// --- leaving, deleting, grants ------------------------------------------------

await t('leaving a family removes its groups, circles, pairs and own tracker entries', async () => {
  await as(ids.ben, `delete from public.family_members where family_id = $1 and user_id = $2`, [famA, ids.ben]);
  assert.equal(await count(ids.ben, `select * from public.mls_groups where family_id = $1`, [famA]), 0);
  assert.equal(await count(ids.ben, `select * from public.terms_entries`), 0);
  assert.equal(await count(ids.ana, `select * from public.mls_groups where id in ($1, $2)`, [circle, pair]), 0);
  assert.equal(await count(ids.ana, `select * from public.terms_entries`), 0);
  await fails(post(ids.ben, groupA, await epochOf(groupA), 'application', dev.ben), /not a member/);
  // Still in the direct chat with ana: chats are separate from families.
  assert.equal(await count(ids.ben, `select * from public.chats where id = $1`, [direct.chat_id]), 1);
});

await t('deleting a family removes its group and messages', async () => {
  const fid = (await one(ids.eve, `select id from public.families`)).id;
  const gid = (await one(ids.eve, `select id from public.mls_groups where family_id = $1`, [fid])).id;
  await post(ids.eve, gid, 0, 'application', dev.eve);
  await as(ids.eve, `delete from public.families where id = $1`, [fid]);
  assert.equal((await db.query(`select count(*)::int as n from public.mls_groups where id = $1`, [gid])).rows[0].n, 0);
  assert.equal((await db.query(`select count(*)::int as n from public.mls_messages where group_id = $1`, [gid])).rows[0].n, 0);
});

await t('every new function pins search_path; definer functions are closed to anon', async () => {
  const fns = await db.query(`
    select p.proname, p.prosecdef, p.proconfig,
           has_function_privilege('anon', p.oid, 'execute') as anon_exec
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')`);
  for (const f of fns.rows) {
    assert.ok((f.proconfig ?? []).some((c) => c.startsWith('search_path=')), `${f.proname} pins search_path`);
    if (f.prosecdef) assert.equal(f.anon_exec, false, `${f.proname} not executable by anon`);
  }
  await db.exec(`set role anon`);
  try {
    await fails(db.query(`select public.create_chat('{}'::uuid[], false)`), /permission denied/);
    await fails(db.query(`select * from public.mls_messages`), /permission denied/);
  } finally { await db.exec(`reset role`); }
});

await t('realtime publishes MLS messages and welcomes', async () => {
  const r = await db.query(`select tablename from pg_publication_tables where pubname = 'supabase_realtime' order by tablename`);
  const names = r.rows.map((x) => x.tablename);
  for (const n of ['mls_messages', 'mls_welcomes', 'posts', 'events']) assert.ok(names.includes(n), n);
});

await t('follow-up: family admin can delete encrypted photos in the family folder; others cannot', async () => {
  const ins = `insert into storage.objects (bucket_id, name) values ('encrypted-media', $1)`;
  await as(ids.kid, ins, [`${groupA}/admin-delete-test`]);
  const del = `delete from storage.objects where bucket_id = 'encrypted-media' and name = $1 returning id`;
  assert.equal((await as(ids.ben, del, [`${groupA}/admin-delete-test`])).rows.length, 0);
  assert.equal((await as(ids.bob, del, [`${groupA}/admin-delete-test`])).rows.length, 0);
  assert.equal((await as(ids.ana, del, [`${groupA}/admin-delete-test`])).rows.length, 1);
});

await t('follow-up: group membership changes are published to realtime', async () => {
  const r = await db.query(`select tablename from pg_publication_tables where pubname = 'supabase_realtime'`);
  assert.ok(r.rows.map((x) => x.tablename).includes('group_members'));
});

await t('follow-up: linked family admins moderate the event feed; others cannot', async () => {
  const feed = (await one(ids.ana, `select id from public.mls_groups where joint_event_id = $1 and kind = 'event_feed'`, [eventId])).id;
  assert.equal((await one(ids.ana, `select public.is_group_family_admin($1) as ok`, [feed])).ok, true);
  assert.equal((await one(ids.bob, `select public.is_group_family_admin($1) as ok`, [feed])).ok, true);
  assert.equal((await one(ids.kid, `select public.is_group_family_admin($1) as ok`, [feed])).ok, false);
  assert.equal((await one(ids.eve, `select public.is_group_family_admin($1) as ok`, [feed])).ok, false);
});

await t('follow-up: people sharing a joint event see the linked families names only', async () => {
  const names = (await as(ids.bea, `select name from public.families order by name`)).rows.map((r) => r.name);
  assert.ok(names.includes('Breuer') && names.includes('Klein'), names.join(','));
  assert.equal((await as(ids.eve, `select name from public.families where id = $1`, [famA])).rows.length, 0);
  assert.equal((await as(ids.bea, `select * from public.family_members where family_id = $1`, [famA])).rows.length, 0);
});

await t('follow-up: chats and joint-event tables are published to realtime', async () => {
  const r = await db.query(`select tablename from pg_publication_tables where pubname = 'supabase_realtime'`);
  const names = r.rows.map((x) => x.tablename);
  for (const n of ['chats', 'chat_members', 'joint_events', 'joint_event_members', 'joint_event_schedule']) assert.ok(names.includes(n), n);
});

console.log(`\n${passed} passed`);
