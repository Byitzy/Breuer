# Breuer — web

Next.js (App Router) + Supabase. Implements [`docs/SPEC.md`](../docs/SPEC.md).

## Run locally

```bash
cp .env.example .env.local   # fill in your Supabase URL + publishable (anon) key
npm install
npm run dev                  # http://localhost:3000
```

## Checks

```bash
npm test          # unit tests (Hebrew dates, grouping, relative time)
npm run lint
npm run typecheck
npm run build
```

## Layout

- `src/components/AppProvider.tsx` — session, profile, families, current family
- `src/app/login` — email + 6-digit code sign-in
- `src/app/onboarding` — your name, create a family or join with a code
- `src/app/(main)/feed | calendar | family` — the three tabs
- `src/lib/dates.ts` — Hebrew/Gregorian date helpers

## Deploy

Vercel: import the repo, set the root directory to `web/`, add the two
`NEXT_PUBLIC_SUPABASE_*` environment variables.
