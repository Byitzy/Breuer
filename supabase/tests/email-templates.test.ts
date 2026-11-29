// Run: node --experimental-strip-types supabase/tests/email-templates.test.ts
import assert from "node:assert/strict";
import { authEmail, escapeHtml, familyInviteEmail, signInCodeEmail } from "../functions/_shared/email/templates.ts";

let passed = 0;
const t = (name: string, fn: () => void) => { fn(); passed++; console.log("ok -", name); };

t("sign-in email has the code in subject, html and text, both languages", () => {
  const e = signInCodeEmail("482913");
  assert.match(e.subject, /482913/);
  assert.equal((e.html.match(/482913/g) ?? []).length >= 2, true);
  assert.match(e.text, /482913/);
  assert.match(e.html, /lang="yi" dir="rtl"/);
  assert.match(e.html, /אריינגיין/);
});

t("codes stay left-to-right inside Yiddish", () => {
  const e = signInCodeEmail("123456");
  assert.match(e.html, /<div dir="ltr"[^>]*>123456<\/div>/);
});

t("all sign-in action types map to the code email", () => {
  for (const type of ["signup", "magiclink", "login", "invite", "recovery", "reauthentication"]) {
    assert.match(authEmail(type, "111111")!.subject, /111111/);
  }
});

t("email change uses the new-address code", () => {
  assert.match(authEmail("email_change", "111111", "222222")!.text, /222222/);
});

t("unknown types are refused", () => {
  assert.equal(authEmail("something_else", "1"), null);
});

t("user-supplied names are escaped", () => {
  const e = familyInviteEmail({ inviterName: "<script>x</script>", familyName: "A & B", code: "ABCD2345", locale: "en" });
  assert.doesNotMatch(e.html, /<script>/);
  assert.match(e.html, /A &amp; B/);
  assert.equal(escapeHtml(`"'<>&`), "&quot;&#39;&lt;&gt;&amp;");
});

t("invite email in Yiddish is right-to-left", () => {
  const e = familyInviteEmail({ inviterName: "שמואל", familyName: "ברויער", code: "ABCD2345", locale: "yi" });
  assert.match(e.html, /dir="rtl"/);
  assert.match(e.subject, /לאדנט אייך איין/);
});

console.log(`\n${passed} passed`);
