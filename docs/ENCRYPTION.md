# Encryption, messaging and joint events: design

Status: proposed, for review before building.

## Decisions (from the family)

| Topic | Decision |
|---|---|
| What is end-to-end encrypted | Messages, the family feed, and all photos/files. Only the sender's and recipients' devices can read them. The server, Supabase and the operator cannot. |
| What stays server-readable | Family names, member list, roles, the calendar, joint-event schedules, invite codes. Still private to the family through row-level security, but not end-to-end encrypted, so reminders and notifications can work. |
| Messaging | One-on-one and group chats. Phones only (iOS, Android). |
| Web app | A trusted device for the encrypted feed and photos (after approval). No chat on the web. |
| Who can chat | Anyone you share at least one family or joint event with. A person can be in several families (e.g. a bride is in her own family and her husband's). |
| New phone / lost phone | Restore with a **recovery code**, or have an **existing device approve** the new one. Lose both: the history is gone; nobody can recover it. |
| New family member | Sees the feed **from the day they join** only. |
| Joint events (e.g. a wedding) | Admins of two families link them to a scheduled event. Members of either family add themselves. The event has its own combined feed, chat, schedule and photos. Afterwards the families stay separate. |
| Roles | Unchanged: admin, adult, child. |

## "Who I'm on good terms with"

A private tracker each person keeps about their standing with relatives (the
family's inside joke: in a big family it is easy to forget the current fights).

- **Off by default.** A family admin turns it on for the family.
- **Each entry:** the other person, a status (for example great terms / fine /
  cool / not talking / it's complicated), an optional note, and since when.
- **Visibility, chosen per entry by its author:**
  | Choice | Who can read it | Encrypted to |
  |---|---|---|
  | Only me | the author | the author's own devices (their personal backup key) |
  | Me and them | the author and that person | an MLS group of the two people's devices |
  | Whole family | everyone in the family | the family's MLS group |
  | People I'm on good terms with | everyone the author has marked "good" | an MLS group the author's devices keep in step with that list |
- The server never sees statuses or notes; it stores only ciphertext and the
  chosen audience group.
- **What each visibility choice reveals about the audience itself** (the
  contents always stay encrypted):
  - *Only me*: nothing; no group is involved.
  - *Me and them*: the server, and that person, know the two of you share an
    entry.
  - *Whole family*: nothing beyond the family membership already known.
  - *People I'm on good terms with*: this list **is** the audience, so the
    server knows who is on it, and **everyone on it can see who else is on
    it** (members of an encrypted group always know each other). The app must
    say this plainly when someone picks this option.
- Nobody is notified when an entry about them is created or changed, unless
  the author chose a visibility that includes them.

## Building blocks

- **MLS (Messaging Layer Security, RFC 9420)**, the IETF standard for end-to-end
  encrypted group messaging, via **OpenMLS 0.9** (Rust, MIT licence).
  Ciphersuite `MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519`.
- **One shared crypto core, `crypto/`** (Rust): wraps OpenMLS, key storage,
  attachment encryption, backups and device approval. Exposed to:
  - iOS (Swift) and Android (Kotlin) through **UniFFI**, built as native libraries;
  - web through **WebAssembly** (wasm-bindgen).
  The apps stay fully native; only the cryptography is shared, because writing
  it three times is how security bugs happen.
- **Supabase is only the post office.** It stores and orders encrypted
  messages it cannot read.

## Identity and devices

- Each **device** (phone, tablet, web browser) has its own MLS key pair. Each
  conversation lists every device of every member.
- Each **person** has an **identity key** (Ed25519). It signs that person's
  device list. Other devices trust a device only if it appears in a device
  list signed by the identity key, so the server cannot slip in a fake device.
- The identity key exists only on that person's devices and, encrypted, in
  their backup (below).
- **Safety check (optional):** two people can compare a short code or scan a
  QR code to confirm they really are talking to each other.

## First device, recovery code, new devices

1. **First device:** generates the identity key and a **backup key**, then
   shows a **recovery code** (24 words, or a printed card) to write down.
   The backup key encrypts the person's history backup and the identity key;
   only the encrypted backup is uploaded.
2. **New device, path A (approval):** the new device shows a QR code; an
   existing signed-in device scans it, both show a 6-digit code to compare, and
   sends the identity key and backup key over an encrypted channel. The new
   device is added to the signed device list and to every conversation.
3. **New device, path B (recovery code):** typing the recovery code unlocks the
   backup; the device signs itself into the device list.
4. **History on a new device:** restored from the encrypted backup (messages,
   posts, photo keys). Each device keeps the backup up to date.
5. **Lost phone:** any remaining device (or the recovery code) removes it from
   the device list; it is removed from every conversation.

## What gets encrypted, and how

| Item | MLS group | Notes |
|---|---|---|
| Family feed posts | one group per family | Members' devices are the group. Joining = added at the current epoch, so no access to earlier posts (matches "from the day they join"). |
| One-on-one chat | one group per pair | Both people's devices. |
| Group chat | one group per chat | Any members who share a family or joint event with the creator. |
| Joint event feed + chat | one group each per event | Everyone who added themselves. |
| Photos and files | n/a | Each file gets a random 256-bit key, is encrypted (AES-256-GCM) on the device, and uploaded as ciphertext. The key and a hash travel inside the encrypted post or message. Thumbnails are made on the device and encrypted the same way. |

What the server can still see (metadata): who is in which family/event/chat,
when messages are sent, their size, and who sent them. Message contents,
captions, photos, reactions and chat names are hidden.

## Membership changes

- The server keeps the **membership list** (who is in a family, chat or
  event). Members' devices keep the **MLS group** in step with it: when the
  list changes, any online member device adds or removes the right devices
  and publishes the change. Removed people stop receiving new content
  immediately; their devices cannot read anything posted afterwards.
- MLS requires changes to be applied in one order. The server accepts a change
  only if it builds on the latest state (a compare-and-set on the group
  "epoch"), so two devices can never fork a group.

## Joint events (e.g. a wedding)

- An admin of family A creates a **joint event** and sends a link request to an
  admin of family B, who accepts.
- The event has: a **schedule** (chuppah, seudah, sheva brachos... with times
  and places; server-readable, like the calendar), and a **combined feed,
  chat and photos** (end-to-end encrypted, its own MLS groups).
- Any member of either family can **add themselves**; admins can remove people.
- Afterwards either admin can **archive** the event: it becomes read-only.
  The two families remain separate. People who belong to both (the couple)
  simply are members of both families.

## Database additions (Supabase)

- `devices` (user, device id, public keys, signed device-list version)
- `device_lists` (user, signed list, version)
- `key_packages` (device, one-time MLS key packages for being added)
- `mls_groups` (id, kind: family / chat / event, current epoch)
- `mls_messages` (group, epoch, sequence, sender device, ciphertext)
- `mls_welcomes` (recipient device, ciphertext)
- `chats`, `chat_members`, `joint_events`, `joint_event_families`,
  `joint_event_members`, `joint_event_schedule`
- `backups` (user, encrypted blob, version)
- The current plaintext `posts` table becomes encrypted rows. There are no
  real users yet, so nothing needs migrating.

All of it stays behind row-level security; ciphertext rows are readable only
by members of that group.

## Implementation notes (step 1, `crypto/`)

- Approval works by **QR scan only** (the QR carries the new device's key);
  the 6-digit code is for comparing, not for typing. A typed short code alone
  could be attacked by a malicious server.
- The recovery code is 24 BIP39 words (256 bits); the backup key is
  HKDF-SHA256 over that entropy.
- The core reports every added or removed device; **the apps must check each
  one against the person's signed device list** before trusting a commit.
- Key packages are one-time; each device keeps a stock uploaded and tops it up.
- Secrets of the last 3 epochs are kept so slightly late messages still
  decrypt.
- Details, algorithms and encodings: `crypto/README.md`.

## Web specifics

- The browser is a device like any other: approved by a phone or the recovery
  code, keys kept in the browser's storage (non-exportable where the browser
  allows).
- It joins family and joint-event feed groups only, never chat groups.
- Weaker than the phone apps: the server delivers the web app's code on each
  visit, so a compromised server could serve altered code. The site will be
  locked down (strict Content-Security-Policy, no third-party scripts).

## Notifications (later phase)

Push messages carry only "something new in group X". The phone wakes, fetches
and decrypts the message itself, then shows the notification (iOS
Notification Service Extension, Android data messages). Apple and Google never
see content.

## Build plan

1. **Crypto core**: `crypto/` in Rust on OpenMLS; tests for groups, adding and
   removing devices, attachments, backups and device approval; Swift, Kotlin
   and WebAssembly bindings.
2. **Database + server rules** for devices, key packages, groups, ordered
   messages, welcomes, backups. Security tests like the existing ones.
3. **Device setup in all apps**: first device + recovery code, approve a new
   device, restore with the code, remove a lost device.
4. **Encrypted feed and photos** on iOS, Android and web (replaces v1's
   plaintext feed).
5. **Chats**: one-on-one and group, iOS and Android.
6. **Joint events**: linking, self-join, schedule, combined feed/chat/photos.
6b. **"Good terms" tracker**: admin switch, entries, per-entry visibility.
7. **Push notifications.**
8. **External security review** before real family use. Strongly recommended
   for anything calling itself end-to-end encrypted.

## Honest limits

- Device names (for example "Ana's iPhone") and their platform are visible to
  people who share a group with that person, including the other family in a
  joint event.
- When an encrypted message is deleted, other members' apps may briefly see
  that something with that id was removed (never its content).
- A member of a group could use up another device's stock of one-time keys;
  the device then falls back to a reusable key until it uploads more.

- If someone loses every device **and** the recovery code, their history is
  gone. No one, including us, can restore it. That is what end-to-end means.
- Metadata (who talks to whom, when) is visible to the server.
- A person who can read something can always screenshot or forward it.
