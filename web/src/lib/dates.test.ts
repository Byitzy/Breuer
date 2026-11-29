import { describe, expect, it } from "vitest";
import { dayKey, gregorianHeading, groupByDay, hebrewDate, hebrewNumeral, relativeTime } from "./dates";
import { STRINGS } from "./i18n/strings";

describe("hebrewNumeral", () => {
  it.each([
    [1, "א׳"],
    [10, "י׳"],
    [15, "ט״ו"],
    [16, "ט״ז"],
    [25, "כ״ה"],
    [30, "ל׳"],
    [787, "תשפ״ז"],
    [784, "תשפ״ד"],
    [515, "תקט״ו"],
    [900, "תת״ק"],
  ])("%i → %s", (n, s) => expect(hebrewNumeral(n)).toBe(s));
});

describe("hebrewDate", () => {
  it("Rosh Hashanah 5787", () => {
    expect(hebrewDate(new Date(2026, 8, 12))).toBe("1 Tishri 5787");
    expect(hebrewDate(new Date(2026, 8, 12), "yi")).toBe("א׳ תשרי תשפ״ז");
  });
  it("25 Kislev 5787 is Saturday Dec 5 2026 (first candle the evening before)", () => {
    expect(hebrewDate(new Date(2026, 11, 5))).toBe("25 Kislev 5787");
    expect(hebrewDate(new Date(2026, 11, 5), "yi")).toBe("כ״ה כסלו תשפ״ז");
  });
  it("names Adar II in a leap year", () => {
    expect(hebrewDate(new Date(2024, 2, 24))).toBe("14 Adar II 5784");
    expect(hebrewDate(new Date(2024, 2, 24), "yi")).toBe("י״ד אדר ב׳ תשפ״ד");
  });
  it("uses the 15/16 forms", () => {
    expect(hebrewDate(new Date(2026, 9, 3), "yi")).toBe("כ״ב תשרי תשפ״ז");
    expect(hebrewDate(new Date(2027, 3, 22), "yi")).toBe("ט״ו ניסן תשפ״ז");
  });
});

describe("gregorianHeading", () => {
  const now = new Date(2026, 10, 29);
  it("English and Yiddish", () => {
    expect(gregorianHeading(new Date(2026, 11, 5), "en", now)).toBe("Saturday, December 5");
    expect(gregorianHeading(new Date(2026, 11, 5), "yi", now)).toBe("שבת, 5 דעצעמבער");
    expect(gregorianHeading(new Date(2027, 0, 3), "yi", now)).toBe("זונטיק, 3 יאנואר 2027");
  });
});

describe("groupByDay", () => {
  it("groups by local day in order", () => {
    const items = [new Date(2026, 11, 6, 9), new Date(2026, 11, 6, 18), new Date(2026, 11, 7, 10)];
    const g = groupByDay(items, (d) => d);
    expect(g.map((x) => [dayKey(x.day), x.items.length])).toEqual([
      ["2026-12-06", 2],
      ["2026-12-07", 1],
    ]);
  });
});

describe("relativeTime", () => {
  const now = new Date(2026, 10, 29, 12, 0, 0);
  it("buckets recent times", () => {
    expect(relativeTime(new Date(2026, 10, 29, 11, 59, 30).toISOString(), now)).toEqual({ kind: "just_now" });
    expect(relativeTime(new Date(2026, 10, 29, 11, 15).toISOString(), now)).toEqual({ kind: "minutes_ago", n: 45 });
    expect(relativeTime(new Date(2026, 10, 28, 9).toISOString(), now)).toEqual({ kind: "yesterday" });
  });
});

describe("strings", () => {
  it("every language has every key, non-empty, with the same placeholders", () => {
    const placeholders = (s: string) => [...s.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();
    for (const [key, enValue] of Object.entries(STRINGS.en)) {
      const yiValue = STRINGS.yi[key as keyof typeof STRINGS.en];
      expect(yiValue, key).toBeTruthy();
      expect(placeholders(yiValue), key).toEqual(placeholders(enValue));
    }
  });
});
