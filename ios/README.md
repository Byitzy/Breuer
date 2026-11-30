# Breuer for iOS

Native SwiftUI client for Breuer. It implements the screens in
[`docs/SPEC.md`](../docs/SPEC.md) against the Supabase backend in
[`supabase/migrations`](../supabase/migrations).

- Swift 6 (strict concurrency), SwiftUI, Observation, async/await
- iOS 17.0+, iPhone and iPad
- [supabase-swift](https://github.com/supabase/supabase-swift) pinned to **2.55.6**
- End-to-end encrypted family feed, chats, joint events and the good-terms tracker on the
  shared crypto core in [`../crypto`](../crypto) (Rust, OpenMLS), linked as a static
  `BreuerCrypto.xcframework`
- Bundle id `center.breuer.app`
- English and Yiddish (`yi`, right-to-left) through String Catalogs

## Requirements

- macOS with **Xcode 16.3 or newer**. supabase-swift 2.55.x uses `swift-tools-version: 6.1`.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from
  `project.yml` and is not committed.

- [rustup](https://rustup.rs) (stable Rust) to build the crypto core.

```sh
brew install xcodegen
```

## Setup

```sh
cd ios
cp Config.example.xcconfig Config.xcconfig   # gitignored
# edit Config.xcconfig: SUPABASE_URL and SUPABASE_ANON_KEY
./scripts/build-crypto.sh                     # builds ../crypto into Vendor/ (gitignored)
xcodegen                                      # writes Breuer.xcodeproj
open Breuer.xcodeproj
```

`scripts/build-crypto.sh` builds `../crypto` for `aarch64-apple-ios`,
`aarch64-apple-ios-sim` and `x86_64-apple-ios`, makes
`Vendor/BreuerCrypto.xcframework` (static library plus the generated C header and
module map, Clang module `BreuerCryptoFFI`) and copies the generated Swift binding to
`Vendor/BreuerCrypto/BreuerCrypto.swift`. `project.yml` compiles that file into the app
and links the xcframework. Run the script again whenever `crypto/` changes, then
`xcodegen`.

Choose the **Breuer** scheme and a simulator or device, then Run (⌘R). To sign for a
real device, set your team under Signing & Capabilities. Tests run with ⌘U.

Run `xcodegen` again whenever you add or remove files, or change `project.yml`.

### Config.xcconfig

```
SUPABASE_URL = https:/$()/your-project-ref.supabase.co
SUPABASE_ANON_KEY = your-publishable-anon-key
```

In `.xcconfig` files, `//` starts a comment. A plain `https://…` would be cut off after
`https:`, so the URL is written as `https:/$()/…`. `$()` expands to nothing.

The committed `Breuer.xcconfig` holds empty defaults and does an optional
`#include? "Config.xcconfig"`. Info.plist reads the values through build-setting
substitution (`SupabaseURL = $(SUPABASE_URL)`, `SupabaseAnonKey = $(SUPABASE_ANON_KEY)`).
If they are missing or still placeholders, the app opens on a "Supabase isn't
configured" screen instead of crashing.

### Supabase dashboard

Sign-in uses a 6-digit email code, with no magic links or deep links. In
**Authentication → Email Templates**, the *Magic Link* template (and *Confirm signup*,
for new users) must include the code:

```html
<p>Your Breuer code is: <strong>{{ .Token }}</strong></p>
```

## Localization

- All user-facing text is in `Breuer/Resources/Localizable.xcstrings` under stable
  semantic keys (for example `feed.composer.post`) with English values. Info.plist
  strings, such as the photo-library prompt, are in `InfoPlist.xcstrings`.
- To add Yiddish, open the catalogs in Xcode and fill in the `yi` column. `yi` is
  already declared in `CFBundleLocalizations` and in the catalogs, so `xcodegen` lists
  it as a known region.
- Layout uses leading/trailing throughout, so SwiftUI mirrors it for right-to-left
  languages automatically.
- People choose the app language in the iOS Settings app under Breuer → Language. The
  Family tab has an **App language** row that opens that page.
- Hebrew dates follow the app language:
  - English: `25 Kislev 5787`, with month names from the system Hebrew calendar.
  - Yiddish: `כ״ה כסלו תשפ״ז`, with Hebrew numerals, the year without the thousands, and
    15/16 written as ט״ו/ט״ז.
- Gregorian dates and times use the current locale.

## Project layout

```
ios/
  project.yml                XcodeGen spec (app + unit-test target, SPM dependency)
  Breuer.xcconfig            committed defaults, includes Config.xcconfig if present
  Config.example.xcconfig    template for the gitignored Config.xcconfig
  Breuer/
    App/                     @main app, Info.plist-backed configuration
    Models/                  Codable rows and RPC parameters (snake_case CodingKeys)
    Logic/                   pure Swift: Hebrew dates, grouping, permissions, input rules
    Secure/
      Core/                  encryption protocol (docs/CLIENT-PROTOCOL.md), Foundation only:
                             SecureCore actor (+Chats, +Terms), rules (ChatRules, TermsRules),
                             message and backup JSON, bytea, server and store protocols
      Crypto/                adapter from the generated binding to the core's protocols
      Services/              Supabase server (also joint events), Keychain vault, SwiftData store
                             of posts, chat messages and tracker keys
    Services/                Supabase client, repository (tables, RPCs), image downscaling
    State/                   @MainActor @Observable view models (AppModel, SecureModel, ...)
    Views/                   SwiftUI screens
    Resources/               asset catalog, String Catalogs
    Info.plist
  BreuerTests/               XCTest: pure logic, protocol rules, and the protocol end to end
                             (several phones on the real crypto core and an in-memory server
                             that follows the database rules): feed, chats, joint events,
                             tracker visibility and audience changes
  scripts/build-crypto.sh    builds ../crypto into Vendor/
  Vendor/                    generated, gitignored
```

## Behaviour notes

- **Encrypted feed:** each post is an MLS application message in the family's group
  (`mls_messages`), JSON as in `docs/CLIENT-PROTOCOL.md` section 5. Decrypted posts are
  kept in a SwiftData store on the phone (a message can be decrypted only once) and shown
  30 at a time, newest first. New messages and welcomes arrive through Realtime inserts
  on `mls_messages` (filtered by `group_id`) and `mls_welcomes` (filtered by
  `recipient_device`), plus a catch-up fetch on open and pull to refresh; deletions
  through Realtime deletes and a check of the loaded posts. Once a minute while the feed
  is open the phone reconciles the group's devices with `group_members`, tops up key
  packages and writes the encrypted backup.
- **Photos:** picked with `PhotosPicker`, downscaled to JPEG (longest side at most
  2048 px) plus a 400 px thumbnail, each encrypted on the phone (AES-256-GCM, fresh key)
  and uploaded to `encrypted-media/<group_id>/<uuid>`. The keys travel inside the
  encrypted post. Decrypted photos are cached in memory only.
- **Device setup:** the first device makes the identity key and shows a 24-word
  recovery code once (hidden while the app is in the background); later devices are
  approved by scanning their QR code from Family > Devices (both screens show a 6-digit
  code to compare) or restored with the recovery code. Family > Devices lists and
  removes devices. Secrets: the device state is sealed by the crypto core with a key in
  the Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and stored in
  Application Support, excluded from backups. Nothing secret or decrypted is logged.
- **Interop formats** shared with web and Android: device lists are stored as
  `"BRDL" || 0x01 || identity key || signed list` (keys pinned on first use), the QR code
  text is `BRLINK1.<link request id>.<base64url LinkRequest>`.
- **Calendar:** shows events from the start of today, grouped by local day. All-day
  events are stored at local midnight. "New event" is hidden for children.
- **Deleting:** the post's author or a family admin can delete a post (its
  `mls_messages` row and its photos); in a joint event's feed, admins of a linked family
  can, and the event's creator or an
  admin can delete an event. Both ask for confirmation first. The old plaintext `posts`
  table and `family-media` bucket are no longer used.
- **Chats** (`docs/CLIENT-PROTOCOL.md` section 7, phones only): direct chats (one per pair;
  `create_chat` returns the existing one) and group chats with anyone who shares a family or
  an active joint event. Each chat is its own MLS group, founded by the creating phone;
  reconciliation adds every member's phones and never web devices. Messages (text, photos,
  replies) and group names (`chat_title`, newest wins) are kept in SwiftData; the list shows
  the name (or the other people), last message, time and an unread count kept on the phone.
  Leaving uses `leave_chat`; the others' phones remove the leaver's devices. The phone that
  adds someone sends the current `chat_title` again so the new member sees the name. One
  realtime channel (`SecureModel.listenEverywhere`) covers all groups: `mls_messages` inserts
  and deletes, welcomes for this device, `group_members` changes, and changes to `chats`,
  `chat_members`, `joint_events`, `joint_event_members` and `joint_event_schedule` (the lists
  reload), plus a once-a-minute pass over every local group.
