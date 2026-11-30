"use client";

// The "good terms" tracker (docs/CLIENT-PROTOCOL.md, section 9): each
// person's private entries about relatives, encrypted to the audience the
// author picks per entry. Shown only while the family has it on.

import Link from "next/link";
import { useEffect, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { useE2EE } from "@/components/E2EEProvider";
import { LockBadge, LockIcon, e2eeErrorText } from "@/components/e2ee/common";
import { Button, Card, ErrorText, Input, RoleBadge, Spinner, TextArea } from "@/components/ui";
import type { E2EE, TermsEntryView } from "@/lib/crypto/e2ee";
import { MAX_TERMS_NOTE, TERMS_STATUSES, type TermsStatus } from "@/lib/crypto/formats";
import type { TermsAudience } from "@/lib/crypto/server";
import { hebrewDate, parseLocal, shortDate } from "@/lib/dates";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { AUDIENCE_KEY, AUDIENCE_NOTE_KEY, STATUS_KEY, useTermsTracker } from "@/lib/termsTracker";
import { useFamilyPeople, type Person } from "@/lib/useFamilyPeople";

const AUDIENCES: TermsAudience[] = ["self", "pair", "family", "circle"];

export default function TermsPage() {
  const { currentFamilyId } = useApp();
  const { e2ee, status } = useE2EE();
  const { t } = useI18n();
  const familyId = currentFamilyId!;
  const tracker = useTermsTracker(familyId);

  const back = (
    <Link href="/family" className="inline-flex min-h-11 items-center gap-1 self-start font-medium text-muted hover:text-ink">
      {t("tab_family")}
    </Link>
  );

  if (!tracker.loaded || status === "loading" || status === "off") return <Spinner />;
  if (!tracker.enabled) {
    return (
      <div className="flex flex-col gap-4">
        {back}
        <p className="text-muted" data-testid="terms-off">
          {t("terms_off_body")}
        </p>
      </div>
    );
  }
  if (status === "error" || !e2ee) return <ErrorText>{t("e2ee_load_error")}</ErrorText>;
  if (status !== "ready") {
    return (
      <Card className="flex flex-col gap-3">
        <h2 className="flex items-center gap-2 text-xl font-semibold">
          <LockIcon size={20} />
          {t("setup_title")}
        </h2>
        <p className="text-muted">{t("terms_setup_needed")}</p>
        <Link href="/setup" className="inline-flex min-h-11 items-center justify-center rounded-xl bg-accent px-4 font-medium text-accent-ink">
          {t("setup_title")}
        </Link>
      </Card>
    );
  }
  return (
    <div className="flex flex-col gap-4">
      {back}
      <TermsView e2ee={e2ee} familyId={familyId} />
    </div>
  );
}

function TermsView({ e2ee, familyId }: { e2ee: E2EE; familyId: string }) {
  const { session } = useApp();
  const { tick } = useE2EE();
  const { t } = useI18n();
  const me = session!.user.id;
  const { people, nameOf } = useFamilyPeople(familyId);
  const [entries, setEntries] = useState<TermsEntryView[] | null>(null);
  const [error, setError] = useState("");
  const [editing, setEditing] = useState<TermsEntryView | "new" | null>(null);
  const [version, setVersion] = useState(0);

  useEffect(() => {
    let cancelled = false;
    e2ee
      .listTerms(familyId)
      .then((list) => !cancelled && setEntries(list))
      .catch((e) => !cancelled && setError(e2eeErrorText(e, t)));
    return () => {
      cancelled = true;
    };
  }, [e2ee, familyId, tick, version, t]);

  async function remove(entry: TermsEntryView) {
    if (!confirm(t("confirm_delete_terms"))) return;
    setError("");
    try {
      await e2ee.deleteTerms(familyId, entry.id);
      setVersion((v) => v + 1);
    } catch (e) {
      setError(e2eeErrorText(e, t));
    }
  }

  const mine = (entries ?? []).filter((e) => e.author === me);
  const shared = (entries ?? []).filter((e) => e.author !== me);
  const others = people.filter((p) => p.userId !== me);
  const name = (uid: string) => (uid === me ? t("terms_about_you") : nameOf(uid) || t("family_member"));

  return (
    <div className="flex flex-col gap-6">
      <div className="flex flex-col gap-2">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h2 className="text-xl font-semibold">{t("terms_title")}</h2>
          <LockBadge label={t("e2ee_badge")} title={t("e2ee_badge_long")} />
        </div>
        <p className="text-sm text-muted">{t("terms_intro")}</p>
      </div>
      <ErrorText>{error}</ErrorText>

      <section className="flex flex-col gap-3">
        <div className="flex items-center justify-between gap-2">
          <h3 className="text-lg font-semibold">{t("terms_mine")}</h3>
          {!editing && others.length > 0 && <Button onClick={() => setEditing("new")}>{t("terms_add")}</Button>}
        </div>
        {editing && (
          <EntryForm
            e2ee={e2ee}
            familyId={familyId}
            people={others}
            entry={editing === "new" ? null : editing}
            onCancel={() => setEditing(null)}
            onSaved={() => {
              setEditing(null);
              setVersion((v) => v + 1);
            }}
          />
        )}
        {!entries ? (
          <Spinner />
        ) : mine.length === 0 ? (
          <p className="text-muted">{t("terms_none_mine")}</p>
        ) : (
          mine.map((e) => (
            <EntryCard key={e.id} entry={e} title={e.content ? name(e.content.subject_user) : null} testId="terms-mine">
              <div className="flex gap-1">
                {e.content && (
                  <Button variant="ghost" className="min-h-9 px-2 text-sm" onClick={() => setEditing(e)}>
                    {t("edit")}
                  </Button>
                )}
                <Button variant="danger" className="min-h-9 px-2 text-sm" onClick={() => remove(e)}>
                  {t("delete")}
                </Button>
              </div>
            </EntryCard>
          ))
        )}
      </section>

      <section className="flex flex-col gap-3">
        <h3 className="text-lg font-semibold">{t("terms_shared")}</h3>
        {!entries ? (
          <Spinner />
        ) : shared.length === 0 ? (
          <p className="text-muted">{t("terms_none_shared")}</p>
        ) : (
          shared.map((e) => (
            <EntryCard
              key={e.id}
              entry={e}
              title={e.content ? t("terms_by", { author: name(e.author), subject: name(e.content.subject_user) }) : name(e.author)}
              testId="terms-shared"
            />
          ))
        )}
      </section>
    </div>
  );
}

function EntryCard({
  entry,
  title,
  testId,
  children,
}: {
  entry: TermsEntryView;
  title: string | null;
  testId: string;
  children?: React.ReactNode;
}) {
  const { t, locale } = useI18n();
  const c = entry.content;
  return (
    <Card className="flex flex-col gap-2" data-testid={testId}>
      <div className="flex items-start justify-between gap-2">
        <div className="flex min-w-0 flex-col gap-1">
          {title && <p className="font-semibold">{title}</p>}
          {c ? (
            <div className="flex flex-wrap items-center gap-2">
              <RoleBadge label={t(STATUS_KEY[c.status])} />
              <span className="text-sm text-muted">{t(AUDIENCE_KEY[entry.audience])}</span>
            </div>
          ) : (
            <p className="text-sm text-muted">{t("terms_locked")}</p>
          )}
        </div>
        {children}
      </div>
      {c?.note && (
        <p className="whitespace-pre-wrap" dir="auto" data-testid="terms-note">
          {c.note}
        </p>
      )}
      {c?.since && (
        <p className="text-sm text-muted">
          {t("terms_since_value", {
            date: `${shortDate(parseLocal(c.since, true), locale)} · ${hebrewDate(parseLocal(c.since, true), locale)}`,
          })}
        </p>
      )}
    </Card>
  );
}

function EntryForm({
  e2ee,
  familyId,
  people,
  entry,
  onSaved,
  onCancel,
}: {
  e2ee: E2EE;
  familyId: string;
  people: Person[];
  entry: TermsEntryView | null;
  onSaved: () => void;
  onCancel: () => void;
}) {
  const { t, locale } = useI18n();
  const [subject, setSubject] = useState(entry?.content?.subject_user ?? "");
  const [status, setStatus] = useState<TermsStatus>(entry?.content?.status ?? "great");
  const [note, setNote] = useState(entry?.content?.note ?? "");
  const [since, setSince] = useState(entry?.content?.since ?? "");
  const [audience, setAudience] = useState<TermsAudience>(entry?.audience ?? "self");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    try {
      await e2ee.saveTerms(familyId, { id: entry?.id, subject, status, note, since, audience });
      onSaved();
    } catch (err) {
      setError(e2eeErrorText(err, t));
    } finally {
      setBusy(false);
    }
  }

  return (
    <Card>
      <form onSubmit={submit} className="flex flex-col gap-4" data-testid="terms-form">
        <label className="flex flex-col gap-1.5">
          <span className="text-sm font-medium text-muted">{t("terms_person")}</span>
          <select
            required
            value={subject}
            disabled={!!entry}
            onChange={(e) => setSubject(e.target.value)}
            className="min-h-11 rounded-xl border border-line bg-surface px-3 text-ink outline-none focus:border-accent"
          >
            <option value="">{t("terms_choose_person")}</option>
            {people.map((p) => (
              <option key={p.userId} value={p.userId}>
                {p.name || t("family_member")}
              </option>
            ))}
          </select>
        </label>

        <fieldset className="flex flex-col gap-1.5">
          <legend className="mb-1.5 text-sm font-medium text-muted">{t("terms_status")}</legend>
          <div className="flex flex-wrap gap-2">
            {TERMS_STATUSES.map((s) => (
              <Button
                key={s}
                type="button"
                role="radio"
                aria-checked={status === s}
                variant={status === s ? "primary" : "secondary"}
                className="min-h-9"
                onClick={() => setStatus(s)}
              >
                {t(STATUS_KEY[s])}
              </Button>
            ))}
          </div>
        </fieldset>

        <TextArea label={t("terms_note")} rows={3} maxLength={MAX_TERMS_NOTE} dir="auto" value={note} onChange={(e) => setNote(e.target.value)} />
        <div className="flex flex-col gap-1">
          <Input label={t("terms_since")} type="date" value={since} onChange={(e) => setSince(e.target.value)} />
          {since && <p className="text-sm text-muted">{hebrewDate(parseLocal(since, true), locale)}</p>}
        </div>

        <fieldset className="flex flex-col gap-2">
          <legend className="mb-1.5 text-sm font-medium text-muted">{t("terms_audience")}</legend>
          {AUDIENCES.map((a) => (
            <label key={a} className="flex min-h-11 items-start gap-3 rounded-xl border border-line p-3">
              <input
                type="radio"
                name="audience"
                className="mt-1 size-5 accent-[var(--accent)]"
                checked={audience === a}
                onChange={() => setAudience(a)}
              />
              <span className="flex flex-col gap-0.5">
                <span className="font-medium">{t(AUDIENCE_KEY[a])}</span>
                {a !== "circle" && <span className="text-sm text-muted">{t(AUDIENCE_NOTE_KEY[a])}</span>}
              </span>
            </label>
          ))}
          {audience === "circle" && (
            <p role="note" className="rounded-xl border border-danger p-3 text-sm" data-testid="circle-warning">
              {t("audience_circle_warning")}
            </p>
          )}
        </fieldset>

        <ErrorText>{error}</ErrorText>
        <div className="flex justify-end gap-2">
          <Button type="button" variant="ghost" onClick={onCancel}>
            {t("cancel")}
          </Button>
          <Button type="submit" disabled={busy || !subject}>
            {busy ? t("saving") : t("save")}
          </Button>
        </div>
      </form>
    </Card>
  );
}
