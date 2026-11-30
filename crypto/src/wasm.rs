//! WebAssembly exports for the web app (feature `wasm`).
//!
//! The browser is a full device: it sets itself up, is approved by another
//! device (linking) or restores with the recovery code, approves new devices
//! itself, founds and claims groups, adds and removes devices, joins from
//! Welcomes, reads and writes messages and handles attachments.
//!
//! JavaScript surface: bytes are `Uint8Array`, ids are strings, 64-bit
//! integers on classes are `bigint`. Lists are plain arrays of plain objects
//! with camelCase keys (`MemberId`, `GroupMember`, `DeviceList`,
//! `DeviceEntry`, declared in the generated `.d.ts`); integers inside plain
//! objects are `number` (a `bigint` is also accepted on input). Errors are
//! thrown as JavaScript `Error`s carrying the [`CryptoError`] message.

use js_sys::{Array, Object, Reflect, Uint8Array};
use wasm_bindgen::prelude::*;

use crate::error::CryptoError;
use crate::{attachments, backup, device, groups, identity, linking, state};

fn js(e: CryptoError) -> JsError {
    JsError::new(&e.to_string())
}

type JsResult<T> = Result<T, JsError>;

#[wasm_bindgen(typescript_custom_section)]
const TS_TYPES: &str = r#"
/** A device in a group, identified by its owner and device id. */
export interface MemberId {
  userId: string;
  deviceId: string;
}

/** A group member with its MLS signature public key (Ed25519, 32 bytes). */
export interface GroupMember extends MemberId {
  signaturePublicKey: Uint8Array;
}

/** One device of a person's signed device list. */
export interface DeviceEntry {
  deviceId: string;
  mlsSignaturePublicKey: Uint8Array;
  addedAtUnix: number;
}

/** A person's device list, as returned by verifyDeviceList. */
export interface DeviceList {
  userId: string;
  version: number;
  devices: DeviceEntry[];
}
"#;

#[wasm_bindgen]
extern "C" {
    /// A JavaScript `GroupMember[]`.
    #[derive(Clone)]
    #[wasm_bindgen(typescript_type = "GroupMember[]")]
    pub type GroupMemberArray;
}

// --- Plain JavaScript objects -------------------------------------------

/// Largest integer a JavaScript `number` represents exactly.
const MAX_SAFE_INTEGER: u64 = (1 << 53) - 1;

fn bad_input(msg: impl Into<String>) -> JsError {
    js(CryptoError::InvalidInput(msg.into()))
}

fn new_object(fields: &[(&str, JsValue)]) -> JsValue {
    let obj = Object::new();
    for (key, value) in fields {
        // Setting a property on a fresh plain object cannot fail.
        let _ = Reflect::set(&obj, &JsValue::from_str(key), value);
    }
    obj.into()
}

fn bytes(b: &[u8]) -> JsValue {
    Uint8Array::from(b).into()
}

/// A `u64` as a `number` (a `bigint` above 2^53 - 1).
fn number(n: u64) -> JsValue {
    if n <= MAX_SAFE_INTEGER {
        JsValue::from_f64(n as f64)
    } else {
        JsValue::from(n)
    }
}

fn field(obj: &JsValue, key: &str) -> JsResult<JsValue> {
    if !obj.is_object() {
        return Err(bad_input(format!("expected an object with {key}")));
    }
    Reflect::get(obj, &JsValue::from_str(key)).map_err(|_| bad_input(format!("cannot read {key}")))
}

fn string_field(obj: &JsValue, key: &str) -> JsResult<String> {
    field(obj, key)?
        .as_string()
        .ok_or_else(|| bad_input(format!("{key} must be a string")))
}

fn bytes_field(obj: &JsValue, key: &str) -> JsResult<Vec<u8>> {
    field(obj, key)?
        .dyn_into::<Uint8Array>()
        .map(|a| a.to_vec())
        .map_err(|_| bad_input(format!("{key} must be a Uint8Array")))
}

