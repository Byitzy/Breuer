# breuer-crypto

The shared end-to-end encryption core of the Breuer family app (step 1 of
the build plan in `docs/ENCRYPTION.md`). It is one Rust crate that every
client uses:

- iOS (Swift) and Android (Kotlin) through **UniFFI**, as a native library;
- the web app through **WebAssembly** (wasm-bindgen, feature `wasm`).

Group messaging is **MLS (RFC 9420)** via OpenMLS. Around it the crate adds
a few small, documented constructions built only from well-known RustCrypto
primitives: signed device lists, attachment encryption, recovery-code
backups, new-device linking and sealed state at rest. Nothing here is a
homemade primitive.

## Layout

```text
crypto/
  Cargo.toml, Cargo.lock      crate manifest; the lock file pins every dependency
  uniffi.toml                 binding names (Kotlin package, Swift module)
  uniffi-bindgen.rs           the bindgen binary (feature "bindgen")
  scripts/generate-bindings.sh   regenerates bindings/ (Swift, Kotlin)
  scripts/build-web.sh           builds pkg-web/ (WebAssembly + JS glue)
  scripts/web-roundtrip.mjs      Node check: wasm devices and a native device interoperate
  examples/native_peer.rs        native device driven over stdin/stdout (for the Node check)
  src/
    lib.rs                    module list, re-exports, UniFFI scaffolding
    error.rs                  CryptoError, the single error type
    envelope.rs               the AES-256-GCM envelope shared by backups, state, linking
    random.rs                 OS randomness (getrandom)
    identity.rs               identity key, DeviceList, SignedDeviceList
    device.rs                 Device: OpenMLS provider, MLS signature key, credential, KeyPackages
    groups.rs                 MLS groups: create, add/remove, join, encrypt, process
    attachments.rs            photo and file encryption
    backup.rs                 recovery code, backup key, backup blobs
    linking.rs                approving a new device from an existing one
    state.rs                  export/import of device state, seal/open at rest
    ffi.rs                    UniFFI object API (CryptoDevice, LinkRequester, functions)
    wasm.rs                   wasm-bindgen API for the web (feature "wasm")
  tests/scenarios.rs          end-to-end scenarios with several devices
  bindings/swift/             generated: BreuerCrypto.swift, BreuerCryptoFFI.h, .modulemap
  bindings/kotlin/            generated: center/breuer/crypto/breuer_crypto.kt
  pkg-web/                    generated: breuer_crypto.js, breuer_crypto_bg.wasm, .d.ts files
```

The files in `bindings/` and `pkg-web/` are generated (see "Bindings" and
"Web (wasm-bindgen)") and committed so the iOS, Android and web projects can
use them without a Rust toolchain (the web app is built on Vercel, which
cannot run cargo). Do not edit them by hand.

## Modules

| Module | What it does |
|---|---|
| `identity` | Per-person Ed25519 identity key. Signs a `DeviceList { user_id, version, devices }`; `verify` rejects a wrong key, any tampering, a different user and (given the last accepted list) a version that is not newer. `DeviceList::authorizes(device_id, key)` checks an MLS member against the list. |
| `device` | `Device`: the OpenMLS provider (RustCrypto + in-memory storage), the device's MLS signature key pair (Ed25519), its `BasicCredential`, its group list and, optionally, the identity key. Generates one-time KeyPackages and the last-resort KeyPackage for upload. |
| `groups` | Create a group (id chosen by the app), claim it or refresh the own leaf (`self_update`), add devices from KeyPackages, remove devices by (user, device), join from a Welcome, encrypt, process incoming messages, epoch, members. Commits stay pending until the server accepts them. |
| `attachments` | Encrypts a file under a fresh key; decryption checks the ciphertext hash first. |
| `backup` | 24-word recovery code, backup key derivation, sealing and opening backups. |
| `linking` | New-device approval over a QR code, with a 6-digit comparison code. |
| `state` | Export and import of a device's whole state; `seal_state` / `open_state` for storage at rest. |
| `ffi` | UniFFI API for Swift and Kotlin. |
| `wasm` | wasm-bindgen API for the web. |

## Constructions

