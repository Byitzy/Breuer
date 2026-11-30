"use client";

import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { useEffect } from "react";
import { useApp } from "@/components/AppProvider";
import { useE2EE } from "@/components/E2EEProvider";
import { LockIcon } from "@/components/e2ee/common";
import { Spinner } from "@/components/ui";
import { useI18n } from "@/lib/i18n/I18nProvider";

const tabs = [
  { href: "/feed", label: "tab_feed" },
  { href: "/calendar", label: "tab_calendar" },
  { href: "/events", label: "tab_events" },
  { href: "/family", label: "tab_family" },
] as const;

const isActive = (pathname: string, href: string) => pathname === href || pathname.startsWith(`${href}/`);

export default function MainLayout({ children }: { children: React.ReactNode }) {
  const { loading, session, memberships, currentFamilyId, setCurrentFamilyId } = useApp();
  const router = useRouter();
  const pathname = usePathname();
  const { t } = useI18n();
  const { status: e2eeStatus } = useE2EE();

  useEffect(() => {
    if (loading) return;
    if (!session) router.replace("/login");
    else if (memberships.length === 0) router.replace("/onboarding");
  }, [loading, session, memberships, router]);

  if (loading || !session || !currentFamilyId) return <Spinner />;

  const current = memberships.find((m) => m.family_id === currentFamilyId);

  return (
    <div className="flex min-h-screen flex-col">
      <header className="sticky top-0 z-10 border-b border-line bg-bg/90 backdrop-blur">
        <div className="mx-auto flex max-w-2xl items-center justify-between gap-3 px-4 py-3">
          {memberships.length > 1 ? (
            <select
              aria-label={t("switch_family")}
              value={currentFamilyId}
              onChange={(e) => {
                if (e.target.value === "__add") router.push("/onboarding");
                else setCurrentFamilyId(e.target.value);
              }}
              className="min-h-11 max-w-[60%] truncate rounded-xl bg-transparent text-lg font-semibold outline-none"
            >
              {memberships.map((m) => (
                <option key={m.family_id} value={m.family_id}>
                  {m.families.name}
                </option>
              ))}
              <option value="__add">{t("add_family_option")}</option>
            </select>
          ) : (
            <h1 className="truncate text-lg font-semibold">{current?.families.name}</h1>
          )}
          {e2eeStatus === "ready" ? (
            <span
              className="ms-auto inline-flex items-center gap-1 text-sm font-medium text-accent sm:ms-0"
              title={t("e2ee_badge_long")}
              data-testid="header-lock"
            >
              <LockIcon />
              <span className="hidden sm:inline">{t("e2ee_badge")}</span>
            </span>
          ) : e2eeStatus === "new" || e2eeStatus === "untrusted" ? (
            <Link href="/setup" className="ms-auto inline-flex items-center gap-1 text-sm font-medium text-muted hover:text-ink sm:ms-0">
              <LockIcon />
              <span className="hidden sm:inline">{t("setup_title")}</span>
            </Link>
          ) : null}
          <nav className="hidden gap-1 sm:flex" aria-label="Main">
            {tabs.map((tab) => (
              <Link
                key={tab.href}
                href={tab.href}
                aria-current={isActive(pathname, tab.href) ? "page" : undefined}
                className={`rounded-xl px-3 py-2 font-medium ${
                  isActive(pathname, tab.href) ? "bg-accent-soft text-ink" : "text-muted hover:text-ink"
                }`}
              >
                {t(tab.label)}
              </Link>
            ))}
          </nav>
        </div>
      </header>

      <main key={currentFamilyId} className="mx-auto w-full max-w-2xl flex-1 px-4 pb-28 pt-4 sm:pb-10">
        {children}
      </main>

      <nav
        aria-label="Main"
        className="fixed inset-x-0 bottom-0 z-10 flex border-t border-line bg-surface pb-[env(safe-area-inset-bottom)] sm:hidden"
      >
        {tabs.map((tab) => (
          <Link
            key={tab.href}
            href={tab.href}
            aria-current={isActive(pathname, tab.href) ? "page" : undefined}
            className={`flex min-h-14 flex-1 items-center justify-center font-medium ${
              isActive(pathname, tab.href) ? "text-accent" : "text-muted"
            }`}
          >
            {t(tab.label)}
          </Link>
        ))}
      </nav>
    </div>
  );
}
