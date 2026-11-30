# Breuer

A private app for our family — feed, calendar, members — in English and
Yiddish, built three times, fully native on each platform, on one shared
backend. Web: https://breuer.center

| Folder | What | Stack |
|---|---|---|
| [`supabase/`](supabase) | Database, security rules, storage | Postgres + RLS on Supabase |
| [`web/`](web) | Web app | Next.js + TypeScript |
| [`android/`](android) | Android app | Kotlin + Jetpack Compose |
| [`ios/`](ios) | iPhone/iPad app | Swift + SwiftUI |
| [`docs/SPEC.md`](docs/SPEC.md) | What every client must do | — |
| [`docs/ENCRYPTION.md`](docs/ENCRYPTION.md) | End-to-end encryption, messaging, joint events | — |
| [`docs/EMAIL.md`](docs/EMAIL.md) | Email through Resend: setup and templates | — |
| [`docs/CLIENT-PROTOCOL.md`](docs/CLIENT-PROTOCOL.md) | Exact rules the apps follow for encrypted groups | — |

## Getting started

1. **Create a Supabase project** (supabase.com). Run
   `supabase/migrations/*.sql` (SQL editor, or `supabase db push` with the CLI).
2. **Auth → Email templates → "Magic Link"**: include the 6-digit code
   `{{ .Token }}` in the email — all three apps sign in with that code.
3. Put the project URL and publishable (anon) key into each app's config —
   see each folder's README.

## Tests

Run everything before every push (GitHub Actions is not used):

```bash
./scripts/check-all.sh
```

Or individually:

```bash
python3 scripts/check-no-emoji.py                # no emojis anywhere (strict rule)
cd supabase/tests && npm install && npm test   # security rules (16 checks)
cd web && npm test                               # web unit tests
cd android && ./gradlew testDebugUnitTest        # Android unit tests
# iOS: open in Xcode and run the BreuerTests scheme
```

## Roadmap

v1 (this): sign-in, families & invites, feed with photos, calendar with Hebrew
dates, members, English + Yiddish.

Next: push notifications · comments & reactions · photo albums · family tree &
directory (birthdays, yahrzeits) · shared lists · polls.