/// Reads a non-negative integer given as a `number` or a `bigint`.
fn u64_field(obj: &JsValue, key: &str) -> JsResult<u64> {
    let v = field(obj, key)?;
    let bad = || bad_input(format!("{key} must be a non-negative integer"));
    if let Some(f) = v.as_f64() {
        if f.fract() != 0.0 || !(0.0..=MAX_SAFE_INTEGER as f64).contains(&f) {
            return Err(bad());
        }
        return Ok(f as u64);
    }
    if v.is_bigint() {
        return u64::try_from(v).map_err(|_| bad());
    }
    Err(bad())
}

fn array_field(obj: &JsValue, key: &str) -> JsResult<Array> {
    field(obj, key)?
        .dyn_into::<Array>()
        .map_err(|_| bad_input(format!("{key} must be an array")))
}

fn member_object(m: &groups::GroupMember) -> JsValue {
    new_object(&[
        ("userId", JsValue::from_str(&m.member.user_id)),
        ("deviceId", JsValue::from_str(&m.member.device_id)),
        ("signaturePublicKey", bytes(&m.signature_public_key)),
    ])
}

fn member_array(list: &[groups::GroupMember]) -> GroupMemberArray {
    list.iter()
        .map(member_object)
        .collect::<Array>()
        .unchecked_into()
}

fn device_list_object(l: &identity::DeviceList) -> JsValue {
    let devices: Array = l
        .devices
        .iter()
        .map(|d| {
            new_object(&[
                ("deviceId", JsValue::from_str(&d.device_id)),
                ("mlsSignaturePublicKey", bytes(&d.mls_signature_public_key)),
                ("addedAtUnix", number(d.added_at_unix)),
            ])
        })
        .collect();
    new_object(&[
        ("userId", JsValue::from_str(&l.user_id)),
        ("version", number(l.version)),
        ("devices", devices.into()),
    ])
}

fn device_list_from_object(obj: &JsValue) -> JsResult<identity::DeviceList> {
    let devices = array_field(obj, "devices")?
        .iter()
        .map(|d| {
            Ok(identity::DeviceEntry {
                device_id: string_field(&d, "deviceId")?,
                mls_signature_public_key: bytes_field(&d, "mlsSignaturePublicKey")?,
                added_at_unix: u64_field(&d, "addedAtUnix")?,
            })
        })
        .collect::<JsResult<Vec<_>>>()?;
    Ok(identity::DeviceList {
        user_id: string_field(obj, "userId")?,
        version: u64_field(obj, "version")?,
        devices,
    })
}

/// One browser device.
#[wasm_bindgen]
pub struct WebDevice {
    inner: device::Device,
}

/// Result of processing a group message. `kind` is `"application"`,
/// `"commit"`, `"own"` or `"stale"` (nothing to do for the last two).
///
/// For `"commit"`: the sender fields name the committer, `epoch` is the new
/// epoch, `added` and `removed` are `GroupMember[]`. Check every added
/// device against its owner's verified device list
/// (`deviceListAuthorizes`) before trusting the group.
#[wasm_bindgen(getter_with_clone)]
pub struct WebProcessed {
    pub kind: String,
    pub plaintext: Vec<u8>,
    pub sender_user_id: String,
    pub sender_device_id: String,
    pub epoch: u64,
    pub self_removed: bool,
    pub discarded_own_pending_commit: bool,
    pub added: GroupMemberArray,
    pub removed: GroupMemberArray,
}

/// Result of joining a group. `members` is `GroupMember[]`; check each
/// against its owner's verified device list.
#[wasm_bindgen(getter_with_clone)]
pub struct WebJoined {
    pub group_id: Vec<u8>,
    pub epoch: u64,
    pub added_by_user_id: String,
    pub added_by_device_id: String,
    pub members: GroupMemberArray,
}

