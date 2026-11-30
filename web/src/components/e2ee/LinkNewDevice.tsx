"use client";

import QRCode from "qrcode";
import { useEffect, useRef, useState } from "react";
import { Button, Card, ErrorText, Spinner } from "@/components/ui";
import type { E2EE, LinkSession } from "@/lib/crypto/e2ee";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { e2eeErrorText } from "./common";

const POLL_MS = 2000;

/**
 * New-device side of approval: shows the QR code (and the same text for
 * copying), waits for the other device, then shows the 6-digit code to
 * compare before this browser keeps the keys.
 */
export function LinkNewDevice({ e2ee, onDone, onCancel }: { e2ee: E2EE; onDone: () => void; onCancel: () => void }) {
  const { t } = useI18n();
  const [attempt, setAttempt] = useState(0);
  const [session, setSession] = useState<LinkSession | null>(null);
  const [qr, setQr] = useState("");
  const [code, setCode] = useState<string | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [copied, setCopied] = useState(false);
  const sessionRef = useRef<LinkSession | null>(null);

  // Create the link request and its QR code.
  useEffect(() => {
    let cancelled = false;
    e2ee
      .startLink()
      .then(async (s) => {
        if (cancelled) {
          void s.cancel();
          return;
        }
        sessionRef.current = s;
        setSession(s);
        setQr(await QRCode.toDataURL(s.text, { errorCorrectionLevel: "M", margin: 2, width: 288 }));
      })
      .catch((e) => {
        if (!cancelled) setError(e2eeErrorText(e, t));
      });
    return () => {
      cancelled = true;
    };
  }, [e2ee, attempt, t]);

  // Wait for the other device's answer.
  useEffect(() => {
    if (!session || code) return;
    let stopped = false;
    const timer = setInterval(() => {
      session
        .poll()
        .then((c) => {
          if (!stopped && c) setCode(c);
        })
        .catch((e) => {
          if (!stopped) {
            setError(e2eeErrorText(e, t));
            setSession(null);
          }
        });
    }, POLL_MS);
    return () => {
      stopped = true;
      clearInterval(timer);
    };
  }, [session, code, t]);

  // Withdraw an unfinished request when leaving.
  useEffect(
    () => () => {
      void sessionRef.current?.cancel();
    },
    [],
  );

  function restart() {
    void sessionRef.current?.cancel();
    sessionRef.current = null;
    setSession(null);
    setQr("");
    setCode(null);
    setError("");
    setAttempt((a) => a + 1);
  }

  async function confirm() {
    if (!session) return;
    setBusy(true);
    try {
      await session.confirm();
      sessionRef.current = null;
      onDone();
    } catch (e) {
      setError(e2eeErrorText(e, t));
      setBusy(false);
    }
  }

  async function reject() {
    await session?.cancel();
    sessionRef.current = null;
    setSession(null);
    setCode(null);
    setError(t("link_mismatch_msg"));
  }

  async function copy() {
    if (!session) return;
    try {
      await navigator.clipboard.writeText(session.text);
      setCopied(true);
    } catch {
      /* clipboard not allowed: the text can still be selected by hand */
    }
  }

  return (
    <Card className="flex flex-col items-center gap-4 text-center">
      <h2 className="text-xl font-semibold">{t("setup_use_device")}</h2>
      {error ? (
        <>
          <ErrorText>{error}</ErrorText>
          <div className="flex gap-2">
            <Button onClick={restart}>{t("start_again")}</Button>
            <Button variant="ghost" onClick={onCancel}>
              {t("back")}
            </Button>
          </div>
        </>
      ) : code ? (
        <>
          <p className="text-muted">{t("link_compare")}</p>
          <p dir="ltr" data-testid="link-code" className="font-mono text-4xl font-semibold tracking-[0.3em]">
            {code}
          </p>
          <div className="flex flex-wrap justify-center gap-2">
            <Button onClick={confirm} disabled={busy}>
              {t("link_match")}
            </Button>
            <Button variant="danger" onClick={reject} disabled={busy}>
              {t("link_no_match")}
            </Button>
          </div>
        </>
      ) : !session || !qr ? (
        <Spinner />
      ) : (
        <>
          <p className="text-muted">{t("link_scan_help")}</p>
          {/* eslint-disable-next-line @next/next/no-img-element -- generated data URL */}
          <img src={qr} alt={t("link_qr_alt")} width={288} height={288} className="rounded-xl border border-line bg-white" />
          <p className="text-sm text-muted">{t("link_copy_help")}</p>
          <div className="flex w-full items-center gap-2">
            <code
              dir="ltr"
              data-testid="link-text"
              className="min-w-0 flex-1 select-all break-all rounded-xl bg-accent-soft p-2 text-start text-xs"
            >
              {session.text}
            </code>
            <Button variant="secondary" onClick={copy}>
              {copied ? t("copied") : t("copy")}
            </Button>
          </div>
          <p className="flex items-center gap-2 text-muted" role="status">
            <span className="size-4 animate-spin rounded-full border-2 border-line border-t-accent" />
            {t("link_waiting")}
          </p>
          <Button variant="ghost" onClick={onCancel}>
            {t("back")}
          </Button>
        </>
      )}
    </Card>
  );
}
