// Supabase "send email" auth hook: Supabase Auth calls this function instead
// of sending its own emails. We verify the call really comes from Supabase,
// render our template and send it through Resend.
//
// Secrets (Supabase dashboard > Edge Functions > Secrets):
//   RESEND_API_KEY          Resend API key with sending access
//   SEND_EMAIL_HOOK_SECRET  shown when the hook is enabled (v1,whsec_...)
// Optional:
//   EMAIL_FROM              defaults to "Breuer <family@breuer.center>"

import { Webhook } from "npm:standardwebhooks@1.0.0";
import { authEmail } from "../_shared/email/templates.ts";

const FROM = Deno.env.get("EMAIL_FROM") ?? "Breuer <family@breuer.center>";

interface HookPayload {
  user: { email: string; new_email?: string };
  email_data: {
    token: string;
    token_hash: string;
    redirect_to: string;
    email_action_type: string;
    site_url: string;
    token_new?: string;
    token_hash_new?: string;
  };
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function hookError(status: number, message: string): Response {
  return json({ error: { http_code: status, message } }, status);
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return hookError(405, "Method not allowed");

  const secret = Deno.env.get("SEND_EMAIL_HOOK_SECRET");
  const apiKey = Deno.env.get("RESEND_API_KEY");
  if (!secret || !apiKey) return hookError(500, "Email sending is not configured");

  const raw = await req.text();
  let payload: HookPayload;
  try {
    const wh = new Webhook(secret.replace("v1,whsec_", ""));
    payload = wh.verify(raw, Object.fromEntries(req.headers)) as HookPayload;
  } catch {
    return hookError(401, "Invalid signature");
  }

  const { user, email_data } = payload;
  const email = authEmail(email_data.email_action_type, email_data.token, email_data.token_new);
  if (!email) return hookError(400, `Unsupported email type: ${email_data.email_action_type}`);

  // For an email change the code goes to the new address.
  const to =
    email_data.email_action_type.startsWith("email_change") && user.new_email ? user.new_email : user.email;

  const res = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: `Bearer ${apiKey}`, "Content-Type": "application/json" },
    body: JSON.stringify({ from: FROM, to: [to], subject: email.subject, html: email.html, text: email.text }),
  });
  if (!res.ok) {
    const detail = await res.text();
    console.error("Resend error", res.status, detail);
    return hookError(502, "Could not send email");
  }
  return json({});
});
