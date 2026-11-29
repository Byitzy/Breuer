"use client";

import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { Button, Card, ErrorText, Input, errorMessage } from "@/components/ui";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { supabase } from "@/lib/supabase";

export default function LoginPage() {
  const { session, loading } = useApp();
  const router = useRouter();
  const { t } = useI18n();
  const [email, setEmail] = useState("");
  const [code, setCode] = useState("");
  const [sent, setSent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    if (!loading && session) router.replace("/");
  }, [loading, session, router]);

  async function sendCode(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    const { error } = await supabase().auth.signInWithOtp({
      email: email.trim(),
      options: { shouldCreateUser: true },
    });
    setBusy(false);
    if (error) setError(errorMessage(error));
    else setSent(true);
  }

  async function verify(e: React.FormEvent) {
    e.preventDefault();
    setBusy(true);
    setError("");
    const { error } = await supabase().auth.verifyOtp({ email: email.trim(), token: code.trim(), type: "email" });
    setBusy(false);
    if (error) setError(errorMessage(error));
    else router.replace("/");
  }

  return (
    <main className="mx-auto flex min-h-screen max-w-md flex-col justify-center gap-6 px-4 py-10">
      <div className="text-center">
        <h1 className="text-3xl font-semibold tracking-tight">{t("app_name")}</h1>
        <p className="mt-1 text-muted">{t("app_tagline")}</p>
      </div>
      <Card>
        {!sent ? (
          <form onSubmit={sendCode} className="flex flex-col gap-4">
            <Input
              label={t("email")}
              type="email"
              autoComplete="email"
              required
              value={email}
              onChange={(e) => setEmail(e.target.value)}
              placeholder="you@example.com"
              dir="ltr"
            />
            <ErrorText>{error}</ErrorText>
            <Button type="submit" disabled={busy || !email.trim()}>
              {busy ? t("sending") : t("send_code")}
            </Button>
          </form>
        ) : (
          <form onSubmit={verify} className="flex flex-col gap-4">
            <p className="text-sm text-muted">{t("code_sent", { email })}</p>
            <Input
              label={t("code")}
              dir="ltr"
              inputMode="numeric"
              autoComplete="one-time-code"
              required
              maxLength={6}
              value={code}
              onChange={(e) => setCode(e.target.value.replace(/\D/g, ""))}
              className="text-center text-2xl tracking-[0.4em]"
            />
            <ErrorText>{error}</ErrorText>
            <Button type="submit" disabled={busy || code.length !== 6}>
              {busy ? t("checking") : t("sign_in")}
            </Button>
            <Button
              type="button"
              variant="ghost"
              onClick={() => {
                setSent(false);
                setCode("");
                setError("");
              }}
            >
              {t("different_email")}
            </Button>
          </form>
        )}
      </Card>
    </main>
  );
}
