"use client";

// Joint events (docs/CLIENT-PROTOCOL.md, section 8): events two families
// share, with a server-readable schedule and an end-to-end encrypted feed.
// No chat on the web.

import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { useCallback, useEffect, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { useE2EE } from "@/components/E2EEProvider";
import { EncryptedFeed } from "@/components/EncryptedFeed";
import { LockIcon } from "@/components/e2ee/common";
import { Button, Card, ErrorText, Input, RoleBadge, Spinner, TextArea, errorMessage } from "@/components/ui";
import { eventScope } from "@/lib/crypto/e2ee";
import { gregorianHeading, groupByDay, hebrewDate, localInput, parseLocal, shortDate, startOfToday, timeOfDay } from "@/lib/dates";
import { useI18n } from "@/lib/i18n/I18nProvider";
import {
  LINK_CODE_DAYS,
  acceptJointEventLink,
  archiveJointEvent,
  createJointEvent,
  createJointEventLink,
  joinJointEvent,
  joinNames,
  leaveJointEvent,
  loadEvents,
  loadNames,
  loadSchedule,
  removeJointEventMember,
  subscribeJointEvents,
  type EventSummary,
} from "@/lib/jointEvents";
import { supabase } from "@/lib/supabase";
import type { JointScheduleItem, Membership } from "@/lib/types";

/** The Events tab: the list, or one event when the URL has `?id=`. */
export function EventsView() {
  const id = useSearchParams().get("id");
  const [events, setEvents] = useState<EventSummary[] | null>(null);
  const [error, setError] = useState("");
  const [version, setVersion] = useState(0);
  const reload = useCallback(() => setVersion((v) => v + 1), []);

  // Reload on every change and whenever another event is opened (e.g. right after creating or linking it).
  useEffect(() => {
    let cancelled = false;
    loadEvents()
      .then((e) => !cancelled && setEvents(e))
      .catch((e) => !cancelled && setError(errorMessage(e)));
    return () => {
      cancelled = true;
    };
  }, [version, id]);

  // Events, their members and archiving change on other devices too.
  useEffect(() => subscribeJointEvents(reload), [reload]);

  if (!events) return error ? <ErrorText>{error}</ErrorText> : <Spinner />;
  if (id) return <EventDetail key={id} event={events.find((e) => e.id === id) ?? null} reload={reload} />;
  return <EventList events={events} error={error} />;
}

// ---------------------------------------------------------------------------
// List, create, link with a code
// ---------------------------------------------------------------------------

function EventList({ events, error }: { events: EventSummary[]; error: string }) {
  const { session, memberships, currentFamilyId } = useApp();
  const { t } = useI18n();
  const me = session!.user.id;
  const adminFamilies = memberships.filter((m) => m.role === "admin");
  const [mode, setMode] = useState<"none" | "create" | "link">("none");

  return (
    <div className="flex flex-col gap-4">
      <div className="flex flex-col gap-1">
        <h2 className="text-xl font-semibold">{t("events_title")}</h2>
        <p className="text-sm text-muted">{t("events_intro")}</p>
      </div>

      {adminFamilies.length > 0 && mode === "none" && (
        <div className="flex flex-wrap gap-2">
          <Button onClick={() => setMode("create")}>{t("event_create")}</Button>
          <Button variant="secondary" onClick={() => setMode("link")}>
            {t("event_link_title")}
          </Button>
        </div>
      )}
      {mode === "create" && (
        <CreateEventForm families={adminFamilies} defaultFamily={currentFamilyId} onCancel={() => setMode("none")} />
      )}
      {mode === "link" && <LinkEventForm families={adminFamilies} defaultFamily={currentFamilyId} onCancel={() => setMode("none")} />}

      <ErrorText>{error}</ErrorText>
      {events.length === 0 ? (
        <p className="py-10 text-center text-muted">{t("events_none")}</p>
      ) : (
        events.map((e) => {
          const joined = e.members.some((m) => m.userId === me);
          return (
            <Link key={e.id} href={`/events?id=${e.id}`} data-testid="event-row" className="block">
              <Card className="flex items-center justify-between gap-3 hover:border-accent">
                <div className="flex min-w-0 flex-col gap-1">
                  <p className="truncate font-semibold" dir="auto">
                    {e.title}
                  </p>
                  <p className="text-sm text-muted" dir="auto" data-testid="event-families">
                    <FamilyNames event={e} />
                  </p>
                </div>
                <div className="flex shrink-0 gap-1">
                  {joined && <RoleBadge label={t("event_joined_badge")} />}
                  {e.status === "archived" && <RoleBadge label={t("event_archived_badge")} />}
                </div>
              </Card>
            </Link>
          );
        })
      )}
    </div>
  );
}

function FamilySelect({ families, value, onChange }: { families: Membership[]; value: string; onChange: (v: string) => void }) {
  const { t } = useI18n();
  if (families.length < 2) return null;
  return (
    <label className="flex flex-col gap-1.5">
      <span className="text-sm font-medium text-muted">{t("event_for_family")}</span>
      <select
        value={value}
        onChange={(e) => onChange(e.target.value)}
        className="min-h-11 rounded-xl border border-line bg-surface px-3 text-ink outline-none focus:border-accent"
      >
        {families.map((m) => (
          <option key={m.family_id} value={m.family_id}>
            {m.families.name}
          </option>
        ))}
      </select>
    </label>
  );
}

function CreateEventForm({ families, defaultFamily, onCancel }: { families: Membership[]; defaultFamily: string | null; onCancel: () => void }) {
  const { t } = useI18n();
  const router = useRouter();
  const [title, setTitle] = useState("");
  const [family, setFamily] = useState(families.find((f) => f.family_id === defaultFamily)?.family_id ?? families[0].family_id);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      const id = await createJointEvent(family, title);
      router.push(`/events?id=${id}`);
    } catch (err) {
      setError(errorMessage(err));
      setBusy(false);
    }
  }

  return (
    <Card>
      <form onSubmit={submit} className="flex flex-col gap-3">
        <Input label={t("event_name")} required maxLength={200} value={title} dir="auto" placeholder={t("event_name_ph")} onChange={(e) => setTitle(e.target.value)} />
        <FamilySelect families={families} value={family} onChange={setFamily} />
        <ErrorText>{error}</ErrorText>
        <div className="flex justify-end gap-2">
          <Button type="button" variant="ghost" onClick={onCancel}>
            {t("cancel")}
          </Button>
          <Button type="submit" disabled={busy || !title.trim()}>
            {busy ? t("creating") : t("event_create_button")}
          </Button>
        </div>
      </form>
    </Card>
  );
}

