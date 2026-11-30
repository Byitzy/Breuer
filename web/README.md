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
npm test          # unit tests: dates, strings, and the encryption protocol
                  # (real WebAssembly crypto in Node against an in-memory fake server)
npm run lint
npm run typecheck
npm run build
npm run e2e       # browser check of the encrypted feed (see below)
```

### End-to-end check (`npm run e2e`)

`e2e/feed-e2e.mjs` starts `e2e/fake-supabase.mjs` (an in-memory fake of the
Supabase auth, REST, RPC and storage endpoints with the migrations' rules:
row-level security, `post_mls_message` compare-and-set, `claim_key_package`,
welcomes, link requests; no realtime, so the app falls back to polling),
runs `next dev` against it on port 3210 (`E2E_PORT` to change), and drives
two Chromium contexts with Playwright: two family members set up encryption,
one founds the family group, the other's browser is added, both read each
other's encrypted posts (one with a photo), a second browser is approved by
QR request and 6-digit code, and the fake server is checked to hold no
plaintext. Needs Playwright with Chromium (`require("playwright")` must
work); `E2E_HEADED=1` shows the browsers. Takes about a minute.

## Encryption (steps 3 and 4)

The feed is end-to-end encrypted (`docs/CLIENT-PROTOCOL.md`). The calendar,
members and invites stay server-readable.

- `src/lib/crypto/e2ee.ts`: the protocol: device setup (first device and
  recovery code, approval from another device, recovery code), key package
  stock, group founding, membership reconciliation, receiving, posts,
  photos, deletion, backups.
- `src/lib/crypto/server.ts`: every Supabase call it makes.
- `src/lib/crypto/formats.ts`: post JSON, the QR text, the published device list.
- `src/lib/crypto/kv.ts`, `vault.ts`: IndexedDB, and a non-extractable
  WebCrypto key that wraps the device state key, the backup key and the
  local copy of decrypted posts.
- `src/components/E2EEProvider.tsx`, `src/components/e2ee/`, `src/app/setup`:
  the UI ("Set up encryption on this device", recovery code, approving a
  device by QR code or pasted text, Devices on the Family tab).

The WebAssembly core is a committed copy of `crypto/pkg-web` in
`src/lib/crypto/pkg/` (Vercel cannot build Rust). After rebuilding it
(`crypto/scripts/build-web.sh`), run `npm run sync-crypto`; a unit test
fails while the copy differs. The module is imported lazily in the browser
only; the bundler emits the `.wasm` as a hashed static file.

## Joint events and the "good terms" tracker (steps 6 and 6b)

- Events tab (`src/app/(main)/events`, `src/components/events/EventsView.tsx`,
  `src/lib/jointEvents.ts`): joint events of the person's families; admins
  create one, share a one-time link code, or link one of their families with
  a code; members join or leave; admins of a linked family remove members and
  archive. Each event has a schedule (server-readable, Hebrew dates) and an
  encrypted event feed (`event_feed` group, same posts and photos as the
  family feed, `src/components/EncryptedFeed.tsx`). No chat on the web.
- Good terms (`src/app/(main)/family/terms`, admin switch on the Family tab,
  `src/lib/termsTracker.ts`): entries are attachment-encrypted; keys go to the
  author's backup (`terms_keys`) and, unless "only me", as `terms_key`
  messages in the pair, family or circle group. The circle group follows the
  author's great/fine entries; after a change every circle entry gets a new
  key. Code: `listTerms` / `saveTerms` / `deleteTerms` in `e2ee.ts`.
- Tests: `src/lib/crypto/events-terms.test.ts`; `npm run e2e` also links an
  event across two families in two browsers and checks a tracker entry.

## Layout

- `src/components/AppProvider.tsx` — session, profile, families, current family
- `src/app/login` — email + 6-digit code sign-in
- `src/app/onboarding` — your name, create a family or join with a code
- `src/app/setup` — set up encryption on this browser
- `src/app/(main)/feed | calendar | events | family` — the four tabs
- `src/lib/dates.ts` — Hebrew/Gregorian date helpers

## Deploy

Vercel: import the repo, set the root directory to `web/`, add the two
`NEXT_PUBLIC_SUPABASE_*` environment variables.
