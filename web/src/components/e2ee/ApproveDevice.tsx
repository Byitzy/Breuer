"use client";

import jsQR from "jsqr";
import { useEffect, useRef, useState } from "react";
import { Button, Card, ErrorText, TextArea } from "@/components/ui";
import type { E2EE } from "@/lib/crypto/e2ee";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { e2eeErrorText } from "./common";

/**
 * Existing-device side of approval: scan the new device's QR code with the
 * camera (or paste its text), then compare the 6-digit codes.
 */
export function ApproveDevice({ e2ee, onClose }: { e2ee: E2EE; onClose: () => void }) {
  const { t } = useI18n();
  const [scanning, setScanning] = useState(false);
  const [pasted, setPasted] = useState("");
  const [code, setCode] = useState<string | null>(null);
  const [reject, setReject] = useState<(() => Promise<void>) | null>(null);
  const [done, setDone] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  async function approve(text: string) {
    setBusy(true);
    setError("");
    try {
      const r = await e2ee.approveLink(text);
      setCode(r.code);
      setReject(() => r.reject);
    } catch (e) {
      setError(e2eeErrorText(e, t));
    } finally {
      setBusy(false);
    }
  }

  async function mismatch() {
    await reject?.().catch(() => undefined);
    setCode(null);
    setError(t("link_mismatch_msg"));
  }

  return (
    <Card className="flex flex-col gap-4">
      <h3 className="text-lg font-semibold">{t("add_device")}</h3>
      {done ? (
        <>
          <p>{t("approve_done")}</p>
          <Button variant="secondary" onClick={onClose}>
            {t("continue")}
          </Button>
        </>
      ) : code ? (
        <>
          <p className="text-muted">{t("approve_compare")}</p>
          <p dir="ltr" data-testid="approve-code" className="text-center font-mono text-4xl font-semibold tracking-[0.3em]">
            {code}
          </p>
          <div className="flex flex-wrap gap-2">
            <Button onClick={() => setDone(true)}>{t("link_match")}</Button>
            <Button variant="danger" onClick={mismatch}>
              {t("link_no_match")}
            </Button>
          </div>
        </>
      ) : (
        <>
          <p className="text-muted">{t("approve_scan")}</p>
          {scanning ? (
            <QrScanner
              onResult={(text) => {
                setScanning(false);
                void approve(text);
              }}
              onError={() => {
                setScanning(false);
                setError(t("approve_camera_error"));
              }}
            />
          ) : (
            <Button variant="secondary" onClick={() => setScanning(true)} disabled={busy}>
              {t("approve_camera_start")}
            </Button>
          )}
          <form
            className="flex flex-col gap-2"
            onSubmit={(e) => {
              e.preventDefault();
              void approve(pasted);
            }}
          >
            <TextArea
              label={t("approve_paste_label")}
              dir="ltr"
              rows={3}
              value={pasted}
              onChange={(e) => setPasted(e.target.value)}
              data-testid="approve-paste"
            />
            <Button type="submit" disabled={busy || !pasted.trim()}>
              {t("approve_button")}
            </Button>
          </form>
          <ErrorText>{error}</ErrorText>
          <Button variant="ghost" onClick={onClose}>
            {t("cancel")}
          </Button>
        </>
      )}
    </Card>
  );
}

/** Reads a QR code from the camera (BarcodeDetector is not everywhere, so jsQR on canvas frames). */
function QrScanner({ onResult, onError }: { onResult: (text: string) => void; onError: () => void }) {
  const video = useRef<HTMLVideoElement>(null);
  const handlers = useRef({ onResult, onError });
  useEffect(() => {
    handlers.current = { onResult, onError };
  });

  useEffect(() => {
    let stream: MediaStream | null = null;
    let frame = 0;
    let stopped = false;
    const canvas = document.createElement("canvas");
    const ctx = canvas.getContext("2d", { willReadFrequently: true });

    const tick = () => {
      if (stopped) return;
      const v = video.current;
      if (v && ctx && v.readyState >= 2 && v.videoWidth) {
        const scale = Math.min(1, 640 / Math.max(v.videoWidth, v.videoHeight));
        canvas.width = Math.round(v.videoWidth * scale);
        canvas.height = Math.round(v.videoHeight * scale);
        ctx.drawImage(v, 0, 0, canvas.width, canvas.height);
        const img = ctx.getImageData(0, 0, canvas.width, canvas.height);
        const found = jsQR(img.data, img.width, img.height, { inversionAttempts: "dontInvert" });
        if (found?.data) {
          stopped = true;
          handlers.current.onResult(found.data);
          return;
        }
      }
      frame = requestAnimationFrame(tick);
    };

    if (!navigator.mediaDevices?.getUserMedia) {
      handlers.current.onError();
      return;
    }
    navigator.mediaDevices
      .getUserMedia({ video: { facingMode: "environment" }, audio: false })
      .then((s) => {
        if (stopped) {
          s.getTracks().forEach((tr) => tr.stop());
          return;
        }
        stream = s;
        if (video.current) {
          video.current.srcObject = s;
          void video.current.play();
        }
        frame = requestAnimationFrame(tick);
      })
      .catch(() => handlers.current.onError());

    return () => {
      stopped = true;
      cancelAnimationFrame(frame);
      stream?.getTracks().forEach((tr) => tr.stop());
    };
  }, []);

  return <video ref={video} muted playsInline className="aspect-square w-full rounded-xl bg-black object-cover" />;
}
