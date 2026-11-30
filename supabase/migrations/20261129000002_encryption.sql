-- End-to-end encryption, chats, joint events and the good-terms tracker:
-- build step 2 of docs/ENCRYPTION.md (database and server rules).
--
-- The server is only the post office. It stores and orders ciphertext it
-- cannot read. What it can see is the metadata listed in docs/ENCRYPTION.md:
-- who is in which family, chat, joint event and MLS group; which devices
-- each person has (platform, label, public signature key); when messages,
-- welcomes and tracker entries are written, their size and their sender.
-- It never sees message contents, feed posts, photos, chat names, tracker
-- subjects, statuses or notes.
--
-- Authorization source of truth for every MLS group is public.group_members,
-- kept in step with family_members / chat_members / joint_event_members by
-- triggers (circle and pair groups are managed by their owner through RPCs).
--
-- Conventions (as in the earlier migrations): every table has row-level
-- security; writes that need checks go through security-definer RPCs with a
-- fixed search_path; RPCs and policy helpers are executable by signed-in
-- users only.
--
-- The plaintext feed (public.posts, its policies and the family-media
-- bucket) stays for now because the apps still use it. Build step 4
-- (encrypted feed and photos) will drop it.

-- ---------------------------------------------------------------------------
-- Devices and identity
-- ---------------------------------------------------------------------------

create table public.devices (
  id                uuid primary key default gen_random_uuid(),
  user_id           uuid not null default auth.uid() references auth.users (id) on delete cascade,
  platform          text not null check (platform in ('ios', 'android', 'web')),
  label             text check (label is null or char_length(label) <= 80),
  mls_signature_key bytea not null check (octet_length(mls_signature_key) between 1 and 1024),
  created_at        timestamptz not null default now(),
  revoked_at        timestamptz
);
create index devices_user_idx on public.devices (user_id);

-- The identity key's signed list of this person's devices. Clients trust a
-- device only if it appears in the latest list they have verified.
create table public.device_lists (
  user_id     uuid primary key references auth.users (id) on delete cascade,
  version     bigint not null check (version > 0),
  signed_list bytea not null check (octet_length(signed_list) between 1 and 65536),
  updated_at  timestamptz not null default now()
);

-- One-time MLS key packages (plus at most one last-resort package per device).
create table public.key_packages (
  id          uuid primary key default gen_random_uuid(),
  device_id   uuid not null references public.devices (id) on delete cascade,
  key_package bytea not null check (octet_length(key_package) between 1 and 16384),
  last_resort boolean not null default false,
  created_at  timestamptz not null default now()
);
create index key_packages_device_idx on public.key_packages (device_id, last_resort, created_at);
create unique index key_packages_one_last_resort on public.key_packages (device_id) where last_resort;

-- Encrypted history backup (encrypted with the backup key on the device).
create table public.backups (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  version    bigint not null check (version > 0),
  blob       bytea not null,
  updated_at timestamptz not null default now()
);

-- Rendezvous for approving a new device: the new device posts its public
-- key, an existing device of the same person posts the encrypted response.
create table public.link_requests (
  id                    uuid primary key default gen_random_uuid(),
  user_id               uuid not null default auth.uid() references auth.users (id) on delete cascade,
  new_device_public_key bytea not null check (octet_length(new_device_public_key) between 1 and 1024),
  response              bytea check (response is null or octet_length(response) <= 65536),
  created_at            timestamptz not null default now(),
  expires_at            timestamptz not null default now() + interval '10 minutes'
);
create index link_requests_user_idx on public.link_requests (user_id);

-- ---------------------------------------------------------------------------
-- Chats (phones only; no titles on the server, they live inside the MLS group)
-- ---------------------------------------------------------------------------

create table public.chats (
  id         uuid primary key default gen_random_uuid(),
  is_direct  boolean not null default false,
  direct_key text unique,
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  check (is_direct = (direct_key is not null))
);

create table public.chat_members (
  chat_id  uuid not null references public.chats (id) on delete cascade,
  user_id  uuid not null references auth.users (id) on delete cascade,
  added_at timestamptz not null default now(),
  primary key (chat_id, user_id)
);
create index chat_members_user_idx on public.chat_members (user_id);

-- ---------------------------------------------------------------------------
-- Joint events (e.g. a wedding). Title and schedule are server-readable,
-- like the calendar; the combined feed and chat are MLS groups.
-- ---------------------------------------------------------------------------

create table public.joint_events (
  id                uuid primary key default gen_random_uuid(),
  title             text not null check (char_length(title) between 1 and 200),
  status            text not null default 'active' check (status in ('active', 'archived')),
  created_by_family uuid references public.families (id) on delete set null,
  created_by        uuid default auth.uid() references auth.users (id) on delete set null,
  created_at        timestamptz not null default now()
);

create table public.joint_event_families (
  event_id  uuid not null references public.joint_events (id) on delete cascade,
  family_id uuid not null references public.families (id) on delete cascade,
  linked_by uuid references auth.users (id) on delete set null,
  linked_at timestamptz not null default now(),
  primary key (event_id, family_id)
);
create index joint_event_families_family_idx on public.joint_event_families (family_id);

create table public.joint_event_members (
  event_id uuid not null references public.joint_events (id) on delete cascade,
  user_id  uuid not null references auth.users (id) on delete cascade,
  added_at timestamptz not null default now(),
  primary key (event_id, user_id)
);
create index joint_event_members_user_idx on public.joint_event_members (user_id);

create table public.joint_event_schedule (
  id         uuid primary key default gen_random_uuid(),
  event_id   uuid not null references public.joint_events (id) on delete cascade,
  title      text not null check (char_length(title) between 1 and 200),
  starts_at  timestamptz not null,
  ends_at    timestamptz,
  location   text not null default '' check (char_length(location) <= 500),
  notes      text not null default '' check (char_length(notes) <= 5000),
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  created_at timestamptz not null default now(),
  check (ends_at is null or ends_at >= starts_at)
);
create index joint_event_schedule_event_idx on public.joint_event_schedule (event_id, starts_at);

