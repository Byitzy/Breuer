//! WebAssembly exports for the web app (feature `wasm`).
//!
//! The web is a feed-and-photos device: it sets itself up, is approved by a
//! phone (linking) or restores with the recovery code, joins family and
//! joint-event feed groups from Welcomes, reads and writes feed posts and
//! handles attachments. It does not create groups or change membership.
//! Errors are thrown as JavaScript `Error`s carrying the [`CryptoError`]
//! message.

use wasm_bindgen::prelude::*;

use crate::error::CryptoError;
use crate::{attachments, backup, device, groups, identity, linking, state};

fn js(e: CryptoError) -> JsError {
    JsError::new(&e.to_string())
}

type JsResult<T> = Result<T, JsError>;

/// One browser device.
#[wasm_bindgen]
pub struct WebDevice {
    inner: device::Device,
}

/// Result of processing a group message. `kind` is `"application"`,
/// `"commit"`, `"own"` or `"stale"` (nothing to do for the last two).
#[wasm_bindgen(getter_with_clone)]
pub struct WebProcessed {
    pub kind: String,
    pub plaintext: Vec<u8>,
    pub sender_user_id: String,
    pub sender_device_id: String,
    pub epoch: u64,
    pub self_removed: bool,
}

/// Result of joining a group.
#[wasm_bindgen(getter_with_clone)]
pub struct WebJoined {
    pub group_id: Vec<u8>,
    pub epoch: u64,
    pub added_by_user_id: String,
    pub added_by_device_id: String,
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

    /// One KeyPackage (call repeatedly for several).
    #[wasm_bindgen(js_name = generateKeyPackage)]
    pub fn generate_key_package(&self) -> JsResult<Vec<u8>> {
        let mut kps = self.inner.generate_key_packages(1).map_err(js)?;
        kps.pop().ok_or_else(|| js(CryptoError::Random))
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

    #[wasm_bindgen(js_name = joinGroup)]
    pub fn join_group(&mut self, welcome: &[u8]) -> JsResult<WebJoined> {
        let j = self.inner.join_group(welcome).map_err(js)?;
        Ok(WebJoined {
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
                    epoch,
                    self_removed: false,
                },
                groups::ProcessedMessage::CommitApplied {
                    committer,
                    new_epoch,
                    self_removed,
                    ..
                } => WebProcessed {
                    sender_user_id: committer.user_id,
                    sender_device_id: committer.device_id,
                    self_removed,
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

    #[wasm_bindgen(js_name = deleteGroup)]
    pub fn delete_group(&mut self, group_id: &[u8]) -> JsResult<()> {
        self.inner.delete_group(group_id).map_err(js)
    }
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
