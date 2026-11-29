"use client";

import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { useEffect } from "react";
import { useApp } from "@/components/AppProvider";
import { Spinner } from "@/components/ui";

const tabs = [
  { href: "/feed", label: "Feed" },
  { href: "/calendar", label: "Calendar" },
  { href: "/family", label: "Family" },
];

export default function MainLayout({ children }: { children: React.ReactNode }) {
  const { loading, session, memberships, currentFamilyId, setCurrentFamilyId } = useApp();
  const router = useRouter();
  const pathname = usePathname();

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
              aria-label="Switch family"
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
              <option value="__add">+ Add another family…</option>
            </select>
          ) : (
            <h1 className="truncate text-lg font-semibold">{current?.families.name}</h1>
          )}
          <nav className="hidden gap-1 sm:flex" aria-label="Main">
            {tabs.map((t) => (
              <Link
                key={t.href}
                href={t.href}
                aria-current={pathname === t.href ? "page" : undefined}
                className={`rounded-xl px-3 py-2 font-medium ${
                  pathname === t.href ? "bg-accent-soft text-ink" : "text-muted hover:text-ink"
                }`}
              >
                {t.label}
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
        {tabs.map((t) => (
          <Link
            key={t.href}
            href={t.href}
            aria-current={pathname === t.href ? "page" : undefined}
            className={`flex min-h-14 flex-1 items-center justify-center font-medium ${
              pathname === t.href ? "text-accent" : "text-muted"
            }`}
          >
            {t.label}
          </Link>
        ))}
      </nav>
    </div>
  );
}
