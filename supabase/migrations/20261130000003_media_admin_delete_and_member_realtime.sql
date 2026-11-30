-- Follow-ups found while building the web client (steps 3 and 4).

-- 1. A family admin who removes someone else's feed post must also be able to
--    remove that post's encrypted photo files in the family group's folder.
create policy "encrypted media: family admins delete" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'encrypted-media'
    and public.is_group_family_admin(public.storage_group_id(name))
  );

-- 2. Devices reconcile group membership as soon as someone joins or leaves,
--    instead of waiting for the once-a-minute check.
alter publication supabase_realtime add table public.group_members;
