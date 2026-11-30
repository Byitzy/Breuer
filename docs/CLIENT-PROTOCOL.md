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
- **Backup history** (inside the encrypted backup):
  `{"v":1,"posts":[{"message_id":n,"group_id":"uuid","sender_user":"uuid",
  "sender_device":"uuid","post":{...}}],"deleted":[message ids]}`. Merge with
  the server copy before each upload; on `version_rollback` (409) re-fetch,
  merge and retry.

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

## 6. Platform rules

- Web: a trusted device for the family feed only. It never claims key
  packages for, or joins, chat groups (the server refuses it anyway).
- All user-visible text in English and Yiddish; no emojis.
- Never log keys, recovery codes, decrypted content or ciphertext.
