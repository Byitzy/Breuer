-- Follow-ups found while building joint events on the web (step 6).

-- 1. Admins of a family linked to a joint event may remove other people's
--    posts (and their encrypted photos) in that event's feed, the same way a
--    family admin can in the family feed. Both the message-delete policy and
--    the encrypted-media delete policy use this helper.
create or replace function public.is_group_family_admin(gid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.mls_groups g
    where g.id = gid
      and (
        (g.kind = 'family' and public.is_family_admin(g.family_id))
        or (g.kind = 'event_feed' and public.is_linked_family_admin(g.joint_event_id))
      )
  );
$$;

-- 2. People who can see a joint event may see the names of the families
--    linked to it (for example "Breuer and Klein"), nothing else about them.
create or replace function public.shares_joint_event_with_family(fid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.joint_event_families jf
    where jf.family_id = fid and public.can_see_joint_event(jf.event_id)
  );
$$;
revoke execute on function public.shares_joint_event_with_family(uuid) from public, anon;
grant execute on function public.shares_joint_event_with_family(uuid) to authenticated;

create policy "families: names visible to people sharing a joint event" on public.families
  for select to authenticated using (public.shares_joint_event_with_family(id));
