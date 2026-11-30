// Server-readable parts of joint events: the events a person can see, their
// linked families and members, and the schedule. Changes go through the
// joint-event RPCs (supabase/migrations/20261129000002_encryption.sql).

import { supabase } from "./supabase";
import type { JointEvent, JointScheduleItem } from "./types";

export interface EventMember {
  userId: string;
  addedAt: string;
}

export interface EventSummary extends JointEvent {
  /** linked families, in the order they were linked (the creating family first) */
  familyIds: string[];
  /** names of the linked families the caller may read, in the same order */
  familyNames: string[];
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
    sb.from("joint_event_families").select("event_id, family_id").order("linked_at"),
    sb.from("joint_event_members").select("event_id, user_id, added_at").order("added_at"),
  ]);
  const fam = check(families) as { event_id: string; family_id: string }[];
  const mem = check(members) as { event_id: string; user_id: string; added_at: string }[];
  // Anyone who can see an event may read the names of the families linked to it.
  const ids = [...new Set(fam.map((f) => f.family_id))];
  const names = new Map<string, string>();
  if (ids.length) {
    const r = await sb.from("families").select("id, name").in("id", ids);
    for (const f of check(r) as { id: string; name: string }[]) names.set(f.id, f.name);
  }
  return (check(events) as JointEvent[]).map((e) => {
    const familyIds = fam.filter((f) => f.event_id === e.id).map((f) => f.family_id);
    return {
      ...e,
      familyIds,
      familyNames: familyIds.map((id) => names.get(id)).filter((n): n is string => !!n),
      members: mem.filter((m) => m.event_id === e.id).map((m) => ({ userId: m.user_id, addedAt: m.added_at })),
    };
  });
}

let channelSeq = 0;

/**
 * Calls `onChange` whenever a joint event, its members or (with `eventId`)
 * its schedule change on the server. Row-level security decides which rows
 * reach this person. Returns the unsubscribe function.
 */
export function subscribeJointEvents(onChange: () => void, opts: { eventId?: string } = {}): () => void {
  const sb = supabase();
  const name = opts.eventId ? `joint-event-schedule:${opts.eventId}` : "joint-events";
  let channel = sb.channel(`${name}:${++channelSeq}`);
  if (opts.eventId) {
    channel = channel.on(
      "postgres_changes",
      { event: "*", schema: "public", table: "joint_event_schedule", filter: `event_id=eq.${opts.eventId}` },
      () => onChange(),
    );
  } else {
    channel = channel
      .on("postgres_changes", { event: "*", schema: "public", table: "joint_events" }, () => onChange())
      .on("postgres_changes", { event: "*", schema: "public", table: "joint_event_members" }, () => onChange());
  }
  channel.subscribe();
  return () => {
    void sb.removeChannel(channel);
  };
}

/** "Breuer", "Breuer and Klein", "Breuer, Klein and Weiss". */
export function joinNames(names: string[], and: (first: string, last: string) => string): string {
  if (names.length < 2) return names[0] ?? "";
  return and(names.slice(0, -1).join(", "), names[names.length - 1]);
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