/// A commit for the server. Post `commit` with `epoch` as the
/// compare-and-set value; after the server accepts it call
/// `mergePendingCommit`, then deliver `welcome` (present when devices were
/// added). On `epoch_conflict` call `clearPendingCommit`.
#[wasm_bindgen(getter_with_clone)]
pub struct WebCommit {
    pub commit: Vec<u8>,
    pub welcome: Option<Vec<u8>>,
    pub epoch: u64,
    pub new_epoch: u64,
}

impl From<groups::CommitBundle> for WebCommit {
    fn from(b: groups::CommitBundle) -> Self {
        Self {
            commit: b.commit,
            welcome: b.welcome,
            epoch: b.epoch,
            new_epoch: b.new_epoch,
        }
    }
}

/// Existing device's answer to a scanned link request: send `response` to
/// the new device through the server and show `code` to the person.
#[wasm_bindgen(getter_with_clone)]
pub struct WebLinkApproval {
    pub response: Vec<u8>,
    pub code: String,
}

#[wasm_bindgen]
impl WebDevice {
    #[wasm_bindgen(constructor)]
    pub fn new(user_id: &str, device_id: &str) -> JsResult<WebDevice> {
        Ok(Self {
            inner: device::Device::new(user_id, device_id).map_err(js)?,
        })
    }

    /// Restores from `exportSealedState` output and its 32-byte key.
    #[wasm_bindgen(js_name = fromSealedState)]
    pub fn from_sealed_state(sealed: &[u8], state_key: &[u8]) -> JsResult<WebDevice> {
        let key = state::StateKey::from_bytes(state_key).map_err(js)?;
        let plain = state::open_state(sealed, &key).map_err(js)?;
        Ok(Self {
            inner: device::Device::import_state(&plain).map_err(js)?,
        })
    }

    #[wasm_bindgen(js_name = exportSealedState)]
    pub fn export_sealed_state(&self, state_key: &[u8]) -> JsResult<Vec<u8>> {
        let key = state::StateKey::from_bytes(state_key).map_err(js)?;
        let plain = self.inner.export_state().map_err(js)?;
        state::seal_state(&plain, &key).map_err(js)
    }

    #[wasm_bindgen(js_name = signaturePublicKey)]
    pub fn signature_public_key(&self) -> Vec<u8> {
        self.inner.signature_public_key()
    }

    #[wasm_bindgen(js_name = userId)]
    pub fn user_id(&self) -> String {
        self.inner.user_id().to_owned()
    }

    #[wasm_bindgen(js_name = deviceId)]
    pub fn device_id(&self) -> String {
        self.inner.device_id().to_owned()
    }

    /// One KeyPackage (call repeatedly for several).
    #[wasm_bindgen(js_name = generateKeyPackage)]
    pub fn generate_key_package(&self) -> JsResult<Vec<u8>> {
        let mut kps = self.inner.generate_key_packages(1).map_err(js)?;
        kps.pop().ok_or_else(|| js(CryptoError::Random))
    }

    /// `count` one-time KeyPackages (1 to 500).
    #[wasm_bindgen(js_name = generateKeyPackages)]
    pub fn generate_key_packages(&self, count: u32) -> JsResult<Vec<Uint8Array>> {
        Ok(self
            .inner
            .generate_key_packages(count)
            .map_err(js)?
            .iter()
            .map(|kp| Uint8Array::from(kp.as_slice()))
            .collect())
    }

    /// One last-resort KeyPackage: reusable for several Welcomes, handed out
    /// by the server only when the one-time packages have run out.
    #[wasm_bindgen(js_name = generateLastResortKeyPackage)]
    pub fn generate_last_resort_key_package(&self) -> JsResult<Vec<u8>> {
        self.inner.generate_last_resort_key_package().map_err(js)
    }

    /// First device only: creates the identity key; returns its public key.
    #[wasm_bindgen(js_name = generateIdentity)]
    pub fn generate_identity(&mut self) -> JsResult<Vec<u8>> {
        Ok(self.inner.generate_identity().map_err(js)?.to_vec())
    }