function LinkEventForm({ families, defaultFamily, onCancel }: { families: Membership[]; defaultFamily: string | null; onCancel: () => void }) {
  const { t } = useI18n();
  const router = useRouter();
  const [code, setCode] = useState("");
  const [family, setFamily] = useState(families.find((f) => f.family_id === defaultFamily)?.family_id ?? families[0].family_id);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      const id = await acceptJointEventLink(code, family);
      router.push(`/events?id=${id}`);
    } catch (err) {
      setError(errorMessage(err));
      setBusy(false);
    }
  }

  return (
    <Card>
      <form onSubmit={submit} className="flex flex-col gap-3">
        <p className="text-sm text-muted">{t("event_link_body")}</p>
        <Input
          label={t("event_link_code")}
          required
          dir="ltr"
          autoCapitalize="characters"
          autoComplete="off"
          maxLength={12}
          value={code}
          onChange={(e) => setCode(e.target.value.toUpperCase())}
          className="font-mono tracking-widest"
        />
        <FamilySelect families={families} value={family} onChange={setFamily} />
        <ErrorText>{error}</ErrorText>
        <div className="flex justify-end gap-2">
          <Button type="button" variant="ghost" onClick={onCancel}>
            {t("cancel")}
          </Button>
          <Button type="submit" disabled={busy || code.trim().length < 8}>
            {busy ? t("event_linking") : t("event_link_button")}
          </Button>
        </div>
      </form>
    </Card>
  );
}

// ---------------------------------------------------------------------------
// One event: members, admin actions, schedule, encrypted feed
// ---------------------------------------------------------------------------