create table public.joint_event_links (
  code       text primary key,
  event_id   uuid not null references public.joint_events (id) on delete cascade,
  created_by uuid default auth.uid() references auth.users (id) on delete set null,
  expires_at timestamptz not null default now() + interval '14 days',
  used_at    timestamptz,
  created_at timestamptz not null default now()
);
create index joint_event_links_event_idx on public.joint_event_links (event_id);

-- ---------------------------------------------------------------------------
-- MLS groups, their audience, messages and welcomes
-- ---------------------------------------------------------------------------

create table public.mls_groups (
  id             uuid primary key default gen_random_uuid(),
  kind           text not null check (kind in ('family', 'chat', 'event_feed', 'event_chat', 'circle', 'pair')),
  epoch          bigint not null default 0 check (epoch >= 0),
  family_id      uuid references public.families (id) on delete cascade,
  chat_id        uuid references public.chats (id) on delete cascade,
  joint_event_id uuid references public.joint_events (id) on delete cascade,
  owner_user_id  uuid references auth.users (id) on delete cascade,
  created_at     timestamptz not null default now(),
  check (case kind
    when 'family' then family_id is not null and chat_id is null and joint_event_id is null and owner_user_id is null
    when 'chat' then chat_id is not null and family_id is null and joint_event_id is null and owner_user_id is null
    when 'event_feed' then joint_event_id is not null and family_id is null and chat_id is null and owner_user_id is null
    when 'event_chat' then joint_event_id is not null and family_id is null and chat_id is null and owner_user_id is null
    else family_id is not null and owner_user_id is not null and chat_id is null and joint_event_id is null
  end)
);
create unique index mls_groups_one_per_family on public.mls_groups (family_id) where kind = 'family';
create unique index mls_groups_one_per_chat on public.mls_groups (chat_id) where kind = 'chat';
create unique index mls_groups_event_kinds on public.mls_groups (joint_event_id, kind) where joint_event_id is not null;
create unique index mls_groups_one_circle on public.mls_groups (owner_user_id, family_id) where kind = 'circle';
create index mls_groups_family_idx on public.mls_groups (family_id);

