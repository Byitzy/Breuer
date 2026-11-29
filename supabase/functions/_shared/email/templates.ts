// Email templates for Breuer. Plain TypeScript with no dependencies so the
// same file runs in the Supabase Edge Runtime (Deno) and in local tests (Node).
//
// Every template returns { subject, html, text }. HTML uses tables and inline
// styles because many email apps ignore <style> blocks and modern CSS.
// Auth emails are bilingual (English, then Yiddish right-to-left) because a
// brand-new person has no language preference yet.

export type Locale = "en" | "yi";

export interface RenderedEmail {
  subject: string;
  html: string;
  text: string;
}

const COLORS = {
  page: "#faf7f2",
  card: "#ffffff",
  ink: "#2a2520",
  muted: "#776d63",
  line: "#e8e1d6",
  accent: "#2f5d50",
  accentSoft: "#e3eee9",
};

const FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Arial, sans-serif";
const HEBREW_FONT = "'Arial Hebrew', 'Noto Sans Hebrew', Arial, sans-serif";

export function escapeHtml(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

/** One language block inside the card. */
function block(locale: Locale, inner: string): string {
  const rtl = locale === "yi";
  return `<div lang="${locale}" dir="${rtl ? "rtl" : "ltr"}" style="text-align:${rtl ? "right" : "left"};font-family:${rtl ? HEBREW_FONT : FONT};">${inner}</div>`;
}

function heading(text: string): string {
  return `<h1 style="margin:0 0 12px;font-size:22px;line-height:1.3;font-weight:600;color:${COLORS.ink};">${escapeHtml(text)}</h1>`;
}

function para(text: string, muted = false): string {
  return `<p style="margin:0 0 14px;font-size:16px;line-height:1.55;color:${muted ? COLORS.muted : COLORS.ink};">${escapeHtml(text)}</p>`;
}

/** Big, copyable code. Always left-to-right, even inside Yiddish text. */
function codeBox(code: string): string {
  return `<div dir="ltr" style="margin:6px 0 18px;padding:16px 12px;border-radius:12px;background:${COLORS.accentSoft};text-align:center;font-family:'SFMono-Regular',Menlo,Consolas,monospace;font-size:32px;letter-spacing:8px;font-weight:700;color:${COLORS.ink};">${escapeHtml(code)}</div>`;
}

function divider(): string {
  return `<div style="height:1px;background:${COLORS.line};margin:22px 0;"></div>`;
}

function layout(opts: { preheader: string; body: string; footer: string }): string {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light">
<title>Breuer</title>
</head>
<body style="margin:0;padding:0;background:${COLORS.page};">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;">${escapeHtml(opts.preheader)}</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:${COLORS.page};">
<tr><td align="center" style="padding:28px 16px;">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:520px;">
<tr><td style="padding:0 4px 14px;font-family:${FONT};font-size:20px;font-weight:600;color:${COLORS.accent};">Breuer <span style="font-family:${HEBREW_FONT};color:${COLORS.muted};font-weight:400;">&middot; ברויער</span></td></tr>
<tr><td style="background:${COLORS.card};border:1px solid ${COLORS.line};border-radius:16px;padding:26px 24px;">
${opts.body}
</td></tr>
<tr><td style="padding:16px 4px 0;font-family:${FONT};font-size:13px;line-height:1.5;color:${COLORS.muted};">${opts.footer}</td></tr>
</table>
</td></tr>
</table>
</body>
</html>`;
}

const FOOTER =
  `Sent by Breuer, a private family app at <a href="https://breuer.center" style="color:${COLORS.muted};">breuer.center</a>.` +
  `<div dir="rtl" lang="yi" style="font-family:${HEBREW_FONT};text-align:right;">געשיקט פון ברויער, א פריוואטע משפחה אפליקאציע.</div>`;

// ---------------------------------------------------------------------------
// Sign-in code (used for new and returning users)
// ---------------------------------------------------------------------------

export function signInCodeEmail(code: string): RenderedEmail {
  const subject = `${code} is your Breuer code | ${code} איז אייער קאוד`;
  const en = block(
    "en",
    heading("Your sign-in code") +
      para("Enter this code in the Breuer app to sign in:") +
      codeBox(code) +
      para("It works for one hour. If you did not ask for it, you can ignore this email.", true),
  );
  const yi = block(
    "yi",
    heading("אייער אריינגיין־קאוד") +
      para("שרייבט אריין דעם קאוד אין ברויער כדי אריינצוגיין:") +
      codeBox(code) +
      para("ער איז גילטיג פאר איין שעה. אויב איר האט אים נישט געבעטן, קענט איר איגנארירן דעם אימעיל.", true),
  );
  const html = layout({
    preheader: `Your code is ${code}`,
    body: en + divider() + yi,
    footer: FOOTER,
  });
  const text = [
    "Your Breuer sign-in code",
    "",
    code,
    "",
    "It works for one hour. If you did not ask for it, you can ignore this email.",
    "",
    "----",
    "",
    "אייער ברויער אריינגיין־קאוד",
    "",
    code,
    "",
    "ער איז גילטיג פאר איין שעה.",
  ].join("\n");
  return { subject, html, text };
}

// ---------------------------------------------------------------------------
// Email change confirmation (code)
// ---------------------------------------------------------------------------

export function emailChangeCodeEmail(code: string): RenderedEmail {
  const subject = `Confirm your new email: ${code} | באשטעטיגט אייער נייעם אימעיל`;
  const en = block(
    "en",
    heading("Confirm your new email address") +
      para("Enter this code in the Breuer app to confirm the change:") +
      codeBox(code) +
      para("If you did not ask for this, ignore this email and nothing will change.", true),
  );
  const yi = block(
    "yi",
    heading("באשטעטיגט אייער נייעם אימעיל אדרעס") +
      para("שרייבט אריין דעם קאוד אין ברויער כדי צו באשטעטיגן:") +
      codeBox(code) +
      para("אויב איר האט דאס נישט געבעטן, איגנארירט דעם אימעיל.", true),
  );
  return {
    subject,
    html: layout({ preheader: `Your code is ${code}`, body: en + divider() + yi, footer: FOOTER }),
    text: `Confirm your new email address\n\n${code}\n\n----\n\nבאשטעטיגט אייער נייעם אימעיל אדרעס\n\n${code}`,
  };
}

// ---------------------------------------------------------------------------
// Family invite (sent by a family admin to an email address)
// ---------------------------------------------------------------------------

export function familyInviteEmail(opts: {
  inviterName: string;
  familyName: string;
  code: string;
  locale: Locale;
}): RenderedEmail {
  const { inviterName, familyName, code, locale } = opts;
  const link = `https://breuer.center/login`;
  if (locale === "yi") {
    const body = block(
      "yi",
      heading(`${inviterName} לאדנט אייך איין צו ${familyName}`) +
        para("גייט אריין אין ברויער מיט אייער אימעיל, קלייבט \"אנשליסן זיך מיט א קאוד\", און שרייבט אריין:") +
        codeBox(code) +
        button(link, "גיין צו ברויער") +
        para("דער קאוד איז גילטיג פאר 14 טעג.", true),
    );
    return {
      subject: `${inviterName} לאדנט אייך איין צו ${familyName}`,
      html: layout({ preheader: `קאוד: ${code}`, body, footer: FOOTER }),
      text: `${inviterName} לאדנט אייך איין צו ${familyName}\n\nקאוד: ${code}\n\n${link}`,
    };
  }
  const body = block(
    "en",
    heading(`${inviterName} invited you to ${familyName}`) +
      para("Sign in to Breuer with your email, choose \"Join with a code\", and enter:") +
      codeBox(code) +
      button(link, "Open Breuer") +
      para("The code works for 14 days.", true),
  );
  return {
    subject: `${inviterName} invited you to ${familyName} on Breuer`,
    html: layout({ preheader: `Your invite code: ${code}`, body, footer: FOOTER }),
    text: `${inviterName} invited you to ${familyName} on Breuer.\n\nInvite code: ${code}\n\n${link}`,
  };
}

function button(href: string, label: string): string {
  return `<p style="margin:0 0 16px;"><a href="${escapeHtml(href)}" style="display:inline-block;padding:12px 22px;border-radius:12px;background:${COLORS.accent};color:#ffffff;text-decoration:none;font-weight:600;font-size:16px;">${escapeHtml(label)}</a></p>`;
}

// ---------------------------------------------------------------------------
// Map Supabase auth email types to templates
// ---------------------------------------------------------------------------

/**
 * Supabase sends these action types to the send-email hook. All of Breuer's
 * sign-in flows use the 6-digit code, never a link.
 */
export function authEmail(actionType: string, token: string, tokenNew?: string): RenderedEmail | null {
  switch (actionType) {
    case "signup":
    case "magiclink":
    case "login":
    case "invite":
    case "recovery":
    case "reauthentication":
      return signInCodeEmail(token);
    case "email_change":
    case "email_change_new":
      return emailChangeCodeEmail(tokenNew || token);
    default:
      return null;
  }
}