function EventDetail({ event, reload }: { event: EventSummary | null; reload: () => void }) {
  const { session, memberships } = useApp();
  const { e2ee, status } = useE2EE();
  const { t } = useI18n();
  const me = session!.user.id;
  const [names, setNames] = useState<Map<string, string>>(new Map());
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);

  const memberIds = event?.members.map((m) => m.userId).join(",") ?? "";
  const loadMemberNames = useCallback(() => {
    loadNames(memberIds ? memberIds.split(",") : [])
      .then(setNames)
      .catch(() => undefined);
  }, [memberIds]);
  useEffect(loadMemberNames, [loadMemberNames]);

  if (!event) {
    return (
      <div className="flex flex-col gap-4">
        <BackLink />
        <p className="text-muted">{t("event_not_found")}</p>
      </div>
    );
  }

  const ev = event;
  const archived = ev.status === "archived";
  const joined = ev.members.some((m) => m.userId === me);
  const myLinked = memberships.filter((m) => ev.familyIds.includes(m.family_id));
  const linkedAdmin = myLinked.some((m) => m.role === "admin");
  const canEditSchedule = !archived && joined && myLinked.some((m) => m.role === "admin" || m.role === "adult");
  const nameOf = (uid: string) => (uid === me ? null : names.get(uid) || null);

  async function act(fn: () => Promise<unknown>, after?: () => Promise<unknown> | void) {
    setBusy(true);
    setError("");
    try {
      await fn();
      await after?.();
      reload();
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  }

  const syncFeed = () => e2ee?.syncEvent(ev.id).then(() => undefined);

  return (
    <div className="flex flex-col gap-5">
      <BackLink />
      <div className="flex flex-col gap-2">
        <div className="flex flex-wrap items-center gap-2">
          <h2 className="text-xl font-semibold" dir="auto" data-testid="event-title">
            {ev.title}
          </h2>
          {archived && <RoleBadge label={t("event_archived_badge")} />}
        </div>
        <p className="text-sm text-muted">
          <span data-testid="event-families">
            <FamilyNames event={ev} />
          </span>
          {" · "}
          {t("event_your_families", { names: myLinked.map((m) => m.families.name).join(", ") })}
        </p>
        {archived && (
          <p className="rounded-xl bg-accent-soft p-3 text-sm" data-testid="event-archived">
            {t("err_archived")}
          </p>
        )}
        <div className="flex flex-wrap gap-2">
          {!joined && !archived && myLinked.length > 0 && (
            <Button disabled={busy} onClick={() => act(() => joinJointEvent(ev.id), syncFeed)}>
              {t("event_join")}
            </Button>
          )}
          {joined && (
            <Button
              variant="secondary"
              disabled={busy}
              onClick={() => confirm(t("confirm_event_leave")) && act(() => leaveJointEvent(ev.id), syncFeed)}
            >
              {t("event_leave")}
            </Button>
          )}
          {linkedAdmin && !archived && (
            <Button
              variant="danger"
              disabled={busy}
              onClick={() => confirm(t("confirm_event_archive")) && act(() => archiveJointEvent(ev.id))}
            >
              {t("event_archive")}
            </Button>
          )}
        </div>
        <ErrorText>{error}</ErrorText>
      </div>

      {linkedAdmin && !archived && <ShareCode eventId={ev.id} />}

      <section className="flex flex-col gap-3">
        <h3 className="text-lg font-semibold">{t("members")}</h3>
        <Card className="divide-y divide-line p-0" data-testid="event-members">
          {ev.members.map((m) => (
            <div key={m.userId} className="flex min-h-14 items-center justify-between gap-3 px-4 py-2">
              <span className="font-medium">
                {m.userId === me ? (
                  <>
                    {names.get(me) || t("family_member")}
                    <span className="text-muted"> {t("you_suffix")}</span>
                  </>
                ) : (
                  names.get(m.userId) || t("event_member_other")
                )}
              </span>
              {linkedAdmin && m.userId !== me && (
                <Button
                  variant="danger"
                  className="min-h-9 px-2 text-sm"
                  disabled={busy}
                  onClick={() =>
                    confirm(t("confirm_event_remove_member", { name: names.get(m.userId) || t("event_member_other") })) &&
                    act(() => removeJointEventMember(ev.id, m.userId))
                  }
                >
                  {t("remove")}
                </Button>
              )}
            </div>
          ))}
        </Card>
      </section>

      <Schedule eventId={ev.id} canEdit={canEditSchedule} />

      <section className="flex flex-col gap-3">
        <h3 className="flex items-center gap-2 text-lg font-semibold">
          <LockIcon />
          {t("event_feed_title")}
        </h3>
        {!joined ? (
          <p className="text-muted">{t("event_join_prompt")}</p>
        ) : status === "loading" || status === "off" ? (
          <Spinner />
        ) : status !== "ready" || !e2ee ? (
          <Card className="flex flex-col gap-3">
            <p className="text-muted">{t("feed_setup_needed")}</p>
            <Link href="/setup" className="inline-flex min-h-11 items-center justify-center rounded-xl bg-accent px-4 font-medium text-accent-ink">
              {t("setup_title")}
            </Link>
          </Card>
        ) : (
          <EncryptedFeed
            e2ee={e2ee}
            scope={eventScope(ev.id)}
            kind="event"
            nameOf={nameOf}
            onUnknownAuthor={loadMemberNames}
            canDelete={(p) => p.author === me || linkedAdmin}
            readOnly={archived}
          />
        )}
      </section>
    </div>
  );
}