All randomness comes from the operating system (`getrandom`; in the
browser, `crypto.getRandomValues`). Secret keys are wiped from memory on
drop (`zeroize`) where the types allow it.

### MLS

- OpenMLS 0.9.2 with the RustCrypto provider.
- Ciphersuite `MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519` only; incoming
  KeyPackages and Welcomes with another ciphersuite are rejected.
- Every handshake and application message uses `PrivateMessage` framing
  (`PURE_CIPHERTEXT_WIRE_FORMAT_POLICY`). The ratchet tree travels inside
  the Welcome (`use_ratchet_tree_extension = true`).
- Secrets of the last 3 epochs are kept (`max_past_epochs = 3`), so an
  application message sent just before a commit, and ordered after it by
  the server, still decrypts. Older messages, and commits for an old epoch,
  do not.
- KeyPackages use the OpenMLS default lifetime (12 weeks). One-time
  packages (`generate_key_packages`) are used once: OpenMLS deletes their
  private keys when a Welcome uses them. The app keeps a stock uploaded and
  tops it up.
- Each device also keeps exactly one **last-resort** package uploaded
  (`generate_last_resort_key_package`, RFC 9420 section 17.3). It is built
  with OpenMLS `KeyPackageBuilder::mark_as_last_resort`, which adds the
  `last_resort` KeyPackage extension; the leaf capabilities list that
  extension (validation requires it). OpenMLS keeps the private keys of a
  last-resort package after use, so the server can hand it out for any
  number of Welcomes once the one-time packages run out. Its leaf HPKE key
  is then shared by several groups, so a device that joined with it should
  call `self_update` in those groups and upload a fresh last-resort
  package.
- Wire format of KeyPackages, commits, Welcomes and application messages:
  the TLS encoding of an MLS `MLSMessage` (RFC 9420, section 6).

#### Credential identity

Each device's `BasicCredential` identity is

```text
0x01 || u16be(len(user_id)) || user_id || u16be(len(device_id)) || device_id
```

UTF-8 strings, each 1 to 255 bytes. Decoding rejects other versions,
truncation, invalid UTF-8 and trailing bytes.

#### Commits and the server's compare-and-set

1. `add_devices` / `remove_devices` / `self_update` create a **pending**
   commit and return `CommitBundle { commit, welcome, epoch, new_epoch }`
   (`welcome` only when devices were added).
2. The app posts `commit` with `epoch`; the server accepts it only if `epoch`
   is still the group's epoch.
3. Accepted: `merge_pending_commit`, then deliver `welcome` to the new
   devices. Rejected: `clear_pending_commit`, process the winning commit,
   create the commit again.

While a commit is pending, `encrypt_message`, `add_devices`,
`remove_devices` and `self_update` return `PendingCommit`. Processing another member's commit
while one of ours is pending discards ours (only one commit per epoch can
win) and reports `discarded_own_pending_commit = true`.

#### Founding a group (`self_update`)

`self_update(group_id)` is OpenMLS `MlsGroup::self_update` with default
`LeafNodeParameters`: a commit that adds and removes nobody and only gives
this device's leaf a new HPKE encryption key (same credential, same
signature key). It is how a device claims a group it just created at epoch
0 (`docs/CLIENT-PROTOCOL.md`, section 2): `create_group`, `self_update`,
post the commit with epoch 0. If the server accepts it, `merge_pending_commit`
(epoch 1) and this device is the founder. If another founder won
(`epoch_conflict`), `clear_pending_commit`, `delete_group`, and join later
from the winner's Welcome; the group id can be reused for that. Other
members process a self-update like any other commit (`CommitApplied` with
empty `added` and `removed`).

#### Processing

`process_message` returns one of:

- `Application { plaintext, sender, epoch }`;
- `CommitApplied { committer, new_epoch, added, removed, self_removed,
  discarded_own_pending_commit }`. `added` and `removed` carry each
  device's MLS signature key. **The app must check every added device
  against its owner's verified device list** (`DeviceList::authorizes`); the
  crate exposes the data but does not fetch device lists itself;
- `OwnMessage`: our own application message fanned back by the server;
- `StaleCommit { epoch }`: a commit for an epoch we already left (our own
  merged commit fanned back, or a duplicate).

