# Client protocol (steps 3 and 4)

The exact rules every app (web, Android, iOS) follows so their encrypted
groups interoperate. Server API: `supabase/migrations/20261129000002_encryption.sql`.
Crypto API: `crypto/` (Rust core; Swift, Kotlin and WebAssembly bindings).
Design and reasons: `docs/ENCRYPTION.md`.

## 1. Device setup (step 3)

On first sign-in on a device:

1. Generate a random UUID and create the `CryptoDevice` with it (user id =
   auth user id), then insert the `devices` row **with that same UUID as its
   `id`** (`platform`, `label`, `mls_signature_key`), so the row id equals the
   device id inside the MLS credential.
2. Persist device state with `export_sealed_state`, sealed with a local key:
   iOS Keychain, Android Keystore-wrapped key, web a non-extractable WebCrypto
   key in IndexedDB. Save after every operation that changes state.
3. Check `device_lists` for this user:
   - **No list yet (first device ever):** `generate_identity`, sign a device
     list `{version 1, [this device]}`, `publish_device_list`. Generate the
     recovery code, show it once on a full screen with "I wrote it down"
     confirmation, then `seal_backup` and `put_backup(version 1)`.
   - **List exists:** this device is not trusted yet. Offer two ways:
     - **Approve from another device:** show a QR code with the
       `LinkRequest` (insert a `link_requests` row with the new device's
       public key). The existing device scans it, both screens show the
       6-digit code, the user confirms they match, the existing device calls
       `approve_link` and writes the response into the row. The new device
       completes the link, gets the identity key, signs a new device list
       (version + 1) including itself, publishes it.
     - **Recovery code:** user types the 24 words, `backup_key_from_recovery_code`,
       `open_backup`, take the identity key, publish the new device list.
4. Keep at least 20 key packages uploaded (`key_packages`); top up when
   fewer than 10 remain. Also keep exactly one `last_resort` package.
5. "Devices" screen in settings: list own devices; remove one (revoke row,
   publish device list without it). Removing a lost phone also removes it
   from every group (section 3).

## 1a. Wire formats (all apps must match exactly)

- **Device list with identity key:** `device_lists.signed_list` is
  `"BRDL"` (4 ASCII bytes) `|| 0x01 || identity public key (32 bytes) ||
  signed device list bytes`. Readers verify the signed list with that key
  (and the previously seen list, to reject rollback) and **pin the identity
  key per person on first sight**; a different key later is refused and shown
  as a warning.
- **QR text for approval:** `BRLINK1.<link_requests row id>.<base64url, no
  padding, of the LinkRequest bytes>`. The approving device loads that row and
  checks its `new_device_public_key` matches before approving. Scanners also
  accept plain base64; producers always write `BRLINK1`.
- **Backup history** (inside the encrypted backup), one shape for every app:
  ```json
  {"v":1,
   "posts":[{"message_id":12,"group_id":"<uuid>","sender_user":"<uuid>",
             "sender_device":"<uuid>","post":{...post JSON...}}],
   "chats":[{"message_id":14,"group_id":"<uuid>","sender_user":"<uuid>",
             "sender_device":"<uuid>","message":{...chat or chat_title JSON...}}],
   "terms_keys":{"<terms_entries id>":"<base64 AttachmentKey>"},
   "deleted":[7, 9]}
  ```
  - `chats` is written by the phones (the web has no chats).
  - **Every app must keep top-level keys and entries it does not use**
    when it merges and re-uploads, so one app never erases another's data.
  - Merge with the server copy before each upload (union by `message_id`,
    `terms_keys` union, `deleted` union and applied to posts and chats); on
    `version_rollback` (409) re-fetch, merge and retry.
  - Keys restored from the person's own backup are trusted (they were checked
    when first received).

## 2. Group founding

Every family has one `mls_groups` row (kind `family`), created by the server.
Its MLS group id is the row's UUID as 16 bytes.

- A device that is a member of the family but has no local MLS group for it,
  and sees `mls_groups.epoch = 0`, may found it: `create_group`, then
  `self_update`, then `post_mls_message(kind 'commit', epoch 0)`.
  - Success: `merge_pending_commit`; this device is the founder.
  - `epoch_conflict`: `clear_pending_commit`, `delete_group`, and wait for a
    welcome (section 3).