/** The linked families by name ("Breuer and Klein"); the count while some name cannot be read. */
function FamilyNames({ event }: { event: EventSummary }) {
  const { t } = useI18n();
  if (!event.familyNames.length || event.familyNames.length < event.familyIds.length) {
    return <>{t("event_families_count", { n: event.familyIds.length })}</>;
  }
  return <>{joinNames(event.familyNames, (first, last) => t("names_and", { first, last }))}</>;
}

function BackLink() {
  const { t, rtl } = useI18n();
  return (
    <Link href="/events" className="inline-flex min-h-11 items-center gap-1 self-start font-medium text-muted hover:text-ink">
      <span aria-hidden="true">{rtl ? "→" : "←"}</span>
      {t("event_back")}
    </Link>
  );
}

function ShareCode({ eventId }: { eventId: string }) {
  const { t, locale } = useI18n();
  const [code, setCode] = useState<{ code: string; expires: Date } | null>(null);
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState(false);
  const [error, setError] = useState("");

  async function create() {
    setBusy(true);
    setError("");
    setCopied(false);
    try {
      const c = await createJointEventLink(eventId);
      setCode({ code: c, expires: new Date(Date.now() + LINK_CODE_DAYS * 86_400_000) });
    } catch (e) {
      setError(errorMessage(e));
    } finally {
      setBusy(false);
    }
  }

  async function share() {
    if (!code) return;
    if (navigator.share) {
      try {
        await navigator.share({ text: t("event_share_text", { code: code.code }) });
        return;
      } catch {
        /* cancelled: fall back to copying */
      }
    }
    await navigator.clipboard.writeText(code.code);
    setCopied(true);
  }

  return (
    <Card className="flex flex-col gap-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="font-semibold">{t("event_share_code")}</h3>
        <Button variant="secondary" onClick={create} disabled={busy}>
          {busy ? t("creating") : t("create_code")}
        </Button>
      </div>
      {code && (
        <div className="flex flex-col items-center gap-2 rounded-xl bg-accent-soft p-4 text-center">
          <p dir="ltr" className="font-mono text-3xl font-semibold tracking-[0.3em]" data-testid="event-link-code">
            {code.code}
          </p>
          <p className="text-sm text-muted">{t("event_share_code_body", { date: shortDate(code.expires, locale) })}</p>
          <Button variant="secondary" onClick={share}>
            {copied ? t("copied") : t("share_code")}
          </Button>
        </div>
      )}
      <ErrorText>{error}</ErrorText>
    </Card>
  );
}

// ---------------------------------------------------------------------------
// Schedule (server-readable, shown with Hebrew dates like the calendar)
// ---------------------------------------------------------------------------

function Schedule({ eventId, canEdit }: { eventId: string; canEdit: boolean }) {
  const { t, locale } = useI18n();
  const [items, setItems] = useState<JointScheduleItem[] | null>(null);
  const [error, setError] = useState("");
  const [editing, setEditing] = useState<JointScheduleItem | "new" | null>(null);
  const [version, setVersion] = useState(0);

  useEffect(() => {
    let cancelled = false;
    loadSchedule(eventId)
      .then((s) => !cancelled && setItems(s))
      .catch((e) => !cancelled && setError(errorMessage(e)));
    return () => {
      cancelled = true;
    };
  }, [eventId, version]);

  useEffect(() => subscribeJointEvents(() => setVersion((v) => v + 1), { eventId }), [eventId]);

  async function remove(item: JointScheduleItem) {
    if (!confirm(t("confirm_delete_event", { title: item.title }))) return;
    const { error } = await supabase().from("joint_event_schedule").delete().eq("id", item.id);
    if (error) setError(errorMessage(error));
    else setVersion((v) => v + 1);
  }

  const groups = groupByDay(items ?? [], (i) => new Date(i.starts_at));

  return (
    <section className="flex flex-col gap-3">
      <div className="flex items-center justify-between">
        <h3 className="text-lg font-semibold">{t("event_schedule")}</h3>
        {canEdit && !editing && <Button onClick={() => setEditing("new")}>{t("event_schedule_add")}</Button>}
      </div>
      {editing && (
        <ScheduleForm
          eventId={eventId}
          item={editing === "new" ? null : editing}
          onCancel={() => setEditing(null)}
          onSaved={() => {
            setEditing(null);
            setVersion((v) => v + 1);
          }}
        />
      )}
      <ErrorText>{error}</ErrorText>
      {!items ? (
        <Spinner />
      ) : groups.length === 0 ? (
        <p className="text-muted">{t("event_schedule_none")}</p>
      ) : (
        groups.map(({ day, items: dayItems }) => (
          <div key={day.toISOString()} className="flex flex-col gap-2">
            <h4 className="flex flex-wrap items-baseline gap-x-2 px-1">
              <span className="font-semibold">{gregorianHeading(day, locale)}</span>
              <span className="text-sm text-muted">· {hebrewDate(day, locale)}</span>
            </h4>
            {dayItems.map((it) => (
              <Card key={it.id} className="flex items-start justify-between gap-3" data-testid="schedule-item">
                <div className="flex flex-col gap-1">
                  <p className="font-semibold" dir="auto">
                    {it.title}
                  </p>
                  <p className="text-sm text-muted">
                    {timeOfDay(new Date(it.starts_at), locale)}
                    {it.ends_at ? ` – ${timeOfDay(new Date(it.ends_at), locale)}` : ""}
                    {it.location && <span dir="auto">{` · ${it.location}`}</span>}
                  </p>
                  {it.notes && (
                    <p className="whitespace-pre-wrap text-sm" dir="auto">
                      {it.notes}
                    </p>
                  )}
                </div>
                {canEdit && (
                  <div className="flex shrink-0 gap-1">
                    <Button variant="ghost" className="min-h-9 px-2 text-sm" onClick={() => setEditing(it)}>
                      {t("edit")}
                    </Button>
                    <Button variant="danger" className="min-h-9 px-2 text-sm" onClick={() => remove(it)}>
                      {t("delete")}
                    </Button>
                  </div>
                )}
              </Card>
            ))}
          </div>
        ))
      )}
    </section>
  );
}

