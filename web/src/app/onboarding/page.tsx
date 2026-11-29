"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { Button, Card, ErrorText, Input, Spinner, errorMessage } from "@/components/ui";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { supabase } from "@/lib/supabase";

export default function OnboardingPage() {
  const { loading, session, profile, memberships, refresh, setCurrentFamilyId, signOut } = useApp();
  const router = useRouter();
  const { t } = useI18n();
  const [nameDraft, setName] = useState<string | null>(null);
  const name = nameDraft ?? profile?.display_name ?? "";
  const [familyName, setFamilyName] = useState("");
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState<"create" | "join" | null>(null);
  const [error, setError] = useState("");

  useEffect(() => {
    if (!loading && !session) router.replace("/login");
  }, [loading, session, router]);

  if (loading || !session) return <Spinner />;

  async function saveName() {
    const trimmed = name.trim();
    if (trimmed && trimmed !== profile?.display_name) {
      const { error } = await supabase().from("profiles").update({ display_name: trimmed }).eq("id", session!.user.id);
      if (error) throw error;
    }
  }

  async function finish(familyId: string) {
    await refresh();
    setCurrentFamilyId(familyId);
    router.replace("/feed");
  }

  async function create(e: React.FormEvent) {
    e.preventDefault();
    setBusy("create");
    setError("");
    try {
      await saveName();
      const { data, error } = await supabase().rpc("create_family", { family_name: familyName.trim() });
      if (error) throw error;
      await finish((data as { id: string }).id);
    } catch (err) {
      setError(errorMessage(err));
      setBusy(null);
    }
  }

  async function join(e: React.FormEvent) {
    e.preventDefault();
    setBusy("join");
    setError("");
    try {
      await saveName();
      const { data, error } = await supabase().rpc("accept_invite", { invite_code: code.trim() });
      if (error) throw error;
      await finish(data as string);
    } catch (err) {
      setError(errorMessage(err));
      setBusy(null);
    }
  }

  return (
    <main className="mx-auto flex min-h-screen max-w-md flex-col justify-center gap-5 px-4 py-10">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">{t("welcome")}</h1>
        <p className="mt-1 text-muted">{t("welcome_sub")}</p>
      </div>

      <Input label={t("your_name")} value={name} onChange={(e) => setName(e.target.value)} placeholder={t("your_name_ph")} />

      <Card>
        <form onSubmit={join} className="flex flex-col gap-3">
          <h2 className="font-semibold">{t("join_title")}</h2>
          <p className="text-sm text-muted">{t("join_sub")}</p>
          <Input
            aria-label={t("invite_code")}
            dir="ltr"
            value={code}
            onChange={(e) => setCode(e.target.value.toUpperCase())}
            maxLength={8}
            placeholder="ABCD2345"
            className="text-center text-xl tracking-[0.3em] uppercase"
          />
          <Button type="submit" disabled={!!busy || code.trim().length !== 8 || !name.trim()}>
            {busy === "join" ? t("joining") : t("join_family")}
          </Button>
        </form>
      </Card>

      <Card>
        <form onSubmit={create} className="flex flex-col gap-3">
          <h2 className="font-semibold">{t("new_family_title")}</h2>
          <Input
            aria-label={t("family_name")}
            value={familyName}
            onChange={(e) => setFamilyName(e.target.value)}
            placeholder={t("family_name_ph")}
            maxLength={80}
          />
          <Button type="submit" variant="secondary" disabled={!!busy || !familyName.trim() || !name.trim()}>
            {busy === "create" ? t("creating") : t("create_family")}
          </Button>
        </form>
      </Card>

      <ErrorText>{error}</ErrorText>

      <div className="flex justify-center gap-2">
        {memberships.length > 0 && (
          <Link href="/feed" className="px-4 py-2 text-muted hover:text-ink">
            {t("back")}
          </Link>
        )}
        <Button variant="ghost" onClick={() => signOut()}>
          {t("sign_out")}
        </Button>
      </div>
    </main>
  );
}