Each application message can be decrypted once per device (MLS deletes the
message key after use); the app stores what it needs. Standalone proposals
and external joins are not used and are rejected.

### Device list signature

- Ed25519 (`ed25519-dalek`, strict verification).
- Signed bytes: `"breuer device list v1" || 0x00 || postcard(DeviceList)`.
- Wire format: `0x01 || postcard(SignedDeviceList { content, signature })`,
  where `content` is the exact postcard encoding that was signed, so
  verification never depends on re-encoding.
- Device ids in a list must be unique and non-empty.

### Envelope (backups, state, link payload)

```text
magic (4 bytes) || version (1 byte, = 1) || nonce (12 bytes) || AES-256-GCM ciphertext || tag (16 bytes)
```

The 5-byte header is the AES-GCM associated data. Magics: `BRBK` backup,
`BRST` device state, `BRLK` link payload. The nonce is 96 random bits per
seal. Unknown magic or version gives `UnsupportedVersion`; a wrong key or
any changed byte gives `DecryptionFailed`.

### Attachments

- Key: 32 random bytes; nonce: 12 random bytes; both fresh per file.
- AES-256-GCM with associated data `"breuer attachment v1"`.
- `AttachmentKey { key, nonce, sha256 }`, where `sha256` is SHA-256 of the
  ciphertext. Decryption compares the hash first (`HashMismatch`), then
  authenticates and decrypts.
- 77-byte encoding for embedding in posts:
  `0x01 || key (32) || nonce (12) || sha256 (32)`.

### Recovery code and backup

- Recovery code: 24 English BIP39 words = 256 bits of entropy plus the
  8-bit BIP39 checksum. Input is accepted in any case with any whitespace;
  other word counts, unknown words and bad checksums are rejected.
- Backup key: `HKDF-SHA256(salt = "breuer recovery salt v1", ikm = the 32
  entropy bytes, info = "breuer backup v1")`, 32 bytes. The BIP39 seed
  (PBKDF2 with a passphrase) is not used: the code already carries 256
  bits of entropy, so stretching adds nothing.
- Backup blob: envelope `BRBK` over
  `postcard(BackupPayload { user_id, identity_secret_key (32 bytes), history })`.
  `history` is opaque app data.

### New-device linking

```text
N          = new device ephemeral X25519 public key (shown in the QR code)
E          = existing device ephemeral X25519 public key
transcript = "breuer link v1" || 0x00 || N || E || u16be(len(device_id)) || device_id
shared     = X25519(e, N) = X25519(n, E); an all-zero result is rejected
prk        = HKDF-SHA256-Extract(salt = "breuer link salt v1", ikm = shared)
key        = HKDF-Expand(prk, "breuer link key v1"  || transcript, 32)
code       = u64be(HKDF-Expand(prk, "breuer link code v1" || transcript, 8)) mod 1000000, 6 digits
response   = postcard(LinkResponse { E, envelope BRLK of postcard(LinkPayload) under key })
LinkPayload = { user_id, identity_secret_key (32), backup_key (32) }
```

`LinkRequest` and `LinkResponse` are encoded as `0x01 || postcard(...)`.
Both devices show `code`; the person confirms they match before the new
device keeps the payload and before the existing device adds it to the
signed device list.

The request must reach the existing device **by scanning the QR code**
(proximity is what authenticates it). The response goes through the
server. Because the code depends on the DH secret, an attacker who replaces
the response cannot predict the existing device's code and passes the
comparison with probability 10^-6. A typed short code instead of the QR
code would not give this guarantee and is not supported by this
construction.

### Device state

- Export: `0x01 || postcard(StateV1 { user_id, device_id,
  signature_public_key, identity_secret_key?, groups, storage })`, where
  `storage` is every OpenMLS storage entry sorted by key (deterministic).
  The MLS signature private key is one of those entries.
- The export holds secret keys. Apps keep only the sealed form:
  `seal_state(state, key)` = envelope `BRST` under a 32-byte key from the
  platform's secure storage (iOS Keychain, Android Keystore, WebCrypto
  non-extractable key used to wrap it).

### Encodings and versioning

The crate's own structures use **postcard** (compact, deterministic binary
serde format), always behind a leading version byte or inside a versioned
envelope. MLS objects use the TLS encoding defined by RFC 9420. Every
format in this file is version 1; a future version gets a new version byte
and new HKDF labels.

