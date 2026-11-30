// Server-readable parts of joint events: the events a person can see, their
// linked families and members, and the schedule. Changes go through the
// joint-event RPCs (supabase/migrations/20261129000002_encryption.sql).

import { supabase } from "@/lib/supabase";
import type { JointEvent, JointScheduleItem } from "@/lib/types";

export interface EventMember {
  userId: string;
  addedAt: string;
}

export interface EventSummary extends JointEvent {
  familyIds: string[];
  members: EventMember[];
}

function check<T>(r: { data: T | null; error: unknown }): T {
  if (r.error) throw r.error;
  return (r.data ?? []) as T;
}

/** Every joint event the signed-in person can see (a member, or in a linked family), newest first. */
export async function loadEvents(): Promise<EventSummary[]> {
  const sb = supabase();
  const [events, families, members] = await Promise.all([
    sb.from("joint_events").select("id, title, status, created_by_family, created_at").order("created_at", { ascending: false }),
    sb.from("joint_event_families").select("event_id, family_id"),
    sb.from("joint_event_members").select("event_id, user_id, added_at").order("added_at"),
  ]);
  const fam = check(families) as { event_id: string; family_id: string }[];
  const mem = check(members) as { event_id: string; user_id: string; added_at: string }[];
  return (check(events) as JointEvent[]).map((e) => ({
    ...e,
    familyIds: fam.filter((f) => f.event_id === e.id).map((f) => f.family_id),
    members: mem.filter((m) => m.event_id === e.id).map((m) => ({ userId: m.user_id, addedAt: m.added_at })),
  }));
}

export async function loadSchedule(eventId: string): Promise<JointScheduleItem[]> {
  const r = await supabase().from("joint_event_schedule").select("*").eq("event_id", eventId).order("starts_at");
  return check(r) as JointScheduleItem[];
}

/** Display names of people the caller may see (shared family or group). */
export async function loadNames(userIds: string[]): Promise<Map<string, string>> {
  if (!userIds.length) return new Map();
  const r = await supabase().from("profiles").select("id, display_name").in("id", userIds);
  return new Map((check(r) as { id: string; display_name: string }[]).map((p) => [p.id, p.display_name]));
}

async function call<T>(fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase().rpc(fn, args);
  if (error) throw error;
  return data as T;
}

export const createJointEvent = (familyId: string, title: string) =>
  call<string>("create_joint_event", { fid: familyId, event_title: title.trim() });
export const createJointEventLink = (eventId: string) => call<string>("create_joint_event_link", { eid: eventId });
export const acceptJointEventLink = (code: string, familyId: string) =>
  call<string>("accept_joint_event_link", { link_code: code.trim().toUpperCase(), fid: familyId });
export const joinJointEvent = (eventId: string) => call<null>("join_joint_event", { eid: eventId });
export const leaveJointEvent = (eventId: string) => call<null>("leave_joint_event", { eid: eventId });
export const removeJointEventMember = (eventId: string, userId: string) =>
  call<null>("remove_joint_event_member", { eid: eventId, member: userId });
export const archiveJointEvent = (eventId: string) => call<null>("archive_joint_event", { eid: eventId });

/** Link codes last 14 days (the table default). */
export const LINK_CODE_DAYS = 14;
