-- Breuer family app — initial schema.
-- Shared by the iOS, Android and web clients. Every table is protected by
-- row-level security: a user only ever sees data for families they belong to.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- Types
-- ---------------------------------------------------------------------------

create type public.member_role as enum ('admin', 'adult', 'child');

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table public.profiles (
  id           uuid primary key references auth.users (id) on delete cascade,
  display_name text not null default '',
  avatar_path  text,
  created_at   timestamptz not null default now()
);

create table public.families (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (char_length(name) between 1 and 80),
  created_by uuid references auth.users (id) on delete set null default auth.uid(),
  created_at timestamptz not null default now()
);

create table public.family_members (
  family_id uuid not null references public.families (id) on delete cascade,
  user_id   uuid not null references auth.users (id) on delete cascade,
  role      public.member_role not null default 'adult',
  joined_at timestamptz not null default now(),
  primary key (family_id, user_id)
);
create index family_members_user_idx on public.family_members (user_id);

create table public.invites (
  code       text primary key,
  family_id  uuid not null references public.families (id) on delete cascade,
  role       public.member_role not null default 'adult',
  created_by uuid references auth.users (id) on delete set null default auth.uid(),
  expires_at timestamptz not null default now() + interval '14 days',
  max_uses   int not null default 25 check (max_uses > 0),
  uses       int not null default 0,
  created_at timestamptz not null default now()
);
create index invites_family_idx on public.invites (family_id);

create table public.posts (
  id         uuid primary key default gen_random_uuid(),
  family_id  uuid not null references public.families (id) on delete cascade,
  author_id  uuid not null references auth.users (id) on delete cascade default auth.uid(),
  body       text not null default '' check (char_length(body) <= 5000),
  image_path text,
  created_at timestamptz not null default now(),
  check (char_length(body) > 0 or image_path is not null)
);
create index posts_family_created_idx on public.posts (family_id, created_at desc);

create table public.events (
  id          uuid primary key default gen_random_uuid(),
  family_id   uuid not null references public.families (id) on delete cascade,
  title       text not null check (char_length(title) between 1 and 200),
  description text not null default '',
  location    text not null default '',
  starts_at   timestamptz not null,
  ends_at     timestamptz,
  all_day     boolean not null default false,
  created_by  uuid references auth.users (id) on delete set null default auth.uid(),
  created_at  timestamptz not null default now(),
  check (ends_at is null or ends_at >= starts_at)
);
create index events_family_starts_idx on public.events (family_id, starts_at);

-- ---------------------------------------------------------------------------
-- Helper functions (security definer so policies can call them without
-- recursing into family_members' own RLS)
-- ---------------------------------------------------------------------------

create or replace function public.is_family_member(fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.family_members
    where family_id = fid and user_id = auth.uid()
  );
$$;

create or replace function public.family_role(fid uuid)
returns public.member_role language sql stable security definer set search_path = public as $$
  select role from public.family_members
  where family_id = fid and user_id = auth.uid();
$$;

create or replace function public.is_family_admin(fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.family_role(fid) = 'admin', false);
$$;

create or replace function public.shares_family_with(other uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.family_members me
    join public.family_members them on them.family_id = me.family_id
    where me.user_id = auth.uid() and them.user_id = other
  );
$$;

-- New auth user -> profile row.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'display_name', split_part(new.email, '@', 1), '')
  )
  on conflict (id) do nothing;
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------------------------------------------------------------------------
-- RPCs called by the clients
-- ---------------------------------------------------------------------------

-- Create a family; the caller becomes its admin.
create or replace function public.create_family(family_name text)
returns public.families language plpgsql security definer set search_path = public as $$
declare
  f public.families;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  insert into public.families (name, created_by)
  values (trim(family_name), auth.uid())
  returning * into f;
  insert into public.family_members (family_id, user_id, role)
  values (f.id, auth.uid(), 'admin');
  return f;
end;
$$;

-- Admins create invite codes (8 chars, no ambiguous letters).
-- search_path includes "extensions" because Supabase installs pgcrypto there.
create or replace function public.create_invite(fid uuid, invite_role public.member_role default 'adult')
returns public.invites language plpgsql security definer set search_path = public, extensions as $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  new_code text;
  inv public.invites;
begin
  if not public.is_family_admin(fid) then
    raise exception 'only family admins can create invites';
  end if;
  loop
    new_code := '';
    for i in 1..8 loop
      new_code := new_code || substr(alphabet, 1 + (get_byte(gen_random_bytes(1), 0) % length(alphabet)), 1);
    end loop;
    exit when not exists (select 1 from public.invites where code = new_code);
  end loop;
  insert into public.invites (code, family_id, role, created_by)
  values (new_code, fid, invite_role, auth.uid())
  returning * into inv;
  return inv;