- **Joint events** (section 8): Events tab. Admins create an event and share an 8-character
  link code; an admin of another family accepts it. Members of linked families join or leave;
  admins of a linked family remove people and archive (read-only afterwards). Each event has a
  schedule with Hebrew dates (adult or admin members edit), an encrypted feed (same screen as
  the family feed) and an encrypted chat. The linked families show by name ("Breuer and
  Klein"; in Yiddish with "און"); a name that cannot be read shows as "Another family".
- **Good-terms tracker** (section 9): off by default; an admin switches it on in the Family
  tab. Entries (person, status, note, since) are encrypted with a fresh attachment key; "Only
  me" keys go into the backup's `terms_keys`, the other audiences get `terms_key` messages in
  the pair, family or circle group. The circle holds everyone whose newest entry is great or
  fine, kept only while there is a circle entry; the form warns that everyone on it can see
  who else is. When devices join an audience group the author's phone re-sends the current
  keys; when devices leave it re-encrypts the entries with new keys; once a day it re-sends if
  the membership changed. Keys are used only when sent by the entry's author (or restored from
  the person's own backup). "Shared with me" lists entries others let this person read.
- **Backup history** (`docs/CLIENT-PROTOCOL.md` section 1a, the same shape in every app):
  posts, `chats` (chat messages and titles), `terms_keys` and deleted ids. Merging before an
  upload keeps whatever this app does not use (unknown top-level keys, entries it cannot read,
  and fields of an entry it does not know), so it never erases another app's data.
- **Families:** the selected family is remembered in `UserDefaults` (`selectedFamilyId`).
  The family switcher appears in the toolbar when you belong to more than one family.
