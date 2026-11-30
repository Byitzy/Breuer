import type { Locale } from "./i18n/strings";

// ---------------------------------------------------------------------------
// Hebrew calendar
// ---------------------------------------------------------------------------

/** ICU's English Hebrew-calendar month names → Hebrew script. */
const HEBREW_MONTHS: Record<string, string> = {
  Tishri: "תשרי",
  Heshvan: "חשון",
  Kislev: "כסלו",
  Tevet: "טבת",
  Shevat: "שבט",
  "Adar I": "אדר א׳",
  "Adar II": "אדר ב׳",
  Adar: "אדר",
  Nisan: "ניסן",
  Iyar: "אייר",
  Sivan: "סיון",
  Tamuz: "תמוז",
  Av: "אב",
  Elul: "אלול",
};

const ONES = ["", "א", "ב", "ג", "ד", "ה", "ו", "ז", "ח", "ט"];
const TENS = ["", "י", "כ", "ל", "מ", "נ", "ס", "ע", "פ", "צ"];
const HUNDREDS = ["", "ק", "ר", "ש", "ת"];

/** 1–999 as Hebrew numerals with geresh/gershayim: 25 → כ״ה, 15 → ט״ו, 787 → תשפ״ז. */
export function hebrewNumeral(n: number): string {
  if (!Number.isInteger(n) || n < 1 || n > 999) throw new RangeError(`hebrewNumeral: ${n}`);
  let letters = "";
  let h = Math.floor(n / 100);
  while (h > 4) {
    letters += "ת";
    h -= 4;
  }
  letters += HUNDREDS[h];
  const rest = n % 100;
  if (rest === 15) letters += "טו";
  else if (rest === 16) letters += "טז";
  else letters += TENS[Math.floor(rest / 10)] + ONES[rest % 10];
  return letters.length === 1 ? `${letters}׳` : `${letters.slice(0, -1)}״${letters.slice(-1)}`;
}

function hebrewParts(d: Date): { day: number; month: string; year: number } {
  const parts = new Intl.DateTimeFormat("en-u-ca-hebrew", {
    day: "numeric",
    month: "long",
    year: "numeric",
  }).formatToParts(d);
  const get = (t: string) => parts.find((p) => p.type === t)?.value ?? "";
  return { day: Number(get("day")), month: get("month"), year: Number(get("year")) };
}

/** English: "25 Kislev 5787". Yiddish: "כ״ה כסלו תשפ״ז". */
export function hebrewDate(d: Date, locale: Locale = "en"): string {
  const { day, month, year } = hebrewParts(d);
  if (locale === "yi") {
    return `${hebrewNumeral(day)} ${HEBREW_MONTHS[month] ?? month} ${hebrewNumeral(year % 1000)}`;
  }
  return `${day} ${month} ${year}`;
}

// ---------------------------------------------------------------------------
// Gregorian calendar (Yiddish names are our own; browser support for "yi" is patchy)
// ---------------------------------------------------------------------------

const YI_WEEKDAYS = ["זונטיק", "מאנטיק", "דינסטיק", "מיטוואך", "דאנערשטיק", "פרייטיק", "שבת"];
const YI_MONTHS = [
  "יאנואר",
  "פעברואר",
  "מערץ",
  "אפריל",
  "מיי",
  "יוני",
  "יולי",
  "אויגוסט",
  "סעפטעמבער",
  "אקטאבער",
  "נאוועמבער",
  "דעצעמבער",
];

/** "December 5" / "5 דעצעמבער" (year added when not the current year). */
export function shortDate(d: Date, locale: Locale = "en", now = new Date()): string {
  const withYear = d.getFullYear() !== now.getFullYear();
  if (locale === "yi") return `${d.getDate()} ${YI_MONTHS[d.getMonth()]}${withYear ? ` ${d.getFullYear()}` : ""}`;
  return d.toLocaleDateString("en-US", { month: "long", day: "numeric", ...(withYear ? { year: "numeric" } : {}) });
}

/** "Saturday, December 5" / "שבת, 5 דעצעמבער". */
export function gregorianHeading(d: Date, locale: Locale = "en", now = new Date()): string {
  if (locale === "yi") return `${YI_WEEKDAYS[d.getDay()]}, ${shortDate(d, locale, now)}`;
  return d.toLocaleDateString("en-US", {
    weekday: "long",
    month: "long",
    day: "numeric",
    ...(d.getFullYear() !== now.getFullYear() ? { year: "numeric" } : {}),
  });
}

/** "6:30 PM" in English, "18:30" in Yiddish. */
export function timeOfDay(d: Date, locale: Locale = "en"): string {
  return d.toLocaleTimeString(locale === "yi" ? "en-GB" : "en-US", { hour: "numeric", minute: "2-digit" });
}

/** Local-midnight key "YYYY-MM-DD". */
export function dayKey(d: Date): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

export function startOfToday(now = new Date()): Date {
  return new Date(now.getFullYear(), now.getMonth(), now.getDate());
}

/** Group items by local calendar day, preserving input order. */
export function groupByDay<T>(items: T[], dateOf: (t: T) => Date): { day: Date; items: T[] }[] {
  const groups = new Map<string, { day: Date; items: T[] }>();
  for (const it of items) {
    const d = dateOf(it);
    const k = dayKey(d);
    if (!groups.has(k)) groups.set(k, { day: new Date(d.getFullYear(), d.getMonth(), d.getDate()), items: [] });
    groups.get(k)!.items.push(it);
  }
  return [...groups.values()];
}

export type RelativeTime =
  | { kind: "just_now" }
  | { kind: "minutes_ago"; n: number }
  | { kind: "hours_ago"; n: number }
  | { kind: "yesterday" }
  | { kind: "date"; date: Date };

/** Bucket a timestamp for "just now", "5 min ago", "3 h ago", "Yesterday", or a date. */
export function relativeTime(iso: string, now = new Date()): RelativeTime {
  const d = new Date(iso);
  const s = Math.round((now.getTime() - d.getTime()) / 1000);
  if (s < 60) return { kind: "just_now" };
  if (s < 3600) return { kind: "minutes_ago", n: Math.floor(s / 60) };
  if (s < 86400) return { kind: "hours_ago", n: Math.floor(s / 3600) };
  if (dayKey(d) === dayKey(new Date(now.getTime() - 86400000))) return { kind: "yesterday" };
  return { kind: "date", date: d };
}

/** Value for <input type="datetime-local"> / "date" in local time. */
export function localInput(d: Date, dateOnly = false) {
  const p = (n: number) => String(n).padStart(2, "0");
  const date = `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
  return dateOnly ? date : `${date}T${p(d.getHours())}:${p(d.getMinutes())}`;
}

/** Parses an <input> value in local time. */
export function parseLocal(value: string, dateOnly: boolean): Date {
  // new Date("YYYY-MM-DD") would be UTC; add a time so it's parsed as local.
  return new Date(dateOnly ? `${value}T00:00` : value);
}