- A device that sees `epoch > 0` and has no local group waits for a welcome.

## 3. Membership reconciliation

The server's `group_members` (users) is the truth of who should be in. Any
online device that is in the MLS group reconciles, at most once a minute and
after every realtime change:

- **Missing devices:** for each user in `group_members` whose trusted devices
  (signed device list, not revoked) are not MLS members, `claim_key_package`
  for each device and `add_devices` in one commit.
- **Extra devices:** devices in the MLS group whose user is no longer in
  `group_members`, or that are no longer in their user's signed device list:
  `remove_devices` in one commit.
- Post the commit with `post_mls_message('commit', current epoch)`; on
  success merge, then insert one `mls_welcomes` row per added device. On
  `epoch_conflict` clear, catch up on messages, and try again later.
- **Before trusting any commit you process,** check every added device against
  its user's signed device list (`DeviceList.authorizes`). If a device is not
  authorized, do not use the group until a member removes it, and show a
  warning.
- To avoid a stampede, a device waits a random 0 to 20 seconds before
  reconciling, and skips if the epoch changed meanwhile.

## 4. Receiving

- Subscribe to realtime inserts on `mls_messages` and `mls_welcomes` for the
  user's groups/devices; on start, also fetch everything after the last seen
  id per group (ascending id order).
- Welcome: `join_group`, delete the welcome row, then fetch the group's
  messages after the welcome's epoch.
- Messages: `process_message` in id order. `StaleCommit` and `OwnMessage`
  results are skipped. A failed decrypt of an application message from
  before this device joined is expected; skip it silently.

## 5. Encrypted feed (step 4)

A feed post is an MLS application message in the family group. Its
plaintext is UTF-8 JSON:

```json
{"v":1,"type":"post","id":"<uuid>","body":"text",
 "attachments":[{"path":"<group_id>/<uuid>","mime":"image/jpeg","w":2048,"h":1536,
                 "key":"<base64 AttachmentKey bytes>"}],
 "sent_at":"<ISO 8601>"}
```

- Photos: downscale to at most 2048 px JPEG, `encrypt_attachment`, upload the
  ciphertext to bucket `encrypted-media` at `<group_id>/<uuid>`, put the
  serialized `AttachmentKey` in the post. Thumbnails (400 px) the same way,
  as a second attachment with `"role":"thumb"`.
- Deleting a post: delete the `mls_messages` row (author or family admin; the
  server allows it) and the attachment files; other devices drop it when the
  row disappears or on the next fetch.
- Decrypted posts are kept in a local store (IndexedDB / Room / SwiftData)
  because a device cannot decrypt old epochs again. They are also appended to
  the encrypted backup so new devices can restore history.
- The old plaintext `posts` table and `family-media` bucket are no longer
  used by the apps; a later migration drops them.

## 5a. Known gaps (to close later)

- **Removed devices keep the person's keys (high priority).** A removed or
  lost device still holds the person's backup key and identity key, so it
  could read their encrypted backup (history, tracker keys) and sign a
  device list that adds itself back. Planned fix: removing a device rotates
  the backup key (new recovery code shown once, backup re-sealed) and the
  identity key (new key announced in a device list signed by both the old
  and new key, confirmed by the person on a remaining device; other members
  accept the change after showing a notice). To be designed together with the
  identity-reset flow below and checked in the independent security review.
- **Chat titles for people added later:** the device that adds people to a
  group chat re-sends the current `chat_title` (Android does this; web has no
  chats; iOS to match).

- **Identity reset:** someone who loses every device and the recovery code
  cannot start over, because others pin their old identity key. Needs a
  "reset my encryption" flow that other members confirm.
- Joining with a last-resort key package should be followed by a self-update
  and a fresh last-resort package; the core does not yet report which package
  was used.
- Backups re-upload the whole history; needs compaction or chunking before
  histories get large.
- Decrypted posts cached on Android are not encrypted at rest beyond the
  app's private storage (web encrypts its cache; iOS uses file protection).

## 7. Chats (step 5, iOS and Android only)

- Start a chat with `create_chat(member_ids, is_direct)`; it returns the chat
  and its `mls_groups` row (kind `chat`). The creating device founds the MLS
  group exactly as in section 2, then reconciliation (section 3) adds every
  member's phones. Web devices are never added (the server refuses them).