function ScheduleForm({
  eventId,
  item,
  onSaved,
  onCancel,
}: {
  eventId: string;
  item: JointScheduleItem | null;
  onSaved: () => void;
  onCancel: () => void;
}) {
  const { t, locale } = useI18n();
  const defaultStart = new Date(startOfToday().getTime() + 86400000 + 18 * 3600000);
  const [title, setTitle] = useState(item?.title ?? "");
  const [start, setStart] = useState(localInput(item ? new Date(item.starts_at) : defaultStart));
  const [end, setEnd] = useState(item?.ends_at ? localInput(new Date(item.ends_at)) : "");
  const [location, setLocation] = useState(item?.location ?? "");
  const [notes, setNotes] = useState(item?.notes ?? "");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setError("");
    const s = parseLocal(start, false);
    const en = end ? parseLocal(end, false) : null;
    if (en && en < s) return setError(t("end_before_start"));
    setBusy(true);
    const fields = {
      title: title.trim(),
      starts_at: s.toISOString(),
      ends_at: en?.toISOString() ?? null,
      location: location.trim(),
      notes: notes.trim(),
    };
    const sb = supabase();
    const { error } = item
      ? await sb.from("joint_event_schedule").update(fields).eq("id", item.id)
      : await sb.from("joint_event_schedule").insert({ event_id: eventId, ...fields });
    setBusy(false);
    if (error) setError(errorMessage(error));
    else onSaved();
  }

  return (
    <Card>
      <form onSubmit={submit} className="flex flex-col gap-3">
        <Input label={t("event_what")} required maxLength={200} dir="auto" value={title} onChange={(e) => setTitle(e.target.value)} placeholder={t("schedule_title_ph")} />
        <div className="grid gap-3 sm:grid-cols-2">
          <Input label={t("event_starts")} type="datetime-local" required value={start} onChange={(e) => setStart(e.target.value)} />
          <Input label={t("event_ends")} type="datetime-local" value={end} onChange={(e) => setEnd(e.target.value)} />
        </div>
        {start && <p className="-mt-1 text-sm text-muted">{hebrewDate(parseLocal(start, false), locale)}</p>}
        <Input label={t("event_where")} maxLength={500} dir="auto" value={location} onChange={(e) => setLocation(e.target.value)} />
        <TextArea label={t("event_notes")} rows={3} maxLength={5000} dir="auto" value={notes} onChange={(e) => setNotes(e.target.value)} />
        <ErrorText>{error}</ErrorText>
        <div className="flex justify-end gap-2">
          <Button type="button" variant="ghost" onClick={onCancel}>
            {t("cancel")}
          </Button>
          <Button type="submit" disabled={busy || !title.trim() || !start}>
            {busy ? t("saving") : t("save")}
          </Button>
        </div>
      </form>
    </Card>
  );
}
