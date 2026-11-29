// Runs the migrations in PGlite (in-process Postgres) with minimal stubs of
// Supabase's auth/storage schemas, then checks the security rules.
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
const GRANTS = `
grant select, insert, update, delete on all tables in schema public to authenticated;
grant select, insert, update, delete on storage.objects to authenticated;
`;

const db = await PGlite.create({ extensions: { pgcrypto } });
await db.exec(STUBS);
for (const f of readdirSync(migDir).sort()) await db.exec(readFileSync(join(migDir, f), 'utf8'));
await db.exec(GRANTS);

const ids = {
  ana: '00000000-0000-0000-0000-00000000000a',
  ben: '00000000-0000-0000-0000-00000000000b',
  kid: '00000000-0000-0000-0000-00000000000c',
  eve: '00000000-0000-0000-0000-00000000000e',
};
for (const [n, id] of Object.entries(ids))
  await db.query(`insert into auth.users (id, email) values ($1, $2)`, [id, `${n}@example.com`]);

async function as(user, sql, params = []) {
  await db.exec(`reset role`);
  await db.query(`select set_config('request.jwt.claim.sub', $1, false)`, [user]);
  await db.exec(`set role authenticated`);
  try { return await db.query(sql, params); } finally { await db.exec(`reset role`); }
}
async function fails(p, msg) {
  await assert.rejects(p, undefined, msg);
}

let passed = 0;
const t = async (name, fn) => { await fn(); passed++; console.log('ok -', name); };

const profiles = await db.query(`select display_name from public.profiles order by display_name`);
await t('profile created for each new user', () =>
  assert.deepEqual(profiles.rows.map((r) => r.display_name), ['ana', 'ben', 'eve', 'kid']));

const fam = (await as(ids.ana, `select * from public.create_family('Breuer')`)).rows[0];
await t('creator is admin', async () => {
  const r = await as(ids.ana, `select role from public.family_members where family_id = $1`, [fam.id]);
  assert.equal(r.rows[0].role, 'admin');
});

await t('outsider cannot see the family', async () => {
  const r = await as(ids.eve, `select * from public.families`);
  assert.equal(r.rows.length, 0);
});

await t('non-admin cannot create invites', () =>
  fails(as(ids.ben, `select public.create_invite($1, 'adult')`, [fam.id])));

const adultInv = (await as(ids.ana, `select * from public.create_invite($1, 'adult')`, [fam.id])).rows[0];
const kidInv = (await as(ids.ana, `select * from public.create_invite($1, 'child')`, [fam.id])).rows[0];
await t('invite code is 8 unambiguous chars', () => assert.match(adultInv.code, /^[A-HJKMNP-Z2-9]{8}$/));

await t('join with invite (case-insensitive)', async () => {
  const r = await as(ids.ben, `select public.accept_invite($1) as fid`, [adultInv.code.toLowerCase()]);
  assert.equal(r.rows[0].fid, fam.id);
  await as(ids.kid, `select public.accept_invite($1)`, [kidInv.code]);
  const m = await as(ids.ben, `select count(*)::int as n from public.family_members where family_id = $1`, [fam.id]);
  assert.equal(m.rows[0].n, 3);
});

await t('bad invite code rejected', () => fails(as(ids.eve, `select public.accept_invite('NOPE1234')`)));

await t('cannot insert yourself into a family directly', () =>
  fails(as(ids.eve, `insert into public.family_members (family_id, user_id, role) values ($1, $2, 'admin')`, [fam.id, ids.eve])));

await t('member can post; outsider cannot', async () => {
  await as(ids.ben, `insert into public.posts (family_id, body) values ($1, 'Mazel tov!')`, [fam.id]);
  await fails(as(ids.eve, `insert into public.posts (family_id, body) values ($1, 'hi')`, [fam.id]));
  const r = await as(ids.eve, `select * from public.posts`);
  assert.equal(r.rows.length, 0);
});

await t('cannot post as someone else', () =>
  fails(as(ids.ben, `insert into public.posts (family_id, author_id, body) values ($1, $2, 'x')`, [fam.id, ids.ana])));

await t('child can read posts but not create events', async () => {
  const r = await as(ids.kid, `select * from public.posts`);
  assert.equal(r.rows.length, 1);
  await fails(as(ids.kid, `insert into public.events (family_id, title, starts_at) values ($1, 'Party', now())`, [fam.id]));
});

await t('adult creates event; members see it', async () => {
  await as(ids.ben, `insert into public.events (family_id, title, starts_at, all_day) values ($1, 'Chanukah party', now() + interval '7 days', true)`, [fam.id]);
  const r = await as(ids.kid, `select title from public.events`);
  assert.equal(r.rows[0].title, 'Chanukah party');
});

await t('relatives see each other profiles, outsiders do not', async () => {
  const r = await as(ids.kid, `select count(*)::int as n from public.profiles`);
  assert.equal(r.rows[0].n, 3);
  const e = await as(ids.eve, `select count(*)::int as n from public.profiles`);
  assert.equal(e.rows[0].n, 1);
});

await t('admin can delete others posts; non-author non-admin cannot', async () => {
  const r1 = await as(ids.kid, `delete from public.posts returning id`);
  assert.equal(r1.rows.length, 0);
  const r2 = await as(ids.ana, `delete from public.posts returning id`);
  assert.equal(r2.rows.length, 1);
});

await t('storage: members upload to their family folder only', async () => {
  await as(ids.ben, `insert into storage.objects (bucket_id, name) values ('family-media', $1)`, [`${fam.id}/posts/a.jpg`]);
  await fails(as(ids.eve, `insert into storage.objects (bucket_id, name) values ('family-media', $1)`, [`${fam.id}/posts/b.jpg`]));
  await fails(as(ids.ben, `insert into storage.objects (bucket_id, name) values ('family-media', 'not-a-uuid/x.jpg')`));
  const r = await as(ids.eve, `select * from storage.objects`);
  assert.equal(r.rows.length, 0);
});

await t('only admins can see invites', async () => {
  assert.equal((await as(ids.ben, `select * from public.invites`)).rows.length, 0);
  assert.equal((await as(ids.ana, `select * from public.invites`)).rows.length, 2);
});

console.log(`\n${passed} passed`);
