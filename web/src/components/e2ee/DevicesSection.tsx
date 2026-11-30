"use client";

import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { useE2EE } from "@/components/E2EEProvider";
import { Button, Card, ErrorText, Spinner } from "@/components/ui";
import type { OwnDevice } from "@/lib/crypto/e2ee";
import { shortDate } from "@/lib/dates";
import { useI18n } from "@/lib/i18n/I18nProvider";
import type { StringKey } from "@/lib/i18n/strings";
import { ApproveDevice } from "./ApproveDevice";
import { LockIcon, e2eeErrorText } from "./common";
import { RecoveryCodeView } from "./RecoveryCode";

const PLATFORM: Record<string, StringKey> = { web: "platform_web", ios: "platform_ios", android: "platform_android" };

/** The person's own devices: list, remove, approve a new one, new recovery code. */
export function DevicesSection() {
  const { e2ee, status } = useE2EE();
  const { t, locale } = useI18n();
  const [devices, setDevices] = useState<OwnDevice[] | null>(null);
  const [approving, setApproving] = useState(false);
  const [newCode, setNewCode] = useState<string | null>(null);
  const [error, setError] = useState("");
  const [version, setVersion] = useState(0);
  const reload = useCallback(() => setVersion((v) => v + 1), []);

  useEffect(() => {
    if (!e2ee || status !== "ready") return;
    let cancelled = false;
    e2ee
      .listDevices()
      .then((d) => !cancelled && setDevices(d))
      .catch((e) => !cancelled && setError(e2eeErrorText(e, t)));
    return () => {
      cancelled = true;
    };
  }, [e2ee, status, version, t]);

  async function remove(d: OwnDevice) {
    if (!e2ee || !confirm(t("confirm_remove_device"))) return;
    setError("");
    try {
      await e2ee.removeDevice(d.id);
      reload();
    } catch (e) {
      setError(e2eeErrorText(e, t));
    }
  }

  async function makeNewCode() {
    if (!e2ee || !confirm(t("confirm_new_recovery"))) return;
    setError("");
    try {
      setNewCode(await e2ee.newRecoveryCode());
    } catch (e) {
      setError(e2eeErrorText(e, t));
    }
  }

  return (
    <section className="flex flex-col gap-3" data-testid="devices-section">
      <h2 className="flex items-center gap-2 text-lg font-semibold">
        <LockIcon size={18} />
        {t("devices_title")}
      </h2>
      {status !== "ready" || !e2ee ? (
        <Card className="flex flex-col gap-3">
          <p className="text-muted">{t("devices_setup_first")}</p>
          <Link href="/setup" className="inline-flex min-h-11 items-center justify-center rounded-xl bg-accent px-4 font-medium text-accent-ink">
            {t("setup_title")}
          </Link>
        </Card>
      ) : newCode ? (
        <RecoveryCodeView code={newCode} onDone={() => setNewCode(null)} />
      ) : approving ? (
        <ApproveDevice
          e2ee={e2ee}
          onClose={() => {
            setApproving(false);
            reload();
          }}
        />
      ) : (
        <>
          <p className="text-sm text-muted">{t("devices_body")}</p>
          {!devices ? (
            <Spinner />
          ) : (
            <Card className="divide-y divide-line p-0">
              {devices.map((d) => (
                <div key={d.id} className="flex min-h-14 items-center justify-between gap-3 px-4 py-2" data-testid="device-row">
                  <div className="flex flex-col">
                    <span className="font-medium">
                      {t(PLATFORM[d.platform] ?? "platform_web")}
                      {d.label && (
                        <bdi dir="ltr" className="text-muted">
                          {" "}
                          ({d.label})
                        </bdi>
                      )}
                    </span>
                    <span className="text-sm text-muted">
                      {t("device_added", { date: shortDate(new Date(d.createdAt), locale) })}
                      {d.current && <> · {t("device_this")}</>}
                      {!d.trusted && <span className="text-danger"> · {t("device_unverified")}</span>}
                    </span>
                  </div>
                  {!d.current && (
                    <Button variant="danger" className="min-h-9 px-2 text-sm" onClick={() => remove(d)}>
                      {t("remove")}
                    </Button>
                  )}
                </div>
              ))}
            </Card>
          )}
          <ErrorText>{error}</ErrorText>
          <div className="flex flex-wrap gap-2">
            <Button variant="secondary" onClick={() => setApproving(true)}>
              {t("add_device")}
            </Button>
            <Button variant="ghost" onClick={makeNewCode}>
              {t("new_recovery_code")}
            </Button>
          </div>
        </>
      )}
    </section>
  );
}
