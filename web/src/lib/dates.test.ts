import { describe, expect, it } from "vitest";
import { dayKey, groupByDay, hebrewDate, relativeTime } from "./dates";

describe("hebrewDate", () => {
  it("formats Rosh Hashanah 5787", () => {
    expect(hebrewDate(new Date(2026, 8, 12))).toBe("1 Tishri 5787");
  });
  it("formats first night of Chanukah 5787", () => {
    // 25 Kislev 5787 = Saturday, Dec 5 2026 (first candle the evening before)
    expect(hebrewDate(new Date(2026, 11, 5))).toBe("25 Kislev 5787");
  });
  it("names Adar II in a leap year", () => {
    // 14 Adar II 5784 (Purim) = March 24 2024
    expect(hebrewDate(new Date(2024, 2, 24))).toMatch(/^14 Adar II 5784$/);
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
  it("handles recent times", () => {
    expect(relativeTime(new Date(2026, 10, 29, 11, 59, 30).toISOString(), now)).toBe("just now");
    expect(relativeTime(new Date(2026, 10, 29, 11, 15).toISOString(), now)).toBe("45 min ago");
    expect(relativeTime(new Date(2026, 10, 28, 9).toISOString(), now)).toBe("Yesterday");
  });
});
