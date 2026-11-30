"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { useApp } from "@/components/AppProvider";
import { DevicesSection } from "@/components/e2ee/DevicesSection";
import { Button, Card, ErrorText, Input, RoleBadge, Spinner, errorMessage } from "@/components/ui";
import { shortDate } from "@/lib/dates";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { LOCALES, LOCALE_NAMES } from "@/lib/i18n/strings";
import { supabase } from "@/lib/supabase";
import { setTermsTracker, useTermsTracker } from "@/lib/termsTracker";
import { isAdmin, type Invite, type Role } from "@/lib/types";
import { useFamilyPeople } from "@/lib/useFamilyPeople";

const ROLE_KEY = { admin: "role_admin", adult: "role_adult", child: "role_child" } as const;

export default function FamilyPage() {
  const { session, profile, memberships, currentFamilyId, currentRole, refresh, signOut } = useApp();
  const { t, locale, setLocale } = useI18n();
  const router = useRouter();
  const familyId = currentFamilyId!;
  const me = session!.user.id;
  const family = memberships.find((m) => m.family_id === familyId)?.families;
  const { people, loaded, reload } = useFamilyPeople(familyId);

  const [nameDraft, setName] = useState<string | null>(null);
  const name = nameDraft ?? profile?.display_name ?? "";
  const [savingName, setSavingName] = useState(false);
  const [error, setError] = useState("");

  async function saveName(e: React.FormEvent) {
    e.preventDefault();
    setSavingName(true);
    setError("");
    const { error } = await supabase().from("profiles").update({ display_name: name.trim() }).eq("id", me);
    setSavingName(false);
    if (error) return setError(errorMessage(error));
    await Promise.all([refresh(), reload()]);
    setName(null);
  }

  async function leave() {
    if (!confirm(t("confirm_leave", { family: family?.name ?? "" }))) return;
    const { error } = await supabase().from("family_members").delete().eq("family_id", familyId).eq("user_id", me);
    if (error) return setError(errorMessage(error));
    await refresh();
    router.replace("/");
  }

  return (
    <div className="flex flex-col gap-6">
      <section className="flex flex-col gap-3">
        <h2 className="text-xl font-semibold">{t("members")}</h2>
        {!loaded ? (
          <Spinner />
        ) : (
          <Card className="divide-y divide-line p-0">
            {people.map((p) => (
              <div key={p.userId} className="flex min-h-14 items-center justify-between gap-3 px-4 py-2">
                <span className="font-medium">
                  {p.name || t("family_member")}
                  {p.userId === me && <span className="text-muted"> {t("you_suffix")}</span>}
                </span>
                <RoleBadge label={t(ROLE_KEY[p.role])} />
              </div>
            ))}
          </Card>
        )}
      </section>

      {isAdmin(currentRole) && <InviteSection familyId={familyId} />}

      <TermsTrackerSection familyId={familyId} admin={isAdmin(currentRole)} />

      <DevicesSection />

      <section className="flex flex-col gap-3">
        <h2 className="text-lg font-semibold">{t("my_profile")}</h2>
        <Card className="flex flex-col gap-4">
          <form onSubmit={saveName} className="flex items-end gap-2">
            <div className="flex-1">
              <Input label={t("display_name")} value={name} maxLength={80} onChange={(e) => setName(e.target.value)} />
            </div>
            <Button type="submit" variant="secondary" disabled={savingName || !name.trim() || name.trim() === profile?.display_name}>
              {t("save")}
            </Button>
          </form>
          <div className="flex flex-col gap-1.5">
            <span className="text-sm font-medium text-muted">{t("language")}</span>
            <div className="flex gap-2" role="radiogroup" aria-label={t("language")}>
              {LOCALES.map((l) => (
                <Button
                  key={l}
                  role="radio"
                  aria-checked={locale === l}
                  variant={locale === l ? "primary" : "secondary"}
                  className="flex-1"
                  lang={l}
                  onClick={() => setLocale(l)}
                >
                  {LOCALE_NAMES[l]}
                </Button>
              ))}
            </div>
          </div>
          <p className="text-sm text-muted">
            {t("signed_in_as", { email: "" })}
            <bdi dir="ltr">{session?.user.email}</bdi>
          </p>
        </Card>
      </section>

      <ErrorText>{error}</ErrorText>

      <section className="flex flex-wrap gap-2">
        <Link href="/onboarding" className="inline-flex min-h-11 items-center rounded-xl bg-accent-soft px-4 font-medium">
          {t("join_another")}
        </Link>
        <Button variant="ghost" onClick={() => signOut()}>
          {t("sign_out")}
        </Button>
        <Button variant="danger" onClick={leave}>
          {t("leave_family")}
        </Button>
      </section>
    </div>
  );
}

