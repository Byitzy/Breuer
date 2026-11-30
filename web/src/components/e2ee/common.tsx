"use client";

import { errorMessage } from "@/components/ui";
import { E2EEError } from "@/lib/crypto/e2ee";
import type { StringKey } from "@/lib/i18n/strings";

const REASONS: Partial<Record<E2EEError["reason"], StringKey>> = {
  wrong_recovery_code: "recovery_wrong",
  no_backup: "recovery_no_backup",
  link_expired: "link_expired",
  link_invalid: "link_invalid",
  not_allowed: "err_not_allowed",
  busy: "err_busy",
  group_untrusted: "feed_untrusted_warning",
  identity_mismatch: "recovery_wrong",
  archived: "err_archived",
  not_in_group: "err_not_in_group",
  invalid: "err_invalid",
};

/** A user-facing message for an error from the encryption client. */
export function e2eeErrorText(e: unknown, t: (k: StringKey) => string): string {
  if (e instanceof E2EEError) {
    const key = REASONS[e.reason];
    return key ? t(key) : t("generic_error");
  }
  return errorMessage(e) || t("generic_error");
}

export function LockIcon({ size = 16 }: { size?: number }) {
  return (
    <svg
      viewBox="0 0 24 24"
      width={size}
      height={size}
      fill="none"
      stroke="currentColor"
      strokeWidth="2"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      <rect x="5" y="11" width="14" height="10" rx="2" />
      <path d="M8 11V7a4 4 0 0 1 8 0v4" />
    </svg>
  );
}

/** Small "Encrypted" pill shown where encrypted content appears. */
export function LockBadge({ label, title }: { label: string; title: string }) {
  return (
    <span
      title={title}
      className="inline-flex items-center gap-1 rounded-full bg-accent-soft px-2.5 py-1 text-xs font-medium text-accent"
      data-testid="e2ee-badge"
    >
      <LockIcon size={14} />
      {label}
    </span>
  );
}
