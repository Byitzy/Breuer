-- Only signed-in users may call the row-level-security helper functions
-- (policies evaluate them as the calling user). Visitors who are not signed
-- in, and direct API callers of the trigger function, get nothing.

revoke execute on function public.is_family_member(uuid) from public, anon;
revoke execute on function public.family_role(uuid) from public, anon;
revoke execute on function public.is_family_admin(uuid) from public, anon;
revoke execute on function public.shares_family_with(uuid) from public, anon;
grant execute on function public.is_family_member(uuid) to authenticated;
grant execute on function public.family_role(uuid) to authenticated;
grant execute on function public.is_family_admin(uuid) to authenticated;
grant execute on function public.shares_family_with(uuid) to authenticated;

-- Trigger function: runs on sign-up only, never called directly.
revoke execute on function public.handle_new_user() from public, anon, authenticated;
