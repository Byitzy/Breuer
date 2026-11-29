"use client";

import { useEffect, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { Button, Card, ErrorText, Input, Spinner, TextArea, errorMessage } from "@/components/ui";
import { gregorianHeading, groupByDay, hebrewDate, startOfToday, timeOfDay } from "@/lib/dates";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { supabase } from "@/lib/supabase";
import { canCreateEvents, isAdmin, type FamilyEvent } from "@/lib/types";

export default function CalendarPage() {
  const { session, currentFamilyId, currentRole } = useApp();
  const familyId = currentFamilyId!;
  const me = session!.user.id;
  const [events, setEvents] = useState<FamilyEvent[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [adding, setAdding] = useState(false);
  const { t, locale } = useI18n();

  const [version, setVersion] = useState(0);
  const reload = () => setVersion((v) => v + 1);

  // The page remounts when the family changes (keyed in the layout), so loading starts true.
  useEffect(() => {
    let cancelled = false;
    supabase()
      .from("events")
      .select("*")
      .eq("family_id", familyId)
      .gte("starts_at", startOfToday().toISOString())
      .order("starts_at")
      .limit(200)
      .then(({ data, error }) => {
        if (cancelled) return;
        if (error) setError(errorMessage(error));
        else setEvents((data ?? []) as FamilyEvent[]);
        setLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [familyId, version]);

  async function remove(ev: FamilyEvent) {
    if (!confirm(t("confirm_delete_event", { title: ev.title }))) return;
    const { error } = await supabase().from("events").delete().eq("id", ev.id);
    if (error) setError(errorMessage(error));
    else setEvents((prev) => prev.filter((x) => x.id !== ev.id));
  }

  const groups = groupByDay(events, (e) => new Date(e.starts_at));

  return (
    <div className="flex flex-col gap-4">
      <div className="flex items-center justify-between">
        <h2 className="text-xl font-semibold">{t("coming_up")}</h2>
        {canCreateEvents(currentRole) && !adding && <Button onClick={() => setAdding(true)}>{t("new_event")}</Button>}
      </div>

      {adding && (
        <EventForm
          familyId={familyId}
          onCancel={() => setAdding(false)}
          onSaved={() => {
            setAdding(false);
            reload();
          }}
        />
      )}

      <ErrorText>{error}</ErrorText>

      {loading ? (
        <Spinner />
      ) : groups.length === 0 ? (
        <p className="py-10 text-center text-muted">{t("nothing_on_calendar")}</p>
      ) : (
        groups.map(({ day, items }) => (
          <section key={day.toISOString()} className="flex flex-col gap-2">
            <h3 className="flex flex-wrap items-baseline gap-x-2 px-1">
              <span className="font-semibold">{gregorianHeading(day, locale)}</span>
              <span className="text-sm text-muted">· {hebrewDate(day, locale)}</span>
            </h3>
            {items.map((ev) => (
              <Card key={ev.id} className="flex items-start justify-between gap-3">
                <div className="flex flex-col gap-1">
                  <p className="font-semibold">{ev.title}</p>
                  <p className="text-sm text-muted">
                    {ev.all_day
                      ? t("all_day")
                      : `${timeOfDay(new Date(ev.starts_at), locale)}${ev.ends_at ? ` – ${timeOfDay(new Date(ev.ends_at), locale)}` : ""}`}
                    {ev.location && ` · ${ev.location}`}
                  </p>
                  {ev.description && <p className="whitespace-pre-wrap text-sm">{ev.description}</p>}
                </div>
                {(ev.created_by === me || isAdmin(currentRole)) && (
                  <Button variant="danger" className="min-h-9 px-2 text-sm" onClick={() => remove(ev)}>
                    {t("delete")}
                  </Button>
                )}
              </Card>
            ))}
          </section>
        ))
      )}
    </div>
  );
}

/** Value for <input type="datetime-local"> / "date" in local time. */
function localInput(d: Date, dateOnly = false) {
  const p = (n: number) => String(n).padStart(2, "0");
  const date = `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
  return dateOnly ? date : `${date}T${p(d.getHours())}:${p(d.getMinutes())}`;
}

function parseLocal(value: string, dateOnly: boolean): Date {
  // new Date("YYYY-MM-DD") would be UTC; add a time so it's parsed as local.
  return new Date(dateOnly ? `${value}T00:00` : value);
}

function EventForm({ familyId, onSaved, onCancel }: { familyId: string; onSaved: () => void; onCancel: () => void }) {
  const tomorrow6pm = new Date(startOfToday().getTime() + 86400000 + 18 * 3600000);
  const [title, setTitle] = useState("");
  const [allDay, setAllDay] = useState(false);
  const [start, setStart] = useState(localInput(tomorrow6pm));
  const [end, setEnd] = useState("");
  const [location, setLocation] = useState("");
  const [description, setDescription] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const { t, locale } = useI18n();

  function toggleAllDay(v: boolean) {
    setAllDay(v);
    if (start) setStart(localInput(parseLocal(start, allDay), v));
    if (end) setEnd(localInput(parseLocal(end, allDay), v));
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setError("");
    const s = parseLocal(start, allDay);
    const en = end ? parseLocal(end, allDay) : null;
    if (en && en < s) return setError(t("end_before_start"));
    setBusy(true);
    const { error } = await supabase().from("events").insert({
      family_id: familyId,
      title: title.trim(),
      all_day: allDay,
      starts_at: s.toISOString(),
      ends_at: en?.toISOString() ?? null,
      location: location.trim(),
      description: description.trim(),
    });
    setBusy(false);
    if (error) setError(errorMessage(error));
    else onSaved();
  }

  return (
    <Card>
      <form onSubmit={submit} className="flex flex-col gap-3">
        <Input label={t("event_what")} required maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} placeholder={t("event_title_ph")} />
        <label className="flex min-h-11 items-center gap-3">
          <input type="checkbox" className="size-5 accent-[var(--accent)]" checked={allDay} onChange={(e) => toggleAllDay(e.target.checked)} />
          <span>{t("all_day")}</span>
        </label>
        <div className="grid gap-3 sm:grid-cols-2">
          <Input label={t("event_starts")} type={allDay ? "date" : "datetime-local"} required value={start} onChange={(e) => setStart(e.target.value)} />
          <Input label={t("event_ends")} type={allDay ? "date" : "datetime-local"} value={end} onChange={(e) => setEnd(e.target.value)} />
        </div>
        {start && <p className="-mt-1 text-sm text-muted">{hebrewDate(parseLocal(start, allDay), locale)}</p>}
        <Input label={t("event_where")} value={location} onChange={(e) => setLocation(e.target.value)} />
        <TextArea label={t("event_details")} rows={3} value={description} onChange={(e) => setDescription(e.target.value)} />
        <ErrorText>{error}</ErrorText>
        <div className="flex justify-end gap-2">
          <Button type="button" variant="ghost" onClick={onCancel}>
            {t("cancel")}
          </Button>
          <Button type="submit" disabled={busy || !title.trim() || !start}>
            {busy ? t("saving") : t("save_event")}
          </Button>
        </div>
      </form>
    </Card>
  );
}
