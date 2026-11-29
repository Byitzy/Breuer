"use client";

import { createContext, useCallback, useContext, useEffect, useMemo, useSyncExternalStore } from "react";
import { LOCALES, RTL, STRINGS, format, type Locale, type StringKey } from "./strings";

const KEY = "breuer.locale";
const listeners = new Set<() => void>();

function detect(): Locale {
  try {
    const saved = localStorage.getItem(KEY);
    if (saved && (LOCALES as readonly string[]).includes(saved)) return saved as Locale;
  } catch {}
  const langs = typeof navigator !== "undefined" ? navigator.languages ?? [navigator.language] : [];
  return langs.some((l) => l.toLowerCase().startsWith("yi")) ? "yi" : "en";
}

function subscribe(cb: () => void) {
  listeners.add(cb);
  return () => listeners.delete(cb);
}

export function setLocale(l: Locale) {
  try {
    localStorage.setItem(KEY, l);
  } catch {}
  listeners.forEach((cb) => cb());
}

interface I18n {
  locale: Locale;
  rtl: boolean;
  t: (key: StringKey, vars?: Record<string, string | number>) => string;
  setLocale: (l: Locale) => void;
}

const Ctx = createContext<I18n | null>(null);

export function I18nProvider({ children }: { children: React.ReactNode }) {
  const locale = useSyncExternalStore(subscribe, detect, () => "en" as Locale);

  // Keep <html lang/dir> in sync so the whole page mirrors for right-to-left languages.
  useEffect(() => {
    document.documentElement.lang = locale;
    document.documentElement.dir = RTL[locale] ? "rtl" : "ltr";
  }, [locale]);

  const t = useCallback(
    (key: StringKey, vars?: Record<string, string | number>) => format(STRINGS[locale][key], vars),
    [locale],
  );

  const value = useMemo(() => ({ locale, rtl: RTL[locale], t, setLocale }), [locale, t]);
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}

export function useI18n(): I18n {
  const v = useContext(Ctx);
  if (!v) throw new Error("useI18n must be used inside <I18nProvider>");
  return v;
}