-- Who may be in each group. Devices of these people (and only these) may be
-- added to the MLS group; only they may read its messages.
create table public.group_members (
  group_id uuid not null references public.mls_groups (id) on delete cascade,
  user_id  uuid not null references auth.users (id) on delete cascade,
  added_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
create index group_members_user_idx on public.group_members (user_id);

-- Ordered MLS messages. Inserted only through post_mls_message.
create table public.mls_messages (
  id            bigserial primary key,
  group_id      uuid not null references public.mls_groups (id) on delete cascade,
  epoch         bigint not null,
  kind          text not null check (kind in ('commit', 'application', 'proposal')),
  sender_user   uuid default auth.uid() references auth.users (id) on delete set null,
  sender_device uuid references public.devices (id) on delete set null,
  ciphertext    bytea not null check (octet_length(ciphertext) between 1 and 1048576),
  created_at    timestamptz not null default now()
);
create index mls_messages_group_idx on public.mls_messages (group_id, id);

create table public.mls_welcomes (
  id               uuid primary key default gen_random_uuid(),
  recipient_device uuid not null references public.devices (id) on delete cascade,
  group_id         uuid not null references public.mls_groups (id) on delete cascade,
  sender_user      uuid default auth.uid() references auth.users (id) on delete set null,
  welcome          bytea not null check (octet_length(welcome) between 1 and 1048576),
  created_at       timestamptz not null default now()
);
create index mls_welcomes_recipient_idx on public.mls_welcomes (recipient_device);

-- ---------------------------------------------------------------------------
-- Good-terms tracker
-- ---------------------------------------------------------------------------

create table public.family_settings (
  family_id             uuid primary key references public.families (id) on delete cascade,
  terms_tracker_enabled boolean not null default false,
  updated_by            uuid references auth.users (id) on delete set null,
  updated_at            timestamptz not null default now()
);

-- The subject, status, note and "since when" all live inside the ciphertext.
create table public.terms_entries (
  id         uuid primary key default gen_random_uuid(),
  author_id  uuid not null default auth.uid() references auth.users (id) on delete cascade,
  family_id  uuid not null references public.families (id) on delete cascade,
  audience   text not null check (audience in ('self', 'pair', 'family', 'circle')),
  group_id   uuid references public.mls_groups (id) on delete cascade,
  ciphertext bytea not null check (octet_length(ciphertext) between 1 and 65536),
  updated_at timestamptz not null default now(),
  check ((audience = 'self') = (group_id is null))
);
create index terms_entries_family_idx on public.terms_entries (family_id);
create index terms_entries_group_idx on public.terms_entries (group_id);

-- ---------------------------------------------------------------------------
-- Helper functions (security definer so policies can call them without
-- recursing into the tables' own row-level security)
-- ---------------------------------------------------------------------------

create or replace function public.is_group_member(gid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.group_members where group_id = gid and user_id = auth.uid()
  );
$$;

-- When the caller was added to the group (null if not a member).
create or replace function public.group_joined_at(gid uuid)
returns timestamptz language sql stable security definer set search_path = public as $$
  select added_at from public.group_members where group_id = gid and user_id = auth.uid();
$$;

-- True if the caller and other share any MLS group audience (a family,
-- chat, joint event, circle or pair).
create or replace function public.shares_group_with(other uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.group_members me
    join public.group_members them on them.group_id = me.group_id
    where me.user_id = auth.uid() and them.user_id = other
  );
$$;

create or replace function public.owns_device(did uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.devices where id = did and user_id = auth.uid());
$$;

create or replace function public.owns_active_device(did uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.devices where id = did and user_id = auth.uid() and revoked_at is null
  );
$$;

-- A device may be added to a group if it is not revoked, its owner is in
-- the group's audience, and it is not a web device joining a chat.
create or replace function public.device_can_join_group(did uuid, gid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.devices d
    join public.mls_groups g on g.id = gid
    join public.group_members gm on gm.group_id = g.id and gm.user_id = d.user_id
    where d.id = did
      and d.revoked_at is null
      and not (d.platform = 'web' and g.kind in ('chat', 'event_chat'))
  );
$$;

create or replace function public.is_group_family_admin(gid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.mls_groups g
    where g.id = gid and g.kind = 'family' and public.is_family_admin(g.family_id)
  );
$$;

create or replace function public.is_chat_member(cid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.chat_members where chat_id = cid and user_id = auth.uid());
$$;

-- Chat rule: you may chat with anyone you share a family or an active joint
-- event with.
create or replace function public.can_chat_with(other uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.shares_family_with(other) or exists (
    select 1
    from public.joint_event_members me
    join public.joint_event_members them on them.event_id = me.event_id
    join public.joint_events e on e.id = me.event_id
    where me.user_id = auth.uid() and them.user_id = other and e.status = 'active'
  );
$$;

create or replace function public.is_joint_event_member(eid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.joint_event_members where event_id = eid and user_id = auth.uid());
$$;

create or replace function public.is_linked_family_member(eid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.joint_event_families jf
    join public.family_members fm on fm.family_id = jf.family_id
    where jf.event_id = eid and fm.user_id = auth.uid()
  );
$$;

create or replace function public.is_linked_family_admin(eid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.joint_event_families jf
    join public.family_members fm on fm.family_id = jf.family_id
    where jf.event_id = eid and fm.user_id = auth.uid() and fm.role = 'admin'
  );
$$;

create or replace function public.can_see_joint_event(eid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_joint_event_member(eid) or public.is_linked_family_member(eid);
$$;

-- Schedule editors: event members who are an adult or admin in a linked
-- family, while the event is active.
create or replace function public.can_edit_joint_schedule(eid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.joint_events where id = eid and status = 'active')
    and public.is_joint_event_member(eid)
    and exists (
      select 1
      from public.joint_event_families jf
      join public.family_members fm on fm.family_id = jf.family_id
      where jf.event_id = eid and fm.user_id = auth.uid() and fm.role in ('admin', 'adult')
    );
$$;

create or replace function public.terms_tracker_enabled(fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(
    (select terms_tracker_enabled from public.family_settings where family_id = fid),
    false
  );
$$;

-- Checks that a tracker entry's group matches its audience.
create or replace function public.terms_audience_ok(aud text, gid uuid, fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select case aud
    when 'self' then gid is null
    when 'family' then exists (
      select 1 from public.mls_groups g
      where g.id = gid and g.kind = 'family' and g.family_id = fid)
    when 'pair' then exists (
      select 1 from public.mls_groups g
      where g.id = gid and g.kind = 'pair' and g.family_id = fid)
      and public.is_group_member(gid)
    when 'circle' then exists (
      select 1 from public.mls_groups g
      where g.id = gid and g.kind = 'circle' and g.family_id = fid and g.owner_user_id = auth.uid())
    else false
  end;
$$;

-- Objects in encrypted-media live under "<group_id>/<anything>".
create or replace function public.storage_group_id(object_name text)
returns uuid language plpgsql immutable set search_path = '' as $$
begin
  return split_part(object_name, '/', 1)::uuid;
exception when others then
  return null;
end;
$$;

-- ---------------------------------------------------------------------------
-- Triggers: create groups and keep group_members in step
-- ---------------------------------------------------------------------------

create or replace function public.on_family_created()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.mls_groups (kind, family_id) values ('family', new.id);
  return new;
end;
$$;
create trigger family_mls_group
  after insert on public.families
  for each row execute function public.on_family_created();

create or replace function public.sync_family_group_members()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.group_members (group_id, user_id)
    select g.id, new.user_id from public.mls_groups g
    where g.kind = 'family' and g.family_id = new.family_id
    on conflict do nothing;
    return new;
  end if;
  -- Leaving a family: out of its family group and every circle or pair
  -- group of that family; their own circle and pair groups and tracker
  -- entries for that family go away.
  delete from public.group_members gm
  using public.mls_groups g
  where gm.group_id = g.id and g.family_id = old.family_id and gm.user_id = old.user_id;
  delete from public.mls_groups
  where family_id = old.family_id and kind in ('circle', 'pair') and owner_user_id = old.user_id;
  delete from public.mls_groups g
  where g.family_id = old.family_id and g.kind = 'pair'
    and (select count(*) from public.group_members gm where gm.group_id = g.id) < 2;
  delete from public.terms_entries
  where family_id = old.family_id and author_id = old.user_id;
  return old;
end;
$$;
create trigger family_members_sync_group
  after insert or delete on public.family_members
  for each row execute function public.sync_family_group_members();

create or replace function public.on_chat_created()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.mls_groups (kind, chat_id) values ('chat', new.id);
  return new;
end;
$$;
create trigger chat_mls_group
  after insert on public.chats
  for each row execute function public.on_chat_created();

create or replace function public.sync_chat_group_members()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.group_members (group_id, user_id)
    select g.id, new.user_id from public.mls_groups g
    where g.kind = 'chat' and g.chat_id = new.chat_id
    on conflict do nothing;
    return new;
  end if;
  delete from public.group_members gm
  using public.mls_groups g
  where gm.group_id = g.id and g.kind = 'chat' and g.chat_id = old.chat_id and gm.user_id = old.user_id;
  return old;
end;
$$;
create trigger chat_members_sync_group
  after insert or delete on public.chat_members
  for each row execute function public.sync_chat_group_members();

create or replace function public.on_joint_event_created()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.mls_groups (kind, joint_event_id)
  values ('event_feed', new.id), ('event_chat', new.id);
  return new;
end;
$$;
create trigger joint_event_mls_groups
  after insert on public.joint_events
  for each row execute function public.on_joint_event_created();

create or replace function public.sync_joint_event_group_members()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.group_members (group_id, user_id)
    select g.id, new.user_id from public.mls_groups g
    where g.joint_event_id = new.event_id and g.kind in ('event_feed', 'event_chat')
    on conflict do nothing;
    return new;
  end if;
  delete from public.group_members gm
  using public.mls_groups g
  where gm.group_id = g.id and g.joint_event_id = old.event_id
    and g.kind in ('event_feed', 'event_chat') and gm.user_id = old.user_id;
  return old;
end;
$$;
create trigger joint_event_members_sync_group
  after insert or delete on public.joint_event_members
  for each row execute function public.sync_joint_event_group_members();

-- Owners may rename or revoke a device, nothing else; a revoked device
-- stays revoked.
create or replace function public.guard_device_update()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.id <> old.id or new.user_id <> old.user_id or new.platform <> old.platform
     or new.mls_signature_key <> old.mls_signature_key or new.created_at <> old.created_at then
    raise exception 'only a device''s label and revocation can change' using errcode = '42501';
  end if;
  if old.revoked_at is not null and new.revoked_at is distinct from old.revoked_at then
    raise exception 'a revoked device stays revoked' using errcode = '42501';
  end if;
  return new;
end;
$$;
create trigger devices_guard_update
  before update on public.devices
  for each row execute function public.guard_device_update();

create or replace function public.touch_terms_entry()
returns trigger language plpgsql set search_path = public as $$
begin
  new.updated_at := now();
  return new;
end;
$$;
create trigger terms_entries_touch
  before insert or update on public.terms_entries
  for each row execute function public.touch_terms_entry();

-- ---------------------------------------------------------------------------
-- RPCs: devices, key packages, backups
-- ---------------------------------------------------------------------------

-- Publish a newer signed device list. Older or equal versions are rejected
-- (no rollback).
create or replace function public.publish_device_list(new_version bigint, new_signed_list bytea)
returns bigint language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  insert into public.device_lists (user_id, version, signed_list)
  values (auth.uid(), new_version, new_signed_list)
  on conflict (user_id) do update
    set version = excluded.version, signed_list = excluded.signed_list, updated_at = now()
    where public.device_lists.version < excluded.version;
  if not found then
    raise exception 'version_rollback' using errcode = 'PT409',
      detail = 'the device list version must be higher than the current one';
  end if;
  return new_version;
end;
$$;

-- Store a newer encrypted backup. Older or equal versions are rejected.
create or replace function public.put_backup(new_version bigint, new_blob bytea)
returns bigint language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  insert into public.backups (user_id, version, blob)
  values (auth.uid(), new_version, new_blob)
  on conflict (user_id) do update
    set version = excluded.version, blob = excluded.blob, updated_at = now()
    where public.backups.version < excluded.version;
  if not found then
    raise exception 'version_rollback' using errcode = 'PT409',
      detail = 'the backup version must be higher than the current one';
  end if;
  return new_version;
end;
$$;

-- Take one key package of target_device to add it to for_group. One-time
-- packages are deleted when claimed; the last-resort package is kept.
create or replace function public.claim_key_package(target_device uuid, for_group uuid)
returns bytea language plpgsql security definer set search_path = public as $$
declare
  d public.devices;
  g public.mls_groups;
  kp public.key_packages;
begin
  if auth.uid() is null or not public.is_group_member(for_group) then
    raise exception 'not a member of this group' using errcode = '42501';
  end if;
  select * into g from public.mls_groups where id = for_group;
  select * into d from public.devices where id = target_device;
  if not found or d.revoked_at is not null then
    raise exception 'device not found or revoked' using errcode = 'P0002';
  end if;
  if d.platform = 'web' and g.kind in ('chat', 'event_chat') then
    raise exception 'chats are phones only' using errcode = '42501';
  end if;
  if not exists (select 1 from public.group_members where group_id = for_group and user_id = d.user_id) then
    raise exception 'that device''s owner is not in this group' using errcode = '42501';
  end if;
  select * into kp from public.key_packages
  where device_id = target_device and not last_resort
  order by created_at
  limit 1
  for update skip locked;
  if found then
    delete from public.key_packages where id = kp.id;
    return kp.key_package;
  end if;
  select * into kp from public.key_packages where device_id = target_device and last_resort;
  if found then
    return kp.key_package;
  end if;
  raise exception 'no_key_package' using errcode = 'P0002';
end;
$$;

-- ---------------------------------------------------------------------------
-- RPCs: MLS messages
-- ---------------------------------------------------------------------------

-- Post a commit, proposal or application message. The epoch must be the
-- group's current epoch; a commit also advances it (compare-and-set under a
-- row lock), so two devices can never fork a group. On a stale epoch the
-- error is 'epoch_conflict' (SQLSTATE PT409, HTTP 409): fetch, catch up,
-- retry.
create or replace function public.post_mls_message(
  p_group uuid, p_epoch bigint, p_kind text, p_ciphertext bytea, p_sender_device uuid)
returns table (id bigint, epoch bigint)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare
  g public.mls_groups;
  d public.devices;
  new_id bigint;
begin
  if auth.uid() is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  if p_kind is null or p_kind not in ('commit', 'application', 'proposal') then
    raise exception 'unknown message kind' using errcode = '22023';
  end if;
  select * into g from public.mls_groups mg where mg.id = p_group for update;
  if not found or not public.is_group_member(p_group) then
    raise exception 'not a member of this group' using errcode = '42501';
  end if;
  select * into d from public.devices dv
  where dv.id = p_sender_device and dv.user_id = auth.uid() and dv.revoked_at is null;
  if not found then
    raise exception 'sender device is not yours or is revoked' using errcode = '42501';
  end if;
  if d.platform = 'web' and g.kind in ('chat', 'event_chat') then
    raise exception 'chats are phones only' using errcode = '42501';
  end if;
  if p_kind = 'application' and g.joint_event_id is not null and exists (
    select 1 from public.joint_events e where e.id = g.joint_event_id and e.status = 'archived') then
    raise exception 'event_archived' using errcode = '42501';
  end if;
  if p_epoch is distinct from g.epoch then
    raise exception 'epoch_conflict' using errcode = 'PT409',
      detail = format('current epoch is %s', g.epoch);
  end if;
  if p_kind = 'commit' then
    update public.mls_groups mg set epoch = mg.epoch + 1 where mg.id = p_group;
    g.epoch := g.epoch + 1;
  end if;
  insert into public.mls_messages (group_id, epoch, kind, sender_user, sender_device, ciphertext)
  values (p_group, p_epoch, p_kind, auth.uid(), p_sender_device, p_ciphertext)
  returning mls_messages.id into new_id;
  return query select new_id, g.epoch;
end;
$$;

-- ---------------------------------------------------------------------------
-- RPCs: chats
-- ---------------------------------------------------------------------------

-- Create a chat with member_ids (the caller is added). Everyone must share a
-- family or an active joint event with the caller. A direct chat has exactly
-- two people and is unique per pair: the existing one is returned.
create or replace function public.create_chat(member_ids uuid[], is_direct boolean default false)
returns table (chat_id uuid, group_id uuid)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare
  me uuid := auth.uid();
  people uuid[];
  other uuid;
  cid uuid;
  pair_key text;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;
  select array_agg(distinct u) into people
  from unnest(coalesce(member_ids, '{}'::uuid[]) || me) as u
  where u is not null;
  if cardinality(people) < 2 then
    raise exception 'a chat needs at least one other person' using errcode = '22023';
  end if;
  if cardinality(people) > 256 then
    raise exception 'too many people for one chat' using errcode = '22023';
  end if;
  foreach other in array people loop
    if other <> me and not public.can_chat_with(other) then
      raise exception 'you can only chat with people you share a family or joint event with'
        using errcode = '42501';
    end if;
  end loop;
  if create_chat.is_direct then
    if cardinality(people) <> 2 then
      raise exception 'a direct chat has exactly two people' using errcode = '22023';
    end if;
    select string_agg(u::text, ':' order by u) into pair_key from unnest(people) as u;
    insert into public.chats (is_direct, direct_key, created_by)
    values (true, pair_key, me)
    on conflict (direct_key) do nothing
    returning chats.id into cid;
    if cid is null then
      select c.id into cid from public.chats c where c.direct_key = pair_key;
    end if;
  else
    insert into public.chats (is_direct, created_by) values (false, me)
    returning chats.id into cid;
  end if;
  insert into public.chat_members (chat_id, user_id)
  select cid, u from unnest(people) as u
  on conflict do nothing;
  return query
    select cid, g.id from public.mls_groups g where g.kind = 'chat' and g.chat_id = cid;
end;
$$;

create or replace function public.add_chat_member(p_chat uuid, p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_chat_member(p_chat) then
    raise exception 'not a member of this chat' using errcode = '42501';
  end if;
  if exists (select 1 from public.chats where id = p_chat and is_direct) then
    raise exception 'a direct chat has exactly two people' using errcode = '22023';
  end if;
  if p_user is null or not public.can_chat_with(p_user) then
    raise exception 'you can only chat with people you share a family or joint event with'
      using errcode = '42501';
  end if;
  insert into public.chat_members (chat_id, user_id) values (p_chat, p_user)
  on conflict do nothing;
end;
$$;

-- Leave a chat; a chat nobody is left in is deleted with its messages.
create or replace function public.leave_chat(p_chat uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.chat_members where chat_id = p_chat and user_id = auth.uid();
  if not exists (select 1 from public.chat_members where chat_id = p_chat) then
    delete from public.chats where id = p_chat;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- RPCs: joint events
-- ---------------------------------------------------------------------------

create or replace function public.create_joint_event(fid uuid, event_title text)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  eid uuid;
begin
  if not public.is_family_admin(fid) then
    raise exception 'only family admins can create joint events' using errcode = '42501';
  end if;
  insert into public.joint_events (title, created_by_family, created_by)
  values (trim(event_title), fid, auth.uid())
  returning id into eid;
  insert into public.joint_event_families (event_id, family_id, linked_by)
  values (eid, fid, auth.uid());
  insert into public.joint_event_members (event_id, user_id) values (eid, auth.uid());
  return eid;
end;
$$;

-- An admin of a linked family creates a one-time code for another family's
-- admin (8 chars, no ambiguous letters, like invite codes).
create or replace function public.create_joint_event_link(eid uuid)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  new_code text;
begin
  if not public.is_linked_family_admin(eid) then
    raise exception 'only admins of a linked family can invite another family' using errcode = '42501';
  end if;
  if not exists (select 1 from public.joint_events where id = eid and status = 'active') then
    raise exception 'event_archived' using errcode = '42501';
  end if;
  loop
    new_code := '';
    for i in 1..8 loop
      new_code := new_code || substr(alphabet, 1 + (get_byte(gen_random_bytes(1), 0) % length(alphabet)), 1);
    end loop;
    exit when not exists (select 1 from public.joint_event_links where code = new_code);
  end loop;
  insert into public.joint_event_links (code, event_id, created_by)
  values (new_code, eid, auth.uid());
  return new_code;
end;
$$;

-- An admin of fid accepts a link code: fid becomes a linked family.
create or replace function public.accept_joint_event_link(link_code text, fid uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  lnk public.joint_event_links;
begin
  if not public.is_family_admin(fid) then
    raise exception 'only family admins can link a family to an event' using errcode = '42501';
  end if;
  select * into lnk from public.joint_event_links
  where code = upper(trim(link_code))
  for update;
  if not found or lnk.used_at is not null or lnk.expires_at < now() then
    raise exception 'link code is invalid or expired' using errcode = '22023';
  end if;
  if not exists (select 1 from public.joint_events where id = lnk.event_id and status = 'active') then
    raise exception 'event_archived' using errcode = '42501';
  end if;
  if exists (select 1 from public.joint_event_families where event_id = lnk.event_id and family_id = fid) then
    raise exception 'family is already linked to this event' using errcode = '22023';
  end if;
  update public.joint_event_links set used_at = now() where code = lnk.code;
  insert into public.joint_event_families (event_id, family_id, linked_by)
  values (lnk.event_id, fid, auth.uid());
  return lnk.event_id;
end;
$$;

-- Members of a linked family add themselves.
create or replace function public.join_joint_event(eid uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_linked_family_member(eid) then
    raise exception 'only members of a linked family can join' using errcode = '42501';
  end if;
  if not exists (select 1 from public.joint_events where id = eid and status = 'active') then
    raise exception 'event_archived' using errcode = '42501';
  end if;
  insert into public.joint_event_members (event_id, user_id) values (eid, auth.uid())
  on conflict do nothing;
end;
$$;

create or replace function public.leave_joint_event(eid uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.joint_event_members where event_id = eid and user_id = auth.uid();
end;
$$;

create or replace function public.remove_joint_event_member(eid uuid, member uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_linked_family_admin(eid) then
    raise exception 'only admins of a linked family can remove people' using errcode = '42501';
  end if;
  delete from public.joint_event_members where event_id = eid and user_id = member;
end;
$$;

-- Archived: read-only (no new members, schedule edits or application
-- messages). The families stay separate.
create or replace function public.archive_joint_event(eid uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_linked_family_admin(eid) then
    raise exception 'only admins of a linked family can archive the event' using errcode = '42501';
  end if;
  update public.joint_events set status = 'archived' where id = eid;
end;
$$;

-- ---------------------------------------------------------------------------
-- RPCs: good-terms tracker
-- ---------------------------------------------------------------------------

create or replace function public.set_terms_tracker(fid uuid, enabled boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_family_admin(fid) then
    raise exception 'only family admins can change this setting' using errcode = '42501';
  end if;
  insert into public.family_settings (family_id, terms_tracker_enabled, updated_by, updated_at)
  values (fid, coalesce(enabled, false), auth.uid(), now())
  on conflict (family_id) do update
    set terms_tracker_enabled = excluded.terms_tracker_enabled,
        updated_by = excluded.updated_by,
        updated_at = excluded.updated_at;
end;
$$;

-- The caller's "people I'm on good terms with" group in fid (created once).
create or replace function public.create_circle_group(fid uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  gid uuid;
begin
  if not public.is_family_member(fid) or not public.terms_tracker_enabled(fid) then
    raise exception 'the tracker is not enabled for you in this family' using errcode = '42501';
  end if;
  insert into public.mls_groups (kind, family_id, owner_user_id)
  values ('circle', fid, auth.uid())
  on conflict (owner_user_id, family_id) where kind = 'circle' do nothing
  returning id into gid;
  if gid is null then
    select id into gid from public.mls_groups
    where kind = 'circle' and family_id = fid and owner_user_id = auth.uid();
  end if;
  insert into public.group_members (group_id, user_id) values (gid, auth.uid())
  on conflict do nothing;
  return gid;
end;
$$;

-- Replace the audience of the caller's circle group (the owner always
-- stays). Everyone must belong to the circle's family.
create or replace function public.set_circle_members(p_group uuid, user_ids uuid[])
returns void language plpgsql security definer set search_path = public as $$
declare
  g public.mls_groups;
  wanted uuid[] := coalesce(user_ids, '{}'::uuid[]);
begin
  select * into g from public.mls_groups where id = p_group for update;
  if not found or g.kind <> 'circle' or g.owner_user_id is distinct from auth.uid() then
    raise exception 'not your circle' using errcode = '42501';
  end if;
  if exists (
    select 1 from unnest(wanted) as u
    where u is null or not exists (
      select 1 from public.family_members fm where fm.family_id = g.family_id and fm.user_id = u)
  ) then
    raise exception 'circle members must belong to the family' using errcode = '42501';
  end if;
  delete from public.group_members
  where group_id = p_group and user_id <> auth.uid() and user_id <> all (wanted);
  insert into public.group_members (group_id, user_id)
  select p_group, u from unnest(wanted || auth.uid()) as u
  on conflict do nothing;
end;
$$;

-- The "me and them" group of the caller and one other family member
-- (returns the existing one if either of them made it).
create or replace function public.create_pair_group(fid uuid, other uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  gid uuid;
begin
  if not public.is_family_member(fid) or not public.terms_tracker_enabled(fid) then
    raise exception 'the tracker is not enabled for you in this family' using errcode = '42501';
  end if;
  if other is null or other = auth.uid() or not exists (
    select 1 from public.family_members where family_id = fid and user_id = other) then
    raise exception 'the other person must belong to the family' using errcode = '42501';
  end if;
  select g.id into gid
  from public.mls_groups g
  where g.kind = 'pair' and g.family_id = fid
    and exists (select 1 from public.group_members where group_id = g.id and user_id = auth.uid())
    and exists (select 1 from public.group_members where group_id = g.id and user_id = other)
  limit 1;
  if gid is null then
    insert into public.mls_groups (kind, family_id, owner_user_id)
    values ('pair', fid, auth.uid())
    returning id into gid;
    insert into public.group_members (group_id, user_id) values (gid, auth.uid()), (gid, other);
  end if;
  return gid;
end;
$$;

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------

alter table public.devices              enable row level security;
alter table public.device_lists         enable row level security;
alter table public.key_packages         enable row level security;
alter table public.backups              enable row level security;
alter table public.link_requests        enable row level security;
alter table public.chats                enable row level security;
alter table public.chat_members         enable row level security;
alter table public.joint_events         enable row level security;
alter table public.joint_event_families enable row level security;
alter table public.joint_event_members  enable row level security;
alter table public.joint_event_schedule enable row level security;
alter table public.joint_event_links    enable row level security;
alter table public.mls_groups           enable row level security;
alter table public.group_members        enable row level security;
alter table public.mls_messages         enable row level security;
alter table public.mls_welcomes         enable row level security;
alter table public.family_settings      enable row level security;
alter table public.terms_entries        enable row level security;

-- Profiles: people in the same chat or joint event (possibly from another
-- family) see each other's display name.
create policy "profiles: read people you share a group with" on public.profiles
  for select to authenticated using (public.shares_group_with(id));

-- devices
create policy "devices: owner and people sharing a group read" on public.devices
  for select to authenticated
  using (user_id = auth.uid() or public.shares_group_with(user_id));
create policy "devices: owner registers" on public.devices
  for insert to authenticated
  with check (user_id = auth.uid() and revoked_at is null);
create policy "devices: owner renames or revokes" on public.devices
  for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- device_lists (written only through publish_device_list)
create policy "device lists: owner and people sharing a group read" on public.device_lists
  for select to authenticated
  using (user_id = auth.uid() or public.shares_group_with(user_id));

-- key_packages (others get them only through claim_key_package)
create policy "key packages: owner reads" on public.key_packages
  for select to authenticated using (public.owns_device(device_id));
create policy "key packages: owner uploads" on public.key_packages
  for insert to authenticated with check (public.owns_active_device(device_id));
create policy "key packages: owner deletes" on public.key_packages
  for delete to authenticated using (public.owns_device(device_id));

-- backups (written only through put_backup)
create policy "backups: owner reads" on public.backups
  for select to authenticated using (user_id = auth.uid());

-- link_requests: same person only, gone once expired
create policy "link requests: owner reads unexpired" on public.link_requests
  for select to authenticated using (user_id = auth.uid() and expires_at > now());
create policy "link requests: owner creates" on public.link_requests
  for insert to authenticated
  with check (user_id = auth.uid() and expires_at <= now() + interval '10 minutes');
create policy "link requests: owner responds" on public.link_requests
  for update to authenticated
  using (user_id = auth.uid() and expires_at > now())
  with check (user_id = auth.uid() and expires_at <= now() + interval '10 minutes');
create policy "link requests: owner deletes" on public.link_requests
  for delete to authenticated using (user_id = auth.uid());

-- chats (changed only through the chat RPCs)
create policy "chats: members read" on public.chats
  for select to authenticated using (public.is_chat_member(id));
create policy "chat members: members read" on public.chat_members
  for select to authenticated using (public.is_chat_member(chat_id));

-- joint events (changed only through the joint-event RPCs, except schedule)
create policy "joint events: members and linked families read" on public.joint_events
  for select to authenticated using (public.can_see_joint_event(id));
create policy "joint event families: members and linked families read" on public.joint_event_families
  for select to authenticated using (public.can_see_joint_event(event_id));
create policy "joint event members: members and linked families read" on public.joint_event_members
  for select to authenticated using (public.can_see_joint_event(event_id));
create policy "joint schedule: members and linked families read" on public.joint_event_schedule
  for select to authenticated using (public.can_see_joint_event(event_id));
create policy "joint schedule: adult members add" on public.joint_event_schedule
  for insert to authenticated
  with check (created_by = auth.uid() and public.can_edit_joint_schedule(event_id));
create policy "joint schedule: adult members edit" on public.joint_event_schedule
  for update to authenticated
  using (public.can_edit_joint_schedule(event_id))
  with check (public.can_edit_joint_schedule(event_id));
create policy "joint schedule: adult members delete" on public.joint_event_schedule
  for delete to authenticated using (public.can_edit_joint_schedule(event_id));
create policy "joint links: linked admins read" on public.joint_event_links
  for select to authenticated using (public.is_linked_family_admin(event_id));
create policy "joint links: linked admins revoke" on public.joint_event_links
  for delete to authenticated using (public.is_linked_family_admin(event_id));

-- MLS groups and their audience (changed only by triggers and RPCs)
create policy "mls groups: members read" on public.mls_groups
  for select to authenticated using (public.is_group_member(id));
create policy "group members: members read" on public.group_members
  for select to authenticated using (public.is_group_member(group_id));

-- MLS messages: inserted only through post_mls_message. Members read only
-- what was posted since they were added ("from the day they join").
create policy "mls messages: members read since joining" on public.mls_messages
  for select to authenticated
  using (created_at >= public.group_joined_at(group_id));
create policy "mls messages: sender or family admin deletes application messages" on public.mls_messages
  for delete to authenticated
  using (kind = 'application'
         and (sender_user = auth.uid() or public.is_group_family_admin(group_id)));

-- MLS welcomes: a group member sends one to a device that may join.
create policy "mls welcomes: group members send" on public.mls_welcomes
  for insert to authenticated
  with check (sender_user = auth.uid()
              and public.is_group_member(group_id)
              and public.device_can_join_group(recipient_device, group_id));
create policy "mls welcomes: recipient reads" on public.mls_welcomes
  for select to authenticated using (public.owns_device(recipient_device));
create policy "mls welcomes: recipient deletes" on public.mls_welcomes
  for delete to authenticated using (public.owns_device(recipient_device));

-- family_settings (written only through set_terms_tracker)
create policy "family settings: members read" on public.family_settings
  for select to authenticated using (public.is_family_member(family_id));

-- terms_entries: only while the family has the tracker on.
create policy "terms: author and audience read" on public.terms_entries
  for select to authenticated
  using (public.terms_tracker_enabled(family_id)
         and (author_id = auth.uid()
              or (audience <> 'self' and public.is_group_member(group_id))));
create policy "terms: author writes" on public.terms_entries
  for insert to authenticated
  with check (author_id = auth.uid()
              and public.is_family_member(family_id)
              and public.terms_tracker_enabled(family_id)
              and public.terms_audience_ok(audience, group_id, family_id));
create policy "terms: author edits" on public.terms_entries
  for update to authenticated
  using (author_id = auth.uid())
  with check (author_id = auth.uid()
              and public.is_family_member(family_id)
              and public.terms_tracker_enabled(family_id)
              and public.terms_audience_ok(audience, group_id, family_id));
create policy "terms: author deletes" on public.terms_entries
  for delete to authenticated using (author_id = auth.uid());

-- Visitors who are not signed in get nothing from the new tables.
revoke all on public.devices, public.device_lists, public.key_packages, public.backups,
  public.link_requests, public.chats, public.chat_members, public.joint_events,
  public.joint_event_families, public.joint_event_members, public.joint_event_schedule,
  public.joint_event_links, public.mls_groups, public.group_members, public.mls_messages,
  public.mls_welcomes, public.family_settings, public.terms_entries
  from anon;

-- ---------------------------------------------------------------------------
-- Storage: private bucket of ciphertext, objects under "<group_id>/<anything>"
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public)
values ('encrypted-media', 'encrypted-media', false)
on conflict (id) do nothing;

create policy "encrypted media: group members read" on storage.objects
  for select to authenticated
  using (bucket_id = 'encrypted-media' and public.is_group_member(public.storage_group_id(name)));
create policy "encrypted media: group members upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'encrypted-media' and public.is_group_member(public.storage_group_id(name)));
create policy "encrypted media: uploader deletes" on storage.objects
  for delete to authenticated
  using (bucket_id = 'encrypted-media' and owner = auth.uid());

-- ---------------------------------------------------------------------------
-- Realtime: clients subscribe to new MLS messages, welcomes and approvals
-- ---------------------------------------------------------------------------

alter publication supabase_realtime
  add table public.mls_messages, public.mls_welcomes, public.link_requests;

-- ---------------------------------------------------------------------------
-- Existing families get their family group
-- ---------------------------------------------------------------------------

insert into public.mls_groups (kind, family_id)
select 'family', f.id from public.families f
where not exists (select 1 from public.mls_groups g where g.kind = 'family' and g.family_id = f.id);

insert into public.group_members (group_id, user_id, added_at)
select g.id, fm.user_id, fm.joined_at
from public.family_members fm
join public.mls_groups g on g.kind = 'family' and g.family_id = fm.family_id
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- Function grants: signed-in users only
-- ---------------------------------------------------------------------------

-- Policy helpers
revoke execute on function public.is_group_member(uuid) from public, anon;
revoke execute on function public.group_joined_at(uuid) from public, anon;
revoke execute on function public.shares_group_with(uuid) from public, anon;
revoke execute on function public.owns_device(uuid) from public, anon;
revoke execute on function public.owns_active_device(uuid) from public, anon;
revoke execute on function public.device_can_join_group(uuid, uuid) from public, anon;
revoke execute on function public.is_group_family_admin(uuid) from public, anon;
revoke execute on function public.is_chat_member(uuid) from public, anon;
revoke execute on function public.can_chat_with(uuid) from public, anon;
revoke execute on function public.is_joint_event_member(uuid) from public, anon;
revoke execute on function public.is_linked_family_member(uuid) from public, anon;
revoke execute on function public.is_linked_family_admin(uuid) from public, anon;
revoke execute on function public.can_see_joint_event(uuid) from public, anon;
revoke execute on function public.can_edit_joint_schedule(uuid) from public, anon;
revoke execute on function public.terms_tracker_enabled(uuid) from public, anon;
revoke execute on function public.terms_audience_ok(text, uuid, uuid) from public, anon;
revoke execute on function public.storage_group_id(text) from public, anon;
grant execute on function public.is_group_member(uuid) to authenticated;
grant execute on function public.group_joined_at(uuid) to authenticated;
grant execute on function public.shares_group_with(uuid) to authenticated;
grant execute on function public.owns_device(uuid) to authenticated;
grant execute on function public.owns_active_device(uuid) to authenticated;
grant execute on function public.device_can_join_group(uuid, uuid) to authenticated;
grant execute on function public.is_group_family_admin(uuid) to authenticated;
grant execute on function public.is_chat_member(uuid) to authenticated;
grant execute on function public.can_chat_with(uuid) to authenticated;
grant execute on function public.is_joint_event_member(uuid) to authenticated;
grant execute on function public.is_linked_family_member(uuid) to authenticated;
grant execute on function public.is_linked_family_admin(uuid) to authenticated;
grant execute on function public.can_see_joint_event(uuid) to authenticated;
grant execute on function public.can_edit_joint_schedule(uuid) to authenticated;
grant execute on function public.terms_tracker_enabled(uuid) to authenticated;
grant execute on function public.terms_audience_ok(text, uuid, uuid) to authenticated;
grant execute on function public.storage_group_id(text) to authenticated;

-- RPCs
revoke execute on function public.publish_device_list(bigint, bytea) from public, anon;
revoke execute on function public.put_backup(bigint, bytea) from public, anon;
revoke execute on function public.claim_key_package(uuid, uuid) from public, anon;
revoke execute on function public.post_mls_message(uuid, bigint, text, bytea, uuid) from public, anon;
revoke execute on function public.create_chat(uuid[], boolean) from public, anon;
revoke execute on function public.add_chat_member(uuid, uuid) from public, anon;
revoke execute on function public.leave_chat(uuid) from public, anon;
revoke execute on function public.create_joint_event(uuid, text) from public, anon;
revoke execute on function public.create_joint_event_link(uuid) from public, anon;
revoke execute on function public.accept_joint_event_link(text, uuid) from public, anon;
revoke execute on function public.join_joint_event(uuid) from public, anon;
revoke execute on function public.leave_joint_event(uuid) from public, anon;
revoke execute on function public.remove_joint_event_member(uuid, uuid) from public, anon;
revoke execute on function public.archive_joint_event(uuid) from public, anon;
revoke execute on function public.set_terms_tracker(uuid, boolean) from public, anon;
revoke execute on function public.create_circle_group(uuid) from public, anon;
revoke execute on function public.set_circle_members(uuid, uuid[]) from public, anon;
revoke execute on function public.create_pair_group(uuid, uuid) from public, anon;
grant execute on function public.publish_device_list(bigint, bytea) to authenticated;
grant execute on function public.put_backup(bigint, bytea) to authenticated;
grant execute on function public.claim_key_package(uuid, uuid) to authenticated;
grant execute on function public.post_mls_message(uuid, bigint, text, bytea, uuid) to authenticated;
grant execute on function public.create_chat(uuid[], boolean) to authenticated;
grant execute on function public.add_chat_member(uuid, uuid) to authenticated;
grant execute on function public.leave_chat(uuid) to authenticated;
grant execute on function public.create_joint_event(uuid, text) to authenticated;
grant execute on function public.create_joint_event_link(uuid) to authenticated;
grant execute on function public.accept_joint_event_link(text, uuid) to authenticated;
grant execute on function public.join_joint_event(uuid) to authenticated;
grant execute on function public.leave_joint_event(uuid) to authenticated;
grant execute on function public.remove_joint_event_member(uuid, uuid) to authenticated;
grant execute on function public.archive_joint_event(uuid) to authenticated;
grant execute on function public.set_terms_tracker(uuid, boolean) to authenticated;
grant execute on function public.create_circle_group(uuid) to authenticated;
grant execute on function public.set_circle_members(uuid, uuid[]) to authenticated;
grant execute on function public.create_pair_group(uuid, uuid) to authenticated;

-- Trigger functions: never called directly.
revoke execute on function public.on_family_created() from public, anon, authenticated;
revoke execute on function public.sync_family_group_members() from public, anon, authenticated;
revoke execute on function public.on_chat_created() from public, anon, authenticated;
revoke execute on function public.sync_chat_group_members() from public, anon, authenticated;
revoke execute on function public.on_joint_event_created() from public, anon, authenticated;
revoke execute on function public.sync_joint_event_group_members() from public, anon, authenticated;
revoke execute on function public.guard_device_update() from public, anon, authenticated;
revoke execute on function public.touch_terms_entry() from public, anon, authenticated;