    #[wasm_bindgen(js_name = setIdentitySecret)]
    pub fn set_identity_secret(&mut self, secret: &[u8]) -> JsResult<Vec<u8>> {
        Ok(self.inner.set_identity_secret(secret).map_err(js)?.to_vec())
    }

    #[wasm_bindgen(js_name = identityPublicKey)]
    pub fn identity_public_key(&self) -> Option<Vec<u8>> {
        self.inner.identity_public_key().map(|k| k.to_vec())
    }

    /// Signs a device list given as its parts: parallel arrays of device
    /// ids, 32-byte keys (concatenated) and timestamps.
    #[wasm_bindgen(js_name = signDeviceList)]
    pub fn sign_device_list(
        &self,
        version: u64,
        device_ids: Vec<String>,
        signature_keys_concat: &[u8],
        added_at_unix: Vec<u64>,
    ) -> JsResult<Vec<u8>> {
        if signature_keys_concat.len() != device_ids.len() * 32
            || added_at_unix.len() != device_ids.len()
        {
            return Err(js(CryptoError::InvalidInput("array lengths differ".into())));
        }
        let devices = device_ids
            .into_iter()
            .zip(signature_keys_concat.chunks(32))
            .zip(added_at_unix)
            .map(|((device_id, key), added_at_unix)| identity::DeviceEntry {
                device_id,
                mls_signature_public_key: key.to_vec(),
                added_at_unix,
            })
            .collect();
        let list = identity::DeviceList {
            user_id: self.inner.user_id().to_owned(),
            version,
            devices,
        };
        self.inner
            .sign_device_list(&list)
            .and_then(|s| s.to_bytes())
            .map_err(js)
    }

    /// Seals a backup of this person's identity key and `history`.
    #[wasm_bindgen(js_name = sealBackup)]
    pub fn seal_backup(&self, backup_key: &[u8], history: &[u8]) -> JsResult<Vec<u8>> {
        let identity = self
            .inner
            .identity()
            .ok_or(CryptoError::NoIdentityKey)
            .map_err(js)?;
        backup::seal_backup(
            &backup::BackupKey::from_bytes(backup_key).map_err(js)?,
            &backup::BackupPayload {
                user_id: self.inner.user_id().to_owned(),
                identity_secret_key: identity.secret_bytes().to_vec(),
                history: history.to_vec(),
            },
        )
        .map_err(js)
    }

    /// Existing device: approves a scanned link request (the QR code bytes),
    /// sending the identity key and `backupKey` to the new device.
    #[wasm_bindgen(js_name = approveLink)]
    pub fn approve_link(&self, request: &[u8], backup_key: &[u8]) -> JsResult<WebLinkApproval> {
        let identity = self
            .inner
            .identity()
            .ok_or(CryptoError::NoIdentityKey)
            .map_err(js)?;
        let req = linking::LinkRequest::from_bytes(request).map_err(js)?;
        let (response, code) = linking::approve_link(
            &req,
            &linking::LinkPayload {
                user_id: self.inner.user_id().to_owned(),
                identity_secret_key: identity.secret_bytes().to_vec(),
                backup_key: backup_key.to_vec(),
            },
        )
        .map_err(js)?;
        Ok(WebLinkApproval {
            response: response.to_bytes().map_err(js)?,
            code,
        })
    }

    // --- Groups ---------------------------------------------------------

    /// Creates a group with this device as its only member (epoch 0).
    #[wasm_bindgen(js_name = createGroup)]
    pub fn create_group(&mut self, group_id: &[u8]) -> JsResult<()> {
        self.inner.create_group(group_id).map_err(js)
    }

    /// Pending commit refreshing only this device's leaf; claims a new group
    /// at epoch 0.
    #[wasm_bindgen(js_name = selfUpdate)]
    pub fn self_update(&mut self, group_id: &[u8]) -> JsResult<WebCommit> {
        Ok(self.inner.self_update(group_id).map_err(js)?.into())
    }

