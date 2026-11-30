"use client";

import Link from "next/link";
import { useApp } from "@/components/AppProvider";
import { useE2EE } from "@/components/E2EEProvider";
import { EncryptedFeed } from "@/components/EncryptedFeed";
import { LockIcon } from "@/components/e2ee/common";
import { Card, ErrorText, Spinner } from "@/components/ui";
import type { E2EE } from "@/lib/crypto/e2ee";
import { useI18n } from "@/lib/i18n/I18nProvider";
import { isAdmin } from "@/lib/types";
import { useFamilyPeople } from "@/lib/useFamilyPeople";

export default function FeedPage() {
  const { currentFamilyId } = useApp();
  const { e2ee, status } = useE2EE();
  const { t } = useI18n();
  const familyId = currentFamilyId!;

  if (status === "loading" || status === "off") {
    return (
      <div className="flex flex-col items-center gap-2 py-10 text-muted">
        <Spinner />
        <p>{t("e2ee_loading")}</p>
      </div>
    );
  }
  if (status === "error" || !e2ee) return <ErrorText>{t("e2ee_load_error")}</ErrorText>;
  if (status !== "ready") {
    return (
      <Card className="flex flex-col gap-3" data-testid="feed-setup-needed">
        <h2 className="flex items-center gap-2 text-xl font-semibold">
          <LockIcon size={20} />
          {t("setup_title")}
        </h2>
        <p className="text-muted">{t("feed_setup_needed")}</p>
        <Link href="/setup" className="inline-flex min-h-11 items-center justify-center rounded-xl bg-accent px-4 font-medium text-accent-ink">
          {t("setup_title")}
        </Link>
      </Card>
    );
  }
  return <FamilyFeed e2ee={e2ee} familyId={familyId} />;
}

function FamilyFeed({ e2ee, familyId }: { e2ee: E2EE; familyId: string }) {
  const { session, currentRole } = useApp();
  const me = session!.user.id;
  const { nameOf, reload } = useFamilyPeople(familyId);
  return (
    <EncryptedFeed
      e2ee={e2ee}
      scope={familyId}
      kind="family"
      nameOf={nameOf}
      onUnknownAuthor={() => void reload()}
      canDelete={(p) => p.author === me || isAdmin(currentRole)}
    />
  );
}
