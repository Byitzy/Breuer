# Email

Every email Breuer sends goes through **Resend**, from `family@breuer.center`,
using our own templates in English and Yiddish.

## How it works

- **Sign-in codes (and email-change codes):** Supabase Auth does not send
  emails itself. Its "send email" hook calls our Edge Function
  `send-email` (`supabase/functions/send-email`), which checks the request's
  signature, renders the template and sends it with the Resend API.
- **Templates:** `supabase/functions/_shared/email/templates.ts`. Plain
  TypeScript, inline styles and tables so they display correctly in Gmail,
  Outlook and Apple Mail. Sign-in emails are bilingual because a new person
  has no language yet; later emails (invites, reminders) use the person's
  language.
- **Tests:** `supabase/tests/email-templates.test.ts` (part of
  `scripts/check-all.sh`).

## One-time setup

1. **Resend: add the domain.** resend.com > Domains > Add domain >
   `breuer.center`. Resend shows a few DNS records (MX, TXT/SPF, DKIM). The
   domain's DNS is on Vercel: either paste the records to whoever maintains
   the project to add, or add them in Vercel > Domains > breuer.center > DNS.
   Then click Verify in Resend.
2. **Resend: create an API key** with "Sending access" for breuer.center.
3. **Supabase: store the key.** Dashboard > project "family centre" >
   Edge Functions > Secrets > add `RESEND_API_KEY`.
4. **Supabase: turn on the hook.** Authentication > Hooks > "Send Email hook"
   > HTTPS > URL
   `https://eluzwnhhuscolsosxemh.supabase.co/functions/v1/send-email`.
   Generate the secret, copy it, and add it under Edge Functions > Secrets as
   `SEND_EMAIL_HOOK_SECRET`. Save the hook.
5. **Supabase: Site URL.** Authentication > URL Configuration > Site URL
   `https://www.breuer.center`.

With the hook on, Supabase's own email templates and SMTP settings are not
used, so nothing needs changing there.

## Deploying the function

The function is deployed to the live project. After changing a template or
the function, redeploy `send-email` (Supabase CLI:
`supabase functions deploy send-email --no-verify-jwt`). It checks the hook
signature itself, so it does not require a user's sign-in token.