    /// Pending commit adding the devices behind `keyPackages` (one commit,
    /// one Welcome for all of them).
    #[wasm_bindgen(js_name = addDevices)]
    pub fn add_devices(
        &mut self,
        group_id: &[u8],
        key_packages: Vec<Uint8Array>,
    ) -> JsResult<WebCommit> {
        let kps: Vec<Vec<u8>> = key_packages.iter().map(Uint8Array::to_vec).collect();
        Ok(self.inner.add_devices(group_id, &kps).map_err(js)?.into())
    }

    /// Pending commit removing the given devices (`MemberId[]`).
    #[wasm_bindgen(js_name = removeDevices)]
    pub fn remove_devices(
        &mut self,
        group_id: &[u8],
        #[wasm_bindgen(unchecked_param_type = "MemberId[]")] devices: Array,
    ) -> JsResult<WebCommit> {
        let devices = devices
            .iter()
            .map(|d| {
                Ok(device::MemberId {
                    user_id: string_field(&d, "userId")?,
                    device_id: string_field(&d, "deviceId")?,
                })
            })
            .collect::<JsResult<Vec<_>>>()?;
        Ok(self
            .inner
            .remove_devices(group_id, &devices)
            .map_err(js)?
            .into())
    }

    #[wasm_bindgen(js_name = hasPendingCommit)]
    pub fn has_pending_commit(&self, group_id: &[u8]) -> JsResult<bool> {
        self.inner.has_pending_commit(group_id).map_err(js)
    }

    /// After the server accepted our commit. Returns the new epoch.
    #[wasm_bindgen(js_name = mergePendingCommit)]
    pub fn merge_pending_commit(&mut self, group_id: &[u8]) -> JsResult<u64> {
        self.inner.merge_pending_commit(group_id).map_err(js)
    }

    /// After the server rejected our commit (`epoch_conflict`).
    #[wasm_bindgen(js_name = clearPendingCommit)]
    pub fn clear_pending_commit(&mut self, group_id: &[u8]) -> JsResult<()> {
        self.inner.clear_pending_commit(group_id).map_err(js)
    }

    #[wasm_bindgen(js_name = joinGroup)]
    pub fn join_group(&mut self, welcome: &[u8]) -> JsResult<WebJoined> {
        let j = self.inner.join_group(welcome).map_err(js)?;
        Ok(WebJoined {
            members: member_array(&j.members),
            group_id: j.group_id,
            epoch: j.epoch,
            added_by_user_id: j.added_by.user_id,
            added_by_device_id: j.added_by.device_id,
        })
    }

    #[wasm_bindgen(js_name = encryptMessage)]
    pub fn encrypt_message(&mut self, group_id: &[u8], plaintext: &[u8]) -> JsResult<Vec<u8>> {
        self.inner.encrypt_message(group_id, plaintext).map_err(js)
    }

    #[wasm_bindgen(js_name = processMessage)]
    pub fn process_message(&mut self, group_id: &[u8], message: &[u8]) -> JsResult<WebProcessed> {
        let empty = |kind: &str, epoch: u64| WebProcessed {
            kind: kind.into(),
            plaintext: Vec::new(),
            sender_user_id: String::new(),
            sender_device_id: String::new(),
            epoch,
            self_removed: false,
            discarded_own_pending_commit: false,
            added: member_array(&[]),
            removed: member_array(&[]),
        };
        Ok(
            match self.inner.process_message(group_id, message).map_err(js)? {
                groups::ProcessedMessage::Application {
                    plaintext,
                    sender,
                    epoch,
                } => WebProcessed {
                    kind: "application".into(),
                    plaintext,
                    sender_user_id: sender.user_id,
                    sender_device_id: sender.device_id,
                    ..empty("application", epoch)
                },
                groups::ProcessedMessage::CommitApplied {
                    committer,
                    new_epoch,
                    added,
                    removed,
                    self_removed,
                    discarded_own_pending_commit,
                } => WebProcessed {
                    sender_user_id: committer.user_id,
                    sender_device_id: committer.device_id,
                    self_removed,
                    discarded_own_pending_commit,
                    added: member_array(&added),
                    removed: member_array(&removed),
                    ..empty("commit", new_epoch)
                },
                groups::ProcessedMessage::OwnMessage => empty("own", 0),
                groups::ProcessedMessage::StaleCommit { epoch } => empty("stale", epoch),
            },
        )
    }

