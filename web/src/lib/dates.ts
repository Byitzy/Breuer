/** "25 Kislev 5787" — uses the browser's built-in Hebrew calendar. */
export function hebrewDate(d: Date): string {
  const parts = new Intl.DateTimeFormat("en-u-ca-hebrew", {
    day: "numeric",
    month: "long",
    year: "numeric",
  }).formatToParts(d);
  const get = (t: string) => parts.find((p) => p.type === t)?.value ?? "";
  return `${get("day")} ${get("month")} ${get("year")}`.trim();
}

/** "Sunday, December 6" (year added when not the current year). */
export function gregorianHeading(d: Date, now = new Date()): string {
  return d.toLocaleDateString("en-US", {
    weekday: "long",
    month: "long",
    day: "numeric",
    ...(d.getFullYear() !== now.getFullYear() ? { year: "numeric" } : {}),
  });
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

/** "just now", "5 min ago", "3 h ago", "Yesterday", or a date. */
export function relativeTime(iso: string, now = new Date()): string {
  const d = new Date(iso);
  const s = Math.round((now.getTime() - d.getTime()) / 1000);
  if (s < 60) return "just now";
  if (s < 3600) return `${Math.floor(s / 60)} min ago`;
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`;
  if (dayKey(d) === dayKey(new Date(now.getTime() - 86400000))) return "Yesterday";
  return d.toLocaleDateString("en-US", {
    month: "short",
    day: "numeric",
    ...(d.getFullYear() !== now.getFullYear() ? { year: "numeric" } : {}),
  });
}

export function timeOfDay(d: Date): string {
  return d.toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
}
