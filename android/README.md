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
app/src/main/java/centre/breuer/app/
  BreuerApplication.kt     app container (Supabase client, repository, DataStore)
  MainActivity.kt          the single activity (AppCompatActivity for per-app language)
  data/                    models, Repository (all Supabase calls), DataStore prefs,
                           image downscaling (longest side <= 2048 px, JPEG)
  util/                    pure Kotlin: Hebrew date formatting, day grouping,
                           timestamp parsing, relative time (unit-tested)
  ui/                      root navigation, app-wide AppViewModel, theme, shared widgets
  ui/signin/               email -> 6-digit code -> verify
  ui/onboarding/           your name, create a family or join with a code
  ui/main/                 bottom navigation + family switcher
  ui/feed/                 composer, paged list (30 at a time), realtime inserts, delete
  ui/calendar/             upcoming events grouped by day with Hebrew dates, new event
  ui/family/               members, invites, my name, language, sign out, leave
app/src/test/              unit tests (Hebrew dates, grouping, relative time)
```

## Behaviour notes

- **Selected family** is stored in DataStore (`breuer_prefs`) and restored on launch.
- **Roles:** "New event" is hidden for children; delete buttons appear only for the
  author/creator or a family admin (the database enforces the same rules).
- **Feed realtime:** a Postgres-changes subscription on `posts` filtered by
  `family_id`. If realtime cannot connect, pull-to-refresh still loads new posts.
- **Photos** are picked with the system Photo Picker, rotated per EXIF, scaled to at
  most 2048 px on the longest side, uploaded to `family-media/<family_id>/posts/<uuid>.jpg`
  and shown through 1-hour signed URLs.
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