    #[wasm_bindgen(js_name = groupEpoch)]
    pub fn group_epoch(&self, group_id: &[u8]) -> JsResult<u64> {
        self.inner.group_epoch(group_id).map_err(js)
    }

    /// The group's current members (`GroupMember[]`, one per device).
    #[wasm_bindgen(js_name = groupMembers)]
    pub fn group_members(&self, group_id: &[u8]) -> JsResult<GroupMemberArray> {
        Ok(member_array(
            &self.inner.group_members(group_id).map_err(js)?,
        ))
    }

    /// True while this device is a member of the group.
    #[wasm_bindgen(js_name = isGroupActive)]
    pub fn is_group_active(&self, group_id: &[u8]) -> JsResult<bool> {
        self.inner.is_group_active(group_id).map_err(js)
    }

    /// Ids of the groups stored on this device.
    #[wasm_bindgen(js_name = groupIds)]
    pub fn group_ids(&self) -> Vec<Uint8Array> {
        self.inner
            .group_ids()
            .iter()
            .map(|g| Uint8Array::from(g.as_slice()))
            .collect()
    }

    #[wasm_bindgen(js_name = deleteGroup)]
    pub fn delete_group(&mut self, group_id: &[u8]) -> JsResult<()> {
        self.inner.delete_group(group_id).map_err(js)
    }
}

/// Verifies a signed device list with its owner's identity public key and
/// returns it as a `DeviceList`. Pass the last list accepted for that person
/// as `previous` to reject rollbacks (the new version must be higher).
#[wasm_bindgen(js_name = verifyDeviceList, unchecked_return_type = "DeviceList")]
pub fn verify_device_list(
    signed: &[u8],
    identity_public_key: &[u8],
    #[wasm_bindgen(unchecked_optional_param_type = "DeviceList | null")] previous: JsValue,
) -> JsResult<JsValue> {
    let prev = if previous.is_undefined() || previous.is_null() {
        None
    } else {
        Some(device_list_from_object(&previous)?)
    };
    let list = identity::SignedDeviceList::from_bytes(signed)
        .and_then(|s| s.verify(identity_public_key, prev.as_ref()))
        .map_err(js)?;
    Ok(device_list_object(&list))
}

/// True when `list` (from `verifyDeviceList`) contains `deviceId` with
/// exactly this MLS signature key. Use it on every group member.
#[wasm_bindgen(js_name = deviceListAuthorizes)]
pub fn device_list_authorizes(
    #[wasm_bindgen(unchecked_param_type = "DeviceList")] list: JsValue,
    device_id: &str,
    signature_public_key: &[u8],
) -> JsResult<bool> {
    Ok(device_list_from_object(&list)?.authorizes(device_id, signature_public_key))
}

/// A new 24-word recovery code.
#[wasm_bindgen(js_name = generateRecoveryCode)]
pub fn generate_recovery_code() -> JsResult<String> {
    backup::generate_recovery_code().map_err(js)
}

/// New-device side of linking.
#[wasm_bindgen]
pub struct WebLinkRequester {
    secret: linking::LinkSecret,
}

/// What the browser receives from the approving phone.
#[wasm_bindgen(getter_with_clone)]
pub struct WebLinkResult {
    pub user_id: String,
    pub identity_secret_key: Vec<u8>,
    pub backup_key: Vec<u8>,
    pub code: String,
}