## API for the apps

Swift and Kotlin (UniFFI):

- `CryptoDevice(userId, deviceId)`, `CryptoDevice.fromSealedState(sealed, stateKey)`,
  `exportSealedState(stateKey)`;
- `generateKeyPackages(count)`, `generateLastResortKeyPackage()`,
  `signaturePublicKey()`;
- `generateIdentity()`, `setIdentitySecret()`, `identityPublicKey()`,
  `signDeviceList(list)`, `sealBackup(backupKey, history)`,
  `approveLink(request, backupKey)`;
- `createGroup`, `selfUpdate`, `addDevices`, `removeDevices`, `hasPendingCommit`,
  `mergePendingCommit`, `clearPendingCommit`, `joinGroup`,
  `encryptMessage`, `processMessage`, `groupEpoch`, `groupMembers`,
  `isGroupActive`, `groupIds`, `deleteGroup`;
- `LinkRequester(deviceId)`: `request()`, `complete(response)`;
- functions: `verifyDeviceList`, `generateRecoveryCode`,
  `backupKeyFromRecoveryCode`, `openBackup`, `encryptAttachment`,
  `decryptAttachment`, `attachmentKeyToBytes`, `attachmentKeyFromBytes`,
  `generateStateKey`.

Every failure is a `CryptoError` (flat: the variant plus its message).

### Web (WebAssembly)

The browser is a full device: it can found and claim groups, change
membership, approve new devices and verify device lists, like the phones.
Import the ES module from `pkg-web/` (see "Web (wasm-bindgen)" for how it is
built):

```js
import init, { WebDevice, verifyDeviceList } from '<path>/crypto/pkg-web/breuer_crypto.js';
await init();                     // fetches breuer_crypto_bg.wasm next to the .js
// or: initSync({ module: wasmBytes })
```

Conventions: bytes are `Uint8Array`, ids are strings. 64-bit integers on
classes (epochs, the `version` argument of `signDeviceList`) are `bigint`.
Lists are plain arrays of plain objects with camelCase keys, declared in
`breuer_crypto.d.ts`:

```ts
interface MemberId    { userId: string; deviceId: string }
interface GroupMember { userId: string; deviceId: string; signaturePublicKey: Uint8Array }
interface DeviceEntry { deviceId: string; mlsSignaturePublicKey: Uint8Array; addedAtUnix: number }
interface DeviceList  { userId: string; version: number; devices: DeviceEntry[] }
```