function InviteSection({ familyId }: { familyId: string }) {
  const { t, locale } = useI18n();
  const [role, setRole] = useState<Role>("adult");
  const [invite, setInvite] = useState<Invite | null>(null);
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState(false);
  const [error, setError] = useState("");

  async function create() {
    setBusy(true);
    setError("");
    setCopied(false);
    const { data, error } = await supabase().rpc("create_invite", { fid: familyId, invite_role: role });
    setBusy(false);
    if (error) setError(errorMessage(error));
    else setInvite(data as Invite);
  }

  async function share() {
    if (!invite) return;
    if (navigator.share) {
      try {
        await navigator.share({ text: t("share_text", { code: invite.code }) });
        return;
      } catch {
        /* cancelled — fall back to copy */
      }
    }
    await navigator.clipboard.writeText(invite.code);
    setCopied(true);
  }

  return (
    <section className="flex flex-col gap-3">
      <h2 className="text-lg font-semibold">{t("invite_someone")}</h2>
      <Card className="flex flex-col gap-3">
        <div className="flex flex-wrap items-center gap-2">
          <span className="text-muted">{t("invite_as")}</span>
          {(["adult", "child"] as const).map((r) => (
            <Button key={r} variant={role === r ? "primary" : "secondary"} className="min-h-9" onClick={() => setRole(r)}>
              {t(ROLE_KEY[r])}
            </Button>
          ))}
          <Button className="ms-auto" onClick={create} disabled={busy}>
            {busy ? t("creating") : t("create_code")}
          </Button>
        </div>
        {invite && (
          <div className="flex flex-col items-center gap-2 rounded-xl bg-accent-soft p-4 text-center">
            <p dir="ltr" className="font-mono text-3xl font-semibold tracking-[0.3em]">
              {invite.code}
            </p>
            <p className="text-sm text-muted">
              {t("invite_details", { role: t(ROLE_KEY[invite.role]), date: shortDate(new Date(invite.expires_at), locale) })}
            </p>
            <Button variant="secondary" onClick={share}>
              {copied ? t("copied") : t("share_code")}
            </Button>
          </div>
        )}
        <ErrorText>{error}</ErrorText>
      </Card>
    </section>
  );
}

/** The "good terms" tracker: off by default; an admin switches it on for the family. */
function TermsTrackerSection({ familyId, admin }: { familyId: string; admin: boolean }) {
  const { t } = useI18n();
  const tracker = useTermsTracker(familyId);
  // The value this admin just set, shown at once and kept (it is what the server now has).
  const [chosen, setChosen] = useState<boolean | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const { loaded } = tracker;
  const enabled = chosen ?? tracker.enabled;

  async function toggle(on: boolean) {
    setChosen(on);
    setBusy(true);
    setError("");
    try {
      await setTermsTracker(familyId, on);
    } catch (e) {
      setChosen(null);
      setError(errorMessage(e));
    } finally {
      setBusy(false);
      tracker.reload();
    }
  }

  if (!loaded || (!admin && !enabled)) return null;
  return (
    <section className="flex flex-col gap-3" data-testid="terms-tracker">
      <h2 className="text-lg font-semibold">{t("terms_tracker_title")}</h2>
      <Card className="flex flex-col gap-3">
        <p className="text-sm text-muted">{t("terms_tracker_body")}</p>
        {admin && (
          <label className="flex min-h-11 items-center justify-between gap-3">
            <span className="font-medium">{t("terms_tracker_switch")}</span>
            <input
              type="checkbox"
              role="switch"
              aria-checked={enabled}
              className="size-5 accent-[var(--accent)]"
              checked={enabled}
              disabled={busy}
              onChange={(e) => toggle(e.target.checked)}
            />
          </label>
        )}
        {enabled && (
          <Link href="/family/terms" className="inline-flex min-h-11 items-center justify-center rounded-xl bg-accent-soft px-4 font-medium">
            {t("terms_open")}
          </Link>
        )}
        <ErrorText>{error}</ErrorText>
      </Card>
    </section>
  );
}
