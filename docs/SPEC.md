# Breuer — v1 product spec (shared by iOS, Android, web)

Three fully native clients (SwiftUI, Jetpack Compose, Next.js) on one Supabase
backend. Every client implements the same screens and behaviour below. The
backend contract is `supabase/migrations/*.sql`; the clients never bypass it.

## Identity

- Domain: **breuer.center** (web app). App id on iOS and Android: `center.breuer.app`.

## Decisions

- **Many families, one database.** Every family is a separate space: its own
  members, posts, events and photos, isolated by row-level security. A person
  can belong to several families and switch between them. No data is ever
  shared across families.
- **Encryption, messaging, joint events:** see `docs/ENCRYPTION.md`.
- **Roles stay as three:** admin (creator; invites, removes, renames), adult
  (posts, adds events), child (posts and reads only).
- **Yiddish spelling:** everyday Chassidish style (אידיש, משפחה), no vowel marks.
- **Look:** warm and calm: cream background, forest-green accent, large
  readable text, automatic dark mode.
- **Repository rules:** no emojis anywhere; no mention of AI tools or
  assistant files; all checks run locally with `scripts/check-all.sh` (no
  GitHub Actions); work goes directly to `main`.

## Languages

English and Yiddish (`yi`, Hebrew script, right-to-left). The whole UI mirrors in
Yiddish. Default follows the device language; the Family tab lets each person
switch (web/Android: in-app picker; iOS: the app's page in Settings).

- All UI text comes from string tables; `web/src/lib/i18n/strings.ts` is the
  reference copy of every English and Yiddish string.
- Hebrew dates: English "25 Kislev 5787"; Yiddish "כ״ה כסלו תשפ״ז" (Hebrew
  numerals, ט״ו/ט״ז for 15/16, year without the thousands).
- Gregorian dates in Yiddish: "שבת, 5 דעצעמבער"; times 24-hour.
- Emails, codes and other Latin-only values stay left-to-right inside RTL text.

## Configuration

Each client reads two values, never committed:

| Value | iOS | Android | Web |
|---|---|---|---|
| Supabase URL | `Config.xcconfig` → `SUPABASE_URL` | `local.properties` → `supabase.url` | `.env.local` → `NEXT_PUBLIC_SUPABASE_URL` |
| Publishable (anon) key | `SUPABASE_ANON_KEY` | `supabase.anonKey` | `NEXT_PUBLIC_SUPABASE_ANON_KEY` |

## Backend contract

Tables (all RLS-protected): `profiles`, `families`, `family_members`, `invites`,
`posts`, `events`. Storage bucket `family-media` (private).

RPCs:
- `create_family(family_name text) → families row` — caller becomes `admin`.
- `create_invite(fid uuid, invite_role member_role default 'adult') → invites row` — admins only.
- `accept_invite(invite_code text) → uuid` (family id) — case-insensitive.

Roles: `admin` (everything), `adult` (post, create events), `child` (post, read).

Images: upload to `family-media` at `<family_id>/posts/<uuid>.jpg` (JPEG,
longest side ≤ 2048px), store that path in `posts.image_path`, display via a
signed URL (1 hour).

## Screens

1. **Sign in.** Email field → "Send code" (`signInWithOtp`, `shouldCreateUser: true`)
   → 6-digit code field → "Verify" (`verifyOtp`, type `email`). No passwords, no
   deep links — the code works the same on every platform.
   *Supabase dashboard: Auth → Email template must include `{{ .Token }}`.*

2. **Onboarding** (signed in, no family yet, or "Add family" from the switcher).
   - "Your name" (updates `profiles.display_name`; prefilled).
   - Two actions: **Create a family** (name → `create_family`) or
     **Join with a code** (8-char code → `accept_invite`).

3. **Main** — tab bar / bottom nav / top nav with three tabs, plus a family
   switcher when the user belongs to more than one family. Current family is
   remembered locally.

   **Feed tab**
   - Composer at top: text + optional photo → insert into `posts`.
   - List newest first, 30 at a time (pull/scroll for more), each showing
     author display name, relative time, body, image.
   - Author or admin can delete (confirm first).
   - New posts appear live (realtime subscription on `posts` filtered by family),
     or at minimum on pull-to-refresh.

   **Calendar tab**
   - Upcoming events (`starts_at >= start of today`) ascending, grouped by day.
   - Each day header shows the Gregorian date **and the Hebrew date**
     (e.g. "Saturday, December 5 · 25 Kislev 5787"), using the platform's built-in
     Hebrew calendar: iOS `Calendar(identifier: .hebrew)`, Android
     `android.icu.util.HebrewCalendar`, web `Intl.DateTimeFormat('en-u-ca-hebrew')`.
   - "New event" (hidden for `child`): title, all-day toggle, start, optional end,
     location, description.
   - Creator or admin can delete.

   **Family tab**
   - Family name, member list (display name, role badge).
   - Admins: "Invite" → choose role (adult/child) → shows the code with a
     share/copy action and its expiry.
   - Edit my display name. Sign out. Leave family (confirm).

## Non-goals for v1

Push notifications, comments/reactions, albums, family tree, offline mode. (Planned next — see README roadmap.)