Integers inside plain objects are `number` (a `bigint` is also accepted as
input). Result classes (`WebCommit`, `WebProcessed`, `WebJoined`, ...) keep
snake_case field names. Errors are thrown as JavaScript `Error`s carrying the
`CryptoError` message. Result objects hold wasm memory; call `free()` on
them (or let the garbage collector's finalizer do it).

`new WebDevice(userId, deviceId)`:

| Method | Returns |
|---|---|
| `WebDevice.fromSealedState(sealed, stateKey)`, `exportSealedState(stateKey)` | device / `Uint8Array` |
| `userId()`, `deviceId()`, `signaturePublicKey()` | string / `Uint8Array` |
| `generateKeyPackage()`, `generateKeyPackages(count)` | `Uint8Array` / `Uint8Array[]` (one-time) |
| `generateLastResortKeyPackage()` | `Uint8Array` |
| `generateIdentity()`, `setIdentitySecret(secret)`, `identityPublicKey()` | identity public key (`undefined` if none) |
| `signDeviceList(version: bigint, deviceIds: string[], keysConcat: Uint8Array, addedAtUnix: BigUint64Array)` | signed list bytes |
| `sealBackup(backupKey, history)` | backup blob |
| `approveLink(request, backupKey)` | `WebLinkApproval { response, code }` (existing-device side of linking) |
| `createGroup(groupId)` | |
| `selfUpdate(groupId)` | `WebCommit` |
| `addDevices(groupId, keyPackages: Uint8Array[])` | `WebCommit` (with `welcome`) |
| `removeDevices(groupId, devices: MemberId[])` | `WebCommit` |
| `hasPendingCommit(groupId)`, `mergePendingCommit(groupId)`, `clearPendingCommit(groupId)` | boolean / new epoch (`bigint`) / nothing |
| `joinGroup(welcome)` | `WebJoined { group_id, epoch, added_by_user_id, added_by_device_id, members: GroupMember[] }` |
| `encryptMessage(groupId, plaintext)` | message bytes |
| `processMessage(groupId, message)` | `WebProcessed` (below) |
| `groupEpoch(groupId)`, `groupMembers(groupId)`, `isGroupActive(groupId)`, `groupIds()` | `bigint` / `GroupMember[]` / boolean / `Uint8Array[]` |
| `deleteGroup(groupId)` | |

`WebCommit { commit, welcome?, epoch, new_epoch }`: post `commit` with
`epoch`; on success `mergePendingCommit`, then deliver `welcome`; on
`epoch_conflict` `clearPendingCommit`.

`WebProcessed { kind, plaintext, sender_user_id, sender_device_id, epoch,
self_removed, discarded_own_pending_commit, added, removed }`, where `kind`
is `"application"`, `"commit"` (sender = committer, `epoch` = new epoch,
`added` / `removed` are `GroupMember[]`), `"own"` or `"stale"`.

Free functions: `verifyDeviceList(signed, identityPublicKey, previous?:
DeviceList)` returns a `DeviceList` (throws on a bad signature or, given
`previous`, a version that is not newer); `deviceListAuthorizes(list,
deviceId, signaturePublicKey)`; `generateRecoveryCode()`,
`backupKeyFromRecoveryCode(code)`, `openBackup(backupKey, blob)`,
`sealBackup(backupKey, userId, identitySecret, history)`,
`encryptAttachment(plaintext)` (`{ ciphertext, key }`, `key` = 77-byte
encoding), `decryptAttachment(ciphertext, key)`, `generateStateKey()`.
`new WebLinkRequester(deviceId)`: `request()` (QR code bytes),
`complete(response)` (`{ user_id, identity_secret_key, backup_key, code }`).

## Tests and checks

```sh
cd crypto
cargo test                                   # unit tests and tests/scenarios.rs
cargo clippy --all-targets -- -D warnings
cargo clippy --all-targets --features wasm -- -D warnings
cargo fmt --check
cargo clippy --all-targets --features wasm,bindgen -- -D warnings
cargo clippy --target wasm32-unknown-unknown --all-targets --features wasm -- -D warnings
cargo build --target wasm32-unknown-unknown --features wasm
./scripts/build-web.sh && node scripts/web-roundtrip.mjs   # WebAssembly + native interop
```

`tests/scenarios.rs` covers: Alice (two devices) creates the family group
and adds Bob; all three exchange messages; Bob is removed and cannot read
anything sent afterwards (not even with a copy of his earlier state); a
member added later cannot read posts from before they joined; a group
survives export, sealing and import of a device's state mid-conversation;
two devices commit on the same epoch, the server accepts one, the other
clears its pending commit, processes the winner and retries successfully;
messages from the previous epoch still decrypt; device lists vouch for
group members; first device, approval and recovery-code restore;
attachments carried inside group messages; a founder claims a new group
with `self_update` and a later self-update is an ordinary commit for the
other members; two devices found the same group at once, one wins, the
other clears, deletes its group and joins from the winner's Welcome; one
last-resort KeyPackage serves Welcomes for two groups (a one-time package
serves only one).

`scripts/web-roundtrip.mjs` (Node 18 or later) loads `pkg-web/` and drives
`examples/native_peer.rs` over stdin/stdout: a wasm device founds and
claims a group, adds the native device and a second wasm device in one
commit, all three exchange messages, the wasm device removes the native
device (which then cannot read new messages); it also covers a lost commit
race, device-list verification and authorization, linking approved from the
browser, backups, a last-resort package used for two groups and sealed
state.

## Bindings

Swift and Kotlin bindings are generated from the compiled library:

```sh
cd crypto
./scripts/generate-bindings.sh
```

The script builds the library, runs the `uniffi-bindgen` binary of this
crate (`cargo run --features bindgen --bin uniffi-bindgen -- generate
--library target/debug/libbreuer_crypto.so --language swift|kotlin ...`)
and strips the emoji UniFFI puts in two header comments (the repository
allows none). Names come from `uniffi.toml`: Swift module `BreuerCrypto`
(C module `BreuerCryptoFFI`), Kotlin package `center.breuer.crypto`.
Regenerate and commit the bindings whenever the exported API changes; the
Swift/Kotlin files must match the library they are used with.

## Building for the platforms

Only the host build is verified here; the commands below are the standard
ones for each platform.

### iOS (xcframework)

On a Mac with Xcode:

```sh
cd crypto
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
cargo build --release --target aarch64-apple-ios
cargo build --release --target aarch64-apple-ios-sim
cargo build --release --target x86_64-apple-ios
mkdir -p target/ios-sim target/headers
lipo -create \
  target/aarch64-apple-ios-sim/release/libbreuer_crypto.a \
  target/x86_64-apple-ios/release/libbreuer_crypto.a \
  -output target/ios-sim/libbreuer_crypto.a
cp bindings/swift/BreuerCryptoFFI.h target/headers/
cp bindings/swift/BreuerCryptoFFI.modulemap target/headers/module.modulemap
rm -rf target/BreuerCryptoFFI.xcframework
xcodebuild -create-xcframework \
  -library target/aarch64-apple-ios/release/libbreuer_crypto.a -headers target/headers \
  -library target/ios-sim/libbreuer_crypto.a -headers target/headers \
  -output target/BreuerCryptoFFI.xcframework
```

Add `BreuerCryptoFFI.xcframework` and `bindings/swift/BreuerCrypto.swift`
to the Xcode project.

### Android (cargo-ndk)

With the Android NDK installed (`ANDROID_NDK_HOME` set):

```sh
cargo install cargo-ndk
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cd crypto
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 \
  -o ../android/app/src/main/jniLibs build --release
```

Copy `bindings/kotlin/center/breuer/crypto/breuer_crypto.kt` into the app's
Kotlin sources and add JNA, which the generated code uses: a current 5.x
release of `net.java.dev.jna:jna` as an `@aar` dependency.

### Web (wasm-bindgen)

```sh
cd crypto
./scripts/build-web.sh
```

The script adds the `wasm32-unknown-unknown` target, installs
`wasm-bindgen-cli` 0.2.130 into `~/.cargo/bin` if it is missing (it must
equal the `wasm-bindgen` version in `Cargo.lock`), runs
`cargo build --release --target wasm32-unknown-unknown --features wasm`,
then `wasm-bindgen --target web --out-dir pkg-web`. If `wasm-opt`
(binaryen) is on `PATH` it also runs `wasm-opt -Oz` (features taken from the
module's `target_features` section). It deletes the `.gitignore` that
wasm-bindgen writes, because `pkg-web/` is committed.

`pkg-web/` holds `breuer_crypto.js` (ES module), `breuer_crypto_bg.wasm`,
`breuer_crypto.d.ts` and `breuer_crypto_bg.wasm.d.ts`. The `.wasm` is about
1.9 MB after `wasm-opt -Oz` (about 2.6 MB without it). The `wasm` feature
turns on OpenMLS's `js` feature (browser time and randomness) and the
getrandom JavaScript backends. Rebuild and commit `pkg-web/` whenever the
crate changes.

## Dependencies

Direct dependencies (exact versions in `Cargo.lock`): openmls 0.9.2,
openmls_rust_crypto / openmls_basic_credential / openmls_memory_storage /
openmls_traits 0.6.0 (released together with openmls 0.9), tls_codec 0.5,
ed25519-dalek 2.2, x25519-dalek 2.0, aes-gcm 0.10, hkdf 0.13, sha2 0.11,
zeroize 1.9, bip39 2.2, getrandom 0.4 (and 0.2 with `js` for wasm), serde
1.0, postcard 1.1, thiserror 2.0, uniffi 0.32.2 (not on wasm),
wasm-bindgen 0.2.130 and js-sys 0.3.107 (feature `wasm`). The RustCrypto crates are the same
major versions OpenMLS uses, so they are shared rather than duplicated.

Every locked version was published at least two weeks before it was
added. When updating, keep that rule (`cargo update -p NAME --precise
VERSION` to step back).
