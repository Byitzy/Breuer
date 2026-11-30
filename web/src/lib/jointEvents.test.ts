import { describe, expect, it } from "vitest";
import { STRINGS } from "./i18n/strings";
import { joinNames } from "./jointEvents";

describe("joinNames", () => {
  const en = (first: string, last: string) => STRINGS.en.names_and.replace("{first}", first).replace("{last}", last);
  const yi = (first: string, last: string) => STRINGS.yi.names_and.replace("{first}", first).replace("{last}", last);

  it("names the linked families", () => {
    expect(joinNames([], en)).toBe("");
    expect(joinNames(["Breuer"], en)).toBe("Breuer");
    expect(joinNames(["Breuer", "Klein"], en)).toBe("Breuer and Klein");
    expect(joinNames(["Breuer", "Klein", "Weiss"], en)).toBe("Breuer, Klein and Weiss");
    expect(joinNames(["ברויער", "קליין"], yi)).toBe("ברויער און קליין");
  });
});
