# Breuer for Android

Native Android client for Breuer, the private family app. Kotlin, Jetpack Compose
(Material 3), a single activity with Navigation Compose, one ViewModel per screen, and
[supabase-kt](https://github.com/supabase-community/supabase-kt) for auth, database,
storage and realtime. The screens and behaviour follow [`docs/SPEC.md`](../docs/SPEC.md);
the backend contract is [`supabase/migrations`](../supabase/migrations).

## Requirements

- JDK 17 or newer (the build is tested with JDK 21)
- Android SDK with **platform `android-37.2`** and **build-tools `37.0.0`**
  (Android Studio installs these on first sync; on the command line use
  `sdkmanager "platforms;android-37.2" "build-tools;37.0.0" "platform-tools"`)
- Nothing else: the Gradle wrapper downloads Gradle 9.8.2 itself

## Setup

1. Copy the example configuration and fill it in:

   ```sh
   cp local.properties.example local.properties
   ```

   | Key | Value |
   |---|---|
   | `sdk.dir` | Path to your Android SDK (Android Studio writes this for you) |
   | `supabase.url` | Supabase project URL, e.g. `https://abcd1234.supabase.co` |
   | `supabase.anonKey` | The project's publishable (anon) key |

   `local.properties` is git-ignored; never commit it. The two Supabase values are
   compiled into `BuildConfig.SUPABASE_URL` / `BuildConfig.SUPABASE_ANON_KEY`. Without
   them the app builds but shows an "App not configured" screen.

2. In the Supabase dashboard, make sure **Auth -> Email templates -> Magic link** includes
   `{{ .Token }}`, so the email contains the 6-digit code (the app does not use deep links).

## Build and run

```sh
./gradlew assembleDebug          # APK at app/build/outputs/apk/debug/app-debug.apk
./gradlew installDebug           # install on a connected device or emulator
./gradlew testDebugUnitTest      # JVM unit tests
./gradlew lintDebug              # Android lint (report in app/build/reports/)
```

Or open the `android/` folder in Android Studio and press Run.

## What is where

```
app/src/main/java/center/breuer/app/
  BreuerApplication.kt     app container (Supabase client, repository, DataStore)
  MainActivity.kt          the single activity (AppCompatActivity for per-app language)
  data/                    models, Repository (all Supabase calls), DataStore prefs,
                           photo preparation (2048 px JPEG + 400 px thumbnail)
  e2ee/                    end-to-end encryption (docs/CLIENT-PROTOCOL.md):
                           E2eeEngine (protocol logic, platform-free and unit-tested),
                           E2eeManager (sync loop, realtime, feed API), Supabase server
                           calls, Keystore-sealed device state, Room store of posts
  ui/devices/              set up this phone (recovery code / QR approval),
                           My devices, approve a new device (camera QR scan)
  util/                    pure Kotlin: Hebrew date formatting, day grouping,
                           timestamp parsing, relative time (unit-tested)
  ui/                      root navigation, app-wide AppViewModel, theme, shared widgets
  ui/signin/               email -> 6-digit code -> verify
  ui/onboarding/           your name, create a family or join with a code
  ui/main/                 bottom navigation + family switcher
  ui/feed/                 encrypted feed: composer, paged list (30 at a time), delete
  ui/calendar/             upcoming events grouped by day with Hebrew dates, new event
  ui/family/               members, invites, my name, language, sign out, leave
  ui/chats/                encrypted one-on-one and group chats (phones only), photos, replies
  ui/events/               joint events: link codes, join/leave, schedule with Hebrew dates,
                           encrypted event feed and event chat, members, archive
  ui/terms/                the "good terms" tracker (per-entry audience, circle warning)
app/src/main/java/center/breuer/crypto/   generated UniFFI bindings (copied by the script)
app/src/main/jniLibs/      libbreuer_crypto.so per ABI (built by the script, committed)
scripts/build-crypto.sh    builds ../crypto for Android and copies the bindings
app/src/test/              unit tests (Hebrew dates, grouping, relative time, and the
                           encryption protocol with the real crypto core against an
                           in-memory server)
```

## Encryption core

The feed is end-to-end encrypted with the shared Rust core in `../crypto` (MLS), used
through its UniFFI Kotlin bindings and JNA. The native libraries for `arm64-v8a`,
`armeabi-v7a`, `x86_64` and `x86` are committed under `app/src/main/jniLibs/`, so a
normal build needs no Rust toolchain. After changing `../crypto`, rebuild them:

```sh
cargo install cargo-ndk                 # once
sdkmanager "ndk;30.0.16248370"          # once, or set ANDROID_NDK_HOME
./scripts/build-crypto.sh               # .so files, bindings, and the host library for tests
```

The protocol tests (`E2eeProtocolTest`) load the host build of the core
(`../crypto/target/release`, made by the script or `cargo build --release` in `../crypto`).
Without it they are skipped; `./gradlew testDebugUnitTest -Pbreuer.requireCrypto=true`
makes a missing library an error.

## Behaviour notes

- **Selected family** is stored in DataStore (`breuer_prefs`) and restored on launch.
- **Roles:** "New event" is hidden for children; delete buttons appear only for the
  author/creator or a family admin (the database enforces the same rules).
- **Device setup:** on sign-in the phone registers itself as a device (`devices`,
  platform `android`). The first device of a person creates the identity key and shows
  the 24-word recovery code once (screenshots blocked); later devices are approved from
  another device by QR code (both show a 6-digit number to compare) or restored with the
  recovery code. Family tab, My devices: list and remove devices, add one by scanning.
- **Device state** (MLS keys, identity key, backup key) is sealed with a random key that
  is itself wrapped by a non-exportable Android Keystore key, in `files/e2ee/<user>/`.
- **Feed:** posts are MLS application messages in the family's group (`mls_messages`);
  decrypted posts are kept in a Room database on the phone and in the person's
  encrypted backup. New messages arrive by realtime plus a catch-up fetch every minute
  and on pull-to-refresh. Membership is reconciled with `group_members` at most once a
  minute; a device that is not in its owner's signed device list blocks posting.
- **Photos** are picked with the system Photo Picker, rotated per EXIF, scaled to at
  most 2048 px (plus a 400 px thumbnail), encrypted on the phone and uploaded to
  `encrypted-media/<group_id>/<uuid>`. Decrypted copies are cached in the app's cache
  directory. The old `posts` table and `family-media` bucket are no longer used.
- **Chats** (docs/CLIENT-PROTOCOL.md, section 7) are MLS groups of kind `chat`; decrypted
  messages, group titles and the local unread count live in a second Room database
  (`chats-<user>.db`). Web devices are never added to chat or event-chat groups.
- **Joint events** (section 8): the schedule is a plain table; the event feed and chat
  are MLS groups (`event_feed`, `event_chat`) using the feed and chat formats.
- **Good terms** (section 9): entries are encrypted with a fresh attachment key; "only
  me" keys go into the backup's `terms_keys`, other keys travel as `terms_key`
  messages. New audience devices get the current keys again; after someone leaves,
  the author's devices re-encrypt their entries with new keys.
- **All-day events** are stored as local midnight of the chosen day(s).
- **Hebrew dates** come from `android.icu.util.HebrewCalendar`; formatting is in
  `util/HebrewDateFormatter.kt`: "25 Kislev 5787" in English, "כ״ה כסלו תשפ״ז" in
  Yiddish (Adar I / Adar II in leap years).

## Languages

English (`res/values/strings.xml`) and Yiddish (`res/values-yi/strings.xml`, right to
left). Every user-visible string is a resource with a stable snake_case key; plurals use
`<plurals>`. The Family tab has a language picker (Same as phone / English / Yiddish)
that uses the per-app language API (`AppCompatDelegate.setApplicationLocales`), declared
in `res/xml/locales_config.xml`. Dates and times are formatted with the app's locale.
