"use client";

import { useState } from "react";
import { Button, Card } from "@/components/ui";
import { useI18n } from "@/lib/i18n/I18nProvider";

/** Shows a recovery code once, with an "I wrote it down" confirmation. */
export function RecoveryCodeView({ code, onDone }: { code: string; onDone: () => void }) {
  const { t } = useI18n();
  const [confirmed, setConfirmed] = useState(false);
  const words = code.split(" ");
  return (
    <Card className="flex flex-col gap-4">
      <h2 className="text-xl font-semibold">{t("recovery_title")}</h2>
      <p className="text-muted">{t("recovery_body")}</p>
      <ol
        dir="ltr"
        lang="en"
        data-testid="recovery-code"
        className="grid grid-cols-2 gap-x-4 gap-y-2 rounded-xl bg-accent-soft p-4 font-mono text-base sm:grid-cols-3"
      >
        {words.map((w, i) => (
          <li key={i} className="flex gap-2">
            <span className="w-6 text-end text-muted">{i + 1}.</span>
            <span className="font-semibold">{w}</span>
          </li>
        ))}
      </ol>
      <label className="flex min-h-11 cursor-pointer items-center gap-3">
        <input
          type="checkbox"
          className="size-5 accent-accent"
          checked={confirmed}
          onChange={(e) => setConfirmed(e.target.checked)}
        />
        <span className="font-medium">{t("recovery_confirm")}</span>
      </label>
      <Button disabled={!confirmed} onClick={onDone}>
        {t("continue")}
      </Button>
    </Card>
  );
}
