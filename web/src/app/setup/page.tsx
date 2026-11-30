"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";
import { useApp } from "@/components/AppProvider";
import { useE2EE } from "@/components/E2EEProvider";
import { LockIcon, e2eeErrorText } from "@/components/e2ee/common";
import { LinkNewDevice } from "@/components/e2ee/LinkNewDevice";
import { RecoveryCodeView } from "@/components/e2ee/RecoveryCode";
import { Button, Card, ErrorText, Spinner, TextArea } from "@/components/ui";
import { useI18n } from "@/lib/i18n/I18nProvider";

type Step = "choose" | "link" | "recover";

/** "Set up encryption on this device": first device, approval, or recovery code. */
export default function SetupPage() {
  const { loading, session } = useApp();
  const { e2ee, status } = useE2EE();
  const router = useRouter();
  const { t } = useI18n();
  const [step, setStep] = useState<Step>("choose");
  const [recoveryCode, setRecoveryCode] = useState<string | null>(null);
  const [typed, setTyped] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    if (!loading && !session) router.replace("/login");
  }, [loading, session, router]);

  if (loading || !session || status === "loading" || status === "off") return <Spinner />;

  async function createKeys() {
    if (!e2ee) return;
    setBusy(true);
    setError("");
    try {
      setRecoveryCode(await e2ee.setupFirstDevice());
    } catch (e) {
      setError(e2eeErrorText(e, t));
      await e2ee.refreshStatus().catch(() => undefined);
    } finally {
      setBusy(false);
    }
  }

  async function restore(e: React.FormEvent) {
    e.preventDefault();
    if (!e2ee) return;
    setBusy(true);
    setError("");
    try {
      await e2ee.restoreWithRecoveryCode(typed);
      setTyped("");
      router.replace("/feed");
    } catch (err) {
      setError(e2eeErrorText(err, t));
    } finally {
      setBusy(false);
    }
  }

  let content: React.ReactNode;
  if (recoveryCode) {
    // Shown once, right after the keys were created.
    content = (
      <RecoveryCodeView
        code={recoveryCode}
        onDone={() => {
          setRecoveryCode(null);
          router.replace("/feed");
        }}
      />
    );
  } else if (status === "error" || !e2ee) {
    content = <ErrorText>{t("e2ee_load_error")}</ErrorText>;
  } else if (status === "ready") {
    content = (
      <Card className="flex flex-col gap-3">
        <h2 className="flex items-center gap-2 text-xl font-semibold">
          <LockIcon size={20} />
          {t("setup_done_title")}
        </h2>
        <p className="text-muted">{t("setup_done_body")}</p>
        <Link href="/feed" className="inline-flex min-h-11 items-center justify-center rounded-xl bg-accent px-4 font-medium text-accent-ink">
          {t("go_to_feed")}
        </Link>
      </Card>
    );
  } else if (status === "new") {
    content = (
      <Card className="flex flex-col gap-3">
        <h2 className="text-xl font-semibold">{t("setup_first_title")}</h2>
        <p className="text-muted">{t("setup_first_body")}</p>
        <ErrorText>{error}</ErrorText>
        <Button onClick={createKeys} disabled={busy}>
          {busy ? t("setup_creating") : t("setup_create")}
        </Button>
      </Card>
    );
  } else if (step === "link") {
    content = <LinkNewDevice e2ee={e2ee} onDone={() => router.replace("/feed")} onCancel={() => setStep("choose")} />;
  } else if (step === "recover") {
    content = (
      <Card>
        <form onSubmit={restore} className="flex flex-col gap-3">
          <h2 className="text-xl font-semibold">{t("setup_use_code")}</h2>
          <TextArea
            label={t("recovery_label")}
            placeholder={t("recovery_ph")}
            dir="ltr"
            lang="en"
            rows={4}
            autoComplete="off"
            autoCapitalize="none"
            spellCheck={false}
            value={typed}
            onChange={(e) => setTyped(e.target.value)}
          />
          <ErrorText>{error}</ErrorText>
          <div className="flex gap-2">
            <Button type="submit" disabled={busy || typed.trim().split(/\s+/).length !== 24}>
              {busy ? t("checking") : t("recovery_restore")}
            </Button>
            <Button type="button" variant="ghost" onClick={() => setStep("choose")}>
              {t("back")}
            </Button>
          </div>
        </form>
      </Card>
    );
  } else {
    content = (
      <Card className="flex flex-col gap-3">
        <h2 className="text-xl font-semibold">{t("setup_other_title")}</h2>
        <p className="text-muted">{t("setup_other_body")}</p>
        <Button onClick={() => setStep("link")}>{t("setup_use_device")}</Button>
        <Button variant="secondary" onClick={() => setStep("recover")}>
          {t("setup_use_code")}
        </Button>
      </Card>
    );
  }

  return (
    <main className="mx-auto flex min-h-screen w-full max-w-xl flex-col gap-4 px-4 py-8">
      <header className="flex flex-col gap-2">
        <h1 className="flex items-center gap-2 text-2xl font-semibold">
          <LockIcon size={24} />
          {t("setup_title")}
        </h1>
        <p className="text-muted">{t("setup_intro")}</p>
      </header>
      {content}
    </main>
  );
}