#[wasm_bindgen]
impl WebLinkRequester {
    #[wasm_bindgen(constructor)]
    pub fn new(device_id: &str) -> JsResult<WebLinkRequester> {
        Ok(Self {
            secret: linking::LinkSecret::new(device_id).map_err(js)?,
        })
    }

    /// Bytes to show as a QR code.
    pub fn request(&self) -> JsResult<Vec<u8>> {
        self.secret.request().to_bytes().map_err(js)
    }

    pub fn complete(&self, response: &[u8]) -> JsResult<WebLinkResult> {
        let resp = linking::LinkResponse::from_bytes(response).map_err(js)?;
        let (p, code) = self.secret.complete(&resp).map_err(js)?;
        Ok(WebLinkResult {
            user_id: p.user_id.clone(),
            identity_secret_key: p.identity_secret_key.clone(),
            backup_key: p.backup_key.clone(),
            code,
        })
    }
}

#[wasm_bindgen(js_name = backupKeyFromRecoveryCode)]
pub fn backup_key_from_recovery_code(code: &str) -> JsResult<Vec<u8>> {
    Ok(backup::backup_key_from_recovery_code(code)
        .map_err(js)?
        .as_bytes()
        .to_vec())
}

/// Opens a backup; returns the identity secret key and the history as one
/// object.
#[wasm_bindgen(getter_with_clone)]
pub struct WebBackup {
    pub user_id: String,
    pub identity_secret_key: Vec<u8>,
    pub history: Vec<u8>,
}

#[wasm_bindgen(js_name = openBackup)]
pub fn open_backup(backup_key: &[u8], blob: &[u8]) -> JsResult<WebBackup> {
    let key = backup::BackupKey::from_bytes(backup_key).map_err(js)?;
    let p = backup::open_backup(&key, blob).map_err(js)?;
    Ok(WebBackup {
        user_id: p.user_id.clone(),
        identity_secret_key: p.identity_secret_key.clone(),
        history: p.history.clone(),
    })
}

#[wasm_bindgen(js_name = sealBackup)]
pub fn seal_backup(
    backup_key: &[u8],
    user_id: &str,
    identity_secret_key: &[u8],
    history: &[u8],
) -> JsResult<Vec<u8>> {
    let key = backup::BackupKey::from_bytes(backup_key).map_err(js)?;
    backup::seal_backup(
        &key,
        &backup::BackupPayload {
            user_id: user_id.to_owned(),
            identity_secret_key: identity_secret_key.to_vec(),
            history: history.to_vec(),
        },
    )
    .map_err(js)
}

/// Encrypted file plus its 77-byte key record (see `AttachmentKey`).
#[wasm_bindgen(getter_with_clone)]
pub struct WebAttachment {
    pub ciphertext: Vec<u8>,
    pub key: Vec<u8>,
}

#[wasm_bindgen(js_name = encryptAttachment)]
pub fn encrypt_attachment(plaintext: &[u8]) -> JsResult<WebAttachment> {
    let (ciphertext, key) = attachments::encrypt_attachment(plaintext).map_err(js)?;
    Ok(WebAttachment {
        ciphertext,
        key: key.to_bytes(),
    })
}

/// `key` is the 77-byte encoding from `encryptAttachment`.
#[wasm_bindgen(js_name = decryptAttachment)]
pub fn decrypt_attachment(ciphertext: &[u8], key: &[u8]) -> JsResult<Vec<u8>> {
    let key = attachments::AttachmentKey::from_bytes(key).map_err(js)?;
    attachments::decrypt_attachment(ciphertext, &key).map_err(js)
}

#[wasm_bindgen(js_name = generateStateKey)]
pub fn generate_state_key() -> JsResult<Vec<u8>> {
    Ok(state::StateKey::generate().map_err(js)?.as_bytes().to_vec())
}