end;
$$;

-- Join a family with an invite code. Returns the family id.
create or replace function public.accept_invite(invite_code text)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  inv public.invites;
begin
  if auth.uid() is null then
    raise exception 'not signed in';
  end if;
  select * into inv from public.invites
  where code = upper(trim(invite_code))
  for update;
  if not found or inv.expires_at < now() or inv.uses >= inv.max_uses then
    raise exception 'invite code is invalid or expired';
  end if;
  insert into public.family_members (family_id, user_id, role)
  values (inv.family_id, auth.uid(), inv.role)
  on conflict (family_id, user_id) do nothing;
  if found then
    update public.invites set uses = uses + 1 where code = inv.code;
  end if;
  return inv.family_id;
end;
$$;

revoke all on function public.create_family(text) from public, anon;
revoke all on function public.create_invite(uuid, public.member_role) from public, anon;
revoke all on function public.accept_invite(text) from public, anon;
grant execute on function public.create_family(text) to authenticated;
grant execute on function public.create_invite(uuid, public.member_role) to authenticated;
grant execute on function public.accept_invite(text) to authenticated;

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------

alter table public.profiles       enable row level security;
alter table public.families       enable row level security;
alter table public.family_members enable row level security;
alter table public.invites        enable row level security;
alter table public.posts          enable row level security;
alter table public.events         enable row level security;

-- profiles
create policy "profiles: read self and relatives" on public.profiles
  for select to authenticated
  using (id = auth.uid() or public.shares_family_with(id));
create policy "profiles: update self" on public.profiles
  for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- families (created only through create_family)
create policy "families: members read" on public.families
  for select to authenticated using (public.is_family_member(id));
create policy "families: admins update" on public.families
  for update to authenticated
  using (public.is_family_admin(id)) with check (public.is_family_admin(id));
create policy "families: admins delete" on public.families
  for delete to authenticated using (public.is_family_admin(id));

-- family_members (added only through create_family / accept_invite)
create policy "members: members read" on public.family_members
  for select to authenticated using (public.is_family_member(family_id));
create policy "members: admins change roles" on public.family_members
  for update to authenticated
  using (public.is_family_admin(family_id)) with check (public.is_family_admin(family_id));
create policy "members: leave or admin removes" on public.family_members
  for delete to authenticated
  using (user_id = auth.uid() or public.is_family_admin(family_id));

-- invites (created only through create_invite)
create policy "invites: admins read" on public.invites
  for select to authenticated using (public.is_family_admin(family_id));
create policy "invites: admins revoke" on public.invites
  for delete to authenticated using (public.is_family_admin(family_id));

-- posts
create policy "posts: members read" on public.posts
  for select to authenticated using (public.is_family_member(family_id));
create policy "posts: members write own" on public.posts
  for insert to authenticated
  with check (author_id = auth.uid() and public.is_family_member(family_id));
create policy "posts: author edits" on public.posts
  for update to authenticated
  using (author_id = auth.uid()) with check (author_id = auth.uid());
create policy "posts: author or admin deletes" on public.posts
  for delete to authenticated
  using (author_id = auth.uid() or public.is_family_admin(family_id));

-- events (children can read but not create)
create policy "events: members read" on public.events
  for select to authenticated using (public.is_family_member(family_id));
create policy "events: adults create" on public.events
  for insert to authenticated
  with check (created_by = auth.uid() and public.family_role(family_id) in ('admin', 'adult'));
create policy "events: creator or admin edits" on public.events
  for update to authenticated
  using (created_by = auth.uid() or public.is_family_admin(family_id))
  with check (public.is_family_member(family_id));
create policy "events: creator or admin deletes" on public.events
  for delete to authenticated
  using (created_by = auth.uid() or public.is_family_admin(family_id));

-- ---------------------------------------------------------------------------
-- Storage: private bucket, objects stored under "<family_id>/<anything>"
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public)
values ('family-media', 'family-media', false)
on conflict (id) do nothing;

create or replace function public.storage_family_id(object_name text)
returns uuid language plpgsql immutable set search_path = '' as $$
begin
  return split_part(object_name, '/', 1)::uuid;
exception when others then
  return null;
end;
$$;

create policy "media: members read" on storage.objects
  for select to authenticated
  using (bucket_id = 'family-media' and public.is_family_member(public.storage_family_id(name)));
create policy "media: members upload" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'family-media' and public.is_family_member(public.storage_family_id(name)));
create policy "media: owner deletes" on storage.objects
  for delete to authenticated
  using (bucket_id = 'family-media' and owner = auth.uid());

-- ---------------------------------------------------------------------------
-- Realtime: clients subscribe to new posts and events
-- ---------------------------------------------------------------------------

alter publication supabase_realtime add table public.posts, public.events;
