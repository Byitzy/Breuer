# Breuer for iOS

Native SwiftUI client for Breuer. It implements the screens in
[`docs/SPEC.md`](../docs/SPEC.md) against the Supabase backend in
[`supabase/migrations`](../supabase/migrations).

- Swift 6 (strict concurrency), SwiftUI, Observation, async/await
- iOS 17.0+, iPhone and iPad
- [supabase-swift](https://github.com/supabase/supabase-swift) pinned to **2.55.6**
- Bundle id `centre.breuer.app`
- English and Yiddish (`yi`, right-to-left) through String Catalogs

## Requirements

- macOS with **Xcode 16.3 or newer**. supabase-swift 2.55.x uses `swift-tools-version: 6.1`.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from
  `project.yml` and is not committed.

```sh
brew install xcodegen
```

## Setup

```sh
cd ios
cp Config.example.xcconfig Config.xcconfig   # gitignored
# edit Config.xcconfig: SUPABASE_URL and SUPABASE_ANON_KEY
xcodegen                                      # writes Breuer.xcodeproj
open Breuer.xcodeproj
```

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
    Services/                Supabase client, repository (tables, RPCs, storage), image downscaling
    State/                   @MainActor @Observable view models
    Views/                   SwiftUI screens
    Resources/               asset catalog, String Catalogs
    Info.plist
  BreuerTests/               XCTest for the pure logic
```

## Behaviour notes

- **Feed:** shows 30 posts at a time, newest first, and loads more as you scroll.
  Pull to refresh. New posts arrive live through a Realtime subscription to `INSERT`s
  on `posts` filtered by `family_id`.
- **Photos:** picked with `PhotosPicker`, downscaled to JPEG with the longest side at
  most 2048 px, uploaded to `family-media/<family_id>/posts/<uuid>.jpg`, and shown
  through 1-hour signed URLs.
- **Calendar:** shows events from the start of today, grouped by local day. All-day
  events are stored at local midnight. "New event" is hidden for children.
- **Deleting:** the post's author or a family admin can delete a post, and the event's
  creator or an admin can delete an event. Both ask for confirmation first.
- **Families:** the selected family is remembered in `UserDefaults` (`selectedFamilyId`).
  The family switcher appears in the toolbar when you belong to more than one family.