- Chat message plaintext (UTF-8 JSON):
  `{"v":1,"type":"chat","id":"<uuid>","body":"text","attachments":[...same as posts...],"reply_to":"<message uuid or null>","sent_at":"<ISO>"}`.
  Photos go to `encrypted-media/<group_id>/<uuid>` like feed photos.
- Group chat name: an application message
  `{"v":1,"type":"chat_title","title":"..."}`; the newest one wins. Direct
  chats have no title (show the other person's name). The server never sees
  titles.
- Leaving: `leave_chat`; remaining devices remove the leaver's devices by
  reconciliation. Adding: `add_chat_member` (same sharing rule as creation).
- Chats list: each chat shows its title (or the other person), last message
  preview and time from the local store, unread count kept locally.

## 8. Joint events (step 6, all apps)

- An admin creates the event (`create_joint_event`), shares a link code
  (`create_joint_event_link`); an admin of the other family accepts it with
  `accept_joint_event_link(code, their_family_id)`.
- Members of either family see the event under a new "Events" section and
  tap "Join" (`join_joint_event`); "Leave" with `leave_joint_event`.
- Each event has a **schedule** (`joint_event_schedule`, server-readable like
  the calendar, shown with Hebrew dates), an **event feed** (group kind
  `event_feed`, same post format as section 5) and an **event chat** (kind
  `event_chat`, same format as section 7, phones only).
- Admins of a linked family can remove members and archive the event;
  archived events are read-only.

## 9. "Good terms" tracker (step 6b, all apps)

- Shown only when the family has it on (`family_settings.terms_tracker_enabled`);
  admins toggle it with `set_terms_tracker`.
- Entry plaintext (UTF-8 JSON):
  `{"v":1,"type":"terms","entry_id":"<uuid>","subject_user":"<uuid>","status":"great|fine|cool|not_talking|complicated","note":"...","since":"YYYY-MM-DD"}`.
- Encryption, by audience chosen per entry:
  - **Only me (`self`):** `encrypt_attachment(entry JSON)` gives a ciphertext
    and a key. Store the ciphertext in `terms_entries` (audience `self`, no
    group). Keep the key in the person's encrypted backup history under
    `"terms_keys": {"<terms_entries id>": "<base64 AttachmentKey>"}` so all
    their devices can read it.
  - **Me and them (`pair`), Whole family (`family`), People I'm on good terms
    with (`circle`):** same attachment encryption for the row's ciphertext;
    the key travels as an MLS application message in the audience group:
    `{"v":1,"type":"terms_key","entry_id":"<terms_entries id>","key":"<base64>"}`.
    Devices keep received keys locally (and in their backup).
  - Pair group: `create_pair_group(family_id, other_user)`; circle group:
    `create_circle_group(family_id)` then `set_circle_members` with everyone
    whose newest entry from this author is `great` or `fine`. Update the
    circle when statuses change.
- Updating an entry: new ciphertext with a new key (a new `terms_key`
  message); deleting: delete the row.
- **Audience changes (all audiences, one rule for every app):**
  - Someone **joins** the audience group (new member or new device): the
    author's devices re-send the *current* key of each of the author's
    entries for that group as `terms_key` messages, so the audience always
    sees the current entries (entries are current state, not history).
  - Someone **leaves** the audience group (removed device, person leaving the
    family, removed from the circle): the author's devices re-encrypt each of
    the author's entries for that group with a new key and send the new keys,
    so the person who left cannot read later versions.
  - Only keys sent by the entry's author are accepted.
  - A device that missed a key (for example it had no key packages when the
    key was sent) gets it at the next re-send; the author's devices also
    re-send all current keys once a day if the group's membership changed.
- The UI must explain plainly, when "People I'm on good terms with" is
  chosen, that everyone on that list can see who else is on it.
- Statuses are labelled in English and Yiddish; never shown to anyone outside
  the chosen audience; nobody is notified about entries.

## 6. Platform rules

- Web: a trusted device for the family feed only. It never claims key
  packages for, or joins, chat groups (the server refuses it anyway).
- All user-visible text in English and Yiddish; no emojis.
- Never log keys, recovery codes, decrypted content or ciphertext.
