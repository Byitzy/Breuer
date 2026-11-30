-- New chats, people joining or leaving chats and events, and schedule edits
-- reach the apps immediately. Row-level security still decides which rows
-- each person receives.
alter publication supabase_realtime add table
  public.chats,
  public.chat_members,
  public.joint_events,
  public.joint_event_members,
  public.joint_event_schedule;
