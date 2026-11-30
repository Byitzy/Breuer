//! UniFFI bindings for iOS (Swift) and Android (Kotlin).
//!
//! A coarse object API: [`CryptoDevice`] holds one device's state behind a
//! mutex; [`LinkRequester`] holds a new device's ephemeral linking secret.
//! Everything else is a free function. All types are bytes, strings,
//! integers, records and enums; every failure is a [`CryptoError`].

use std::sync::{Arc, Mutex, MutexGuard};

use crate::error::{CryptoError, Result};
use crate::{attachments, backup, device, groups, identity, linking, state};

// --- Records ------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MemberId {
    pub user_id: String,
    pub device_id: String,
}

impl From<device::MemberId> for MemberId {
    fn from(m: device::MemberId) -> Self {
        Self {
            user_id: m.user_id,
            device_id: m.device_id,
        }
    }
}

impl From<MemberId> for device::MemberId {
    fn from(m: MemberId) -> Self {
        Self {
            user_id: m.user_id,
            device_id: m.device_id,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GroupMember {
    pub user_id: String,
    pub device_id: String,
    pub signature_public_key: Vec<u8>,
}

impl From<groups::GroupMember> for GroupMember {
    fn from(m: groups::GroupMember) -> Self {
        Self {
            user_id: m.member.user_id,
            device_id: m.member.device_id,
            signature_public_key: m.signature_public_key,
        }
    }
}

fn members(list: Vec<groups::GroupMember>) -> Vec<GroupMember> {
    list.into_iter().map(Into::into).collect()
}

/// A commit for the server. Send `commit` with `epoch` as the
/// compare-and-set value; deliver `welcome` only after the commit is
/// accepted and merged.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CommitBundle {
    pub commit: Vec<u8>,
    pub welcome: Option<Vec<u8>>,
    pub epoch: u64,
    pub new_epoch: u64,
}

impl From<groups::CommitBundle> for CommitBundle {
    fn from(b: groups::CommitBundle) -> Self {
        Self {
            commit: b.commit,
            welcome: b.welcome,
            epoch: b.epoch,
            new_epoch: b.new_epoch,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct JoinedGroup {
    pub group_id: Vec<u8>,
    pub epoch: u64,
    pub added_by: MemberId,
    pub members: Vec<GroupMember>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ProcessedMessage {
    Application {
        plaintext: Vec<u8>,
        sender: MemberId,
        epoch: u64,
    },
    CommitApplied {
        committer: MemberId,
        new_epoch: u64,
        added: Vec<GroupMember>,
        removed: Vec<GroupMember>,
        self_removed: bool,
        discarded_own_pending_commit: bool,
    },
    OwnMessage,
    StaleCommit {
        epoch: u64,
    },
}

impl From<groups::ProcessedMessage> for ProcessedMessage {
    fn from(p: groups::ProcessedMessage) -> Self {
        match p {
            groups::ProcessedMessage::Application {
                plaintext,
                sender,
                epoch,
            } => Self::Application {
                plaintext,
                sender: sender.into(),
                epoch,
            },
            groups::ProcessedMessage::CommitApplied {
                committer,
                new_epoch,
                added,
                removed,
                self_removed,
                discarded_own_pending_commit,
            } => Self::CommitApplied {
                committer: committer.into(),
                new_epoch,
                added: members(added),
                removed: members(removed),
                self_removed,
                discarded_own_pending_commit,
            },
            groups::ProcessedMessage::OwnMessage => Self::OwnMessage,
            groups::ProcessedMessage::StaleCommit { epoch } => Self::StaleCommit { epoch },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DeviceEntry {
    pub device_id: String,
    pub mls_signature_public_key: Vec<u8>,
    pub added_at_unix: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DeviceList {
    pub user_id: String,
    pub version: u64,
    pub devices: Vec<DeviceEntry>,
}

impl From<DeviceList> for identity::DeviceList {
    fn from(l: DeviceList) -> Self {
        Self {
            user_id: l.user_id,
            version: l.version,
            devices: l
                .devices
                .into_iter()
                .map(|d| identity::DeviceEntry {
                    device_id: d.device_id,
                    mls_signature_public_key: d.mls_signature_public_key,
                    added_at_unix: d.added_at_unix,
                })
                .collect(),
        }
    }
}

impl From<identity::DeviceList> for DeviceList {
    fn from(l: identity::DeviceList) -> Self {
        Self {
            user_id: l.user_id,
            version: l.version,
            devices: l
                .devices
                .into_iter()
                .map(|d| DeviceEntry {
                    device_id: d.device_id,
                    mls_signature_public_key: d.mls_signature_public_key,
                    added_at_unix: d.added_at_unix,
                })
                .collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AttachmentKey {
    pub key: Vec<u8>,
    pub nonce: Vec<u8>,
    pub sha256: Vec<u8>,
}

impl From<&attachments::AttachmentKey> for AttachmentKey {
    fn from(k: &attachments::AttachmentKey) -> Self {
        Self {
            key: k.key.to_vec(),
            nonce: k.nonce.to_vec(),
            sha256: k.sha256.to_vec(),
        }
    }
}

impl TryFrom<&AttachmentKey> for attachments::AttachmentKey {
    type Error = CryptoError;
    fn try_from(k: &AttachmentKey) -> Result<Self> {
        let bad = || CryptoError::InvalidInput("attachment key fields have wrong lengths".into());
        Ok(Self {
            key: k.key.as_slice().try_into().map_err(|_| bad())?,
            nonce: k.nonce.as_slice().try_into().map_err(|_| bad())?,
            sha256: k.sha256.as_slice().try_into().map_err(|_| bad())?,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct EncryptedAttachment {
    pub ciphertext: Vec<u8>,
    pub key: AttachmentKey,
}

#[derive(Clone, PartialEq, Eq, uniffi::Record)]
pub struct BackupContents {
    pub user_id: String,
    pub identity_secret_key: Vec<u8>,
    pub history: Vec<u8>,
}

/// Existing device's answer to a link request.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LinkApproval {
    /// Send to the new device through the server.
    pub response: Vec<u8>,
    /// Show to the person; must match the new device's code.
    pub code: String,
}

/// What the new device receives. Use it only after the person confirms the
/// codes match.
#[derive(Clone, PartialEq, Eq, uniffi::Record)]
pub struct LinkResult {
    pub user_id: String,
    pub identity_secret_key: Vec<u8>,
    pub backup_key: Vec<u8>,
    pub code: String,
}

// --- CryptoDevice ---------------------------------------------------------

/// One device's complete cryptographic state.
#[derive(uniffi::Object)]
pub struct CryptoDevice {
    inner: Mutex<device::Device>,
}

impl CryptoDevice {
    fn lock(&self) -> Result<MutexGuard<'_, device::Device>> {
        self.inner
            .lock()
            .map_err(|_| CryptoError::Storage("device lock poisoned".into()))
    }

    fn wrap(d: device::Device) -> Arc<Self> {
        Arc::new(Self {
            inner: Mutex::new(d),
        })
    }
}

#[uniffi::export]
impl CryptoDevice {
    /// A brand-new device with a fresh MLS signature key.
    #[uniffi::constructor]
    pub fn new(user_id: String, device_id: String) -> Result<Arc<Self>> {
        Ok(Self::wrap(device::Device::new(&user_id, &device_id)?))
    }

    /// Restores a device from `export_sealed_state` output.
    #[uniffi::constructor]
    pub fn from_sealed_state(sealed: Vec<u8>, state_key: Vec<u8>) -> Result<Arc<Self>> {
        let key = state::StateKey::from_bytes(&state_key)?;
        let plain = state::open_state(&sealed, &key)?;
        Ok(Self::wrap(device::Device::import_state(&plain)?))
    }

    /// The whole device state, sealed with a 32-byte platform key.
    pub fn export_sealed_state(&self, state_key: Vec<u8>) -> Result<Vec<u8>> {
        let key = state::StateKey::from_bytes(&state_key)?;
        let plain = self.lock()?.export_state()?;
        state::seal_state(&plain, &key)
    }

    pub fn user_id(&self) -> Result<String> {
        Ok(self.lock()?.user_id().to_owned())
    }

    pub fn device_id(&self) -> Result<String> {
        Ok(self.lock()?.device_id().to_owned())
    }

    /// MLS signature public key, for the signed device list.
    pub fn signature_public_key(&self) -> Result<Vec<u8>> {
        Ok(self.lock()?.signature_public_key())
    }

    /// One-time KeyPackages to upload (TLS-encoded MLS messages).
    pub fn generate_key_packages(&self, count: u32) -> Result<Vec<Vec<u8>>> {
        self.lock()?.generate_key_packages(count)
    }

    /// One last-resort KeyPackage: reusable for several Welcomes, handed
    /// out by the server only when the one-time packages have run out.
    pub fn generate_last_resort_key_package(&self) -> Result<Vec<u8>> {
        self.lock()?.generate_last_resort_key_package()
    }

    // Identity

    /// First device only: creates the identity key; returns its public key.
    pub fn generate_identity(&self) -> Result<Vec<u8>> {
        Ok(self.lock()?.generate_identity()?.to_vec())
    }

    /// Installs an identity key from linking or a backup; returns its
    /// public key.
    pub fn set_identity_secret(&self, secret: Vec<u8>) -> Result<Vec<u8>> {
        Ok(self.lock()?.set_identity_secret(&secret)?.to_vec())
    }

    pub fn identity_public_key(&self) -> Result<Option<Vec<u8>>> {
        Ok(self.lock()?.identity_public_key().map(|k| k.to_vec()))
    }

    /// Signs a device list with the identity key; returns the wire bytes.
    pub fn sign_device_list(&self, list: DeviceList) -> Result<Vec<u8>> {
        self.lock()?.sign_device_list(&list.into())?.to_bytes()
    }

    /// Seals a backup of this person's identity key and `history`.
    pub fn seal_backup(&self, backup_key: Vec<u8>, history: Vec<u8>) -> Result<Vec<u8>> {
        let d = self.lock()?;
        let identity = d.identity().ok_or(CryptoError::NoIdentityKey)?;
        backup::seal_backup(
            &backup::BackupKey::from_bytes(&backup_key)?,
            &backup::BackupPayload {
                user_id: d.user_id().to_owned(),
                identity_secret_key: identity.secret_bytes().to_vec(),
                history,
            },
        )
    }

    /// Existing device: approves a scanned link request, sending the
    /// identity key and `backup_key`.
    pub fn approve_link(&self, request: Vec<u8>, backup_key: Vec<u8>) -> Result<LinkApproval> {
        let d = self.lock()?;
        let identity = d.identity().ok_or(CryptoError::NoIdentityKey)?;
        let req = linking::LinkRequest::from_bytes(&request)?;
        let (response, code) = linking::approve_link(
            &req,
            &linking::LinkPayload {
                user_id: d.user_id().to_owned(),
                identity_secret_key: identity.secret_bytes().to_vec(),
                backup_key,
            },
        )?;
        Ok(LinkApproval {
            response: response.to_bytes()?,
            code,
        })
    }

    // Groups

    pub fn create_group(&self, group_id: Vec<u8>) -> Result<()> {
        self.lock()?.create_group(&group_id)
    }

    pub fn add_devices(
        &self,
        group_id: Vec<u8>,
        key_packages: Vec<Vec<u8>>,
    ) -> Result<CommitBundle> {
        Ok(self.lock()?.add_devices(&group_id, &key_packages)?.into())
    }

    pub fn remove_devices(
        &self,
        group_id: Vec<u8>,
        devices: Vec<MemberId>,
    ) -> Result<CommitBundle> {
        let devices: Vec<device::MemberId> = devices.into_iter().map(Into::into).collect();
        Ok(self.lock()?.remove_devices(&group_id, &devices)?.into())
    }

    /// Pending commit refreshing only this device's leaf (claims a new
    /// group at epoch 0). Merge or clear it like any other commit.
    pub fn self_update(&self, group_id: Vec<u8>) -> Result<CommitBundle> {
        Ok(self.lock()?.self_update(&group_id)?.into())
    }

    pub fn has_pending_commit(&self, group_id: Vec<u8>) -> Result<bool> {
        self.lock()?.has_pending_commit(&group_id)
    }

    /// After the server accepted our commit. Returns the new epoch.
    pub fn merge_pending_commit(&self, group_id: Vec<u8>) -> Result<u64> {
        self.lock()?.merge_pending_commit(&group_id)
    }

    /// After the server rejected our commit.
    pub fn clear_pending_commit(&self, group_id: Vec<u8>) -> Result<()> {
        self.lock()?.clear_pending_commit(&group_id)
    }

    pub fn join_group(&self, welcome: Vec<u8>) -> Result<JoinedGroup> {
        let j = self.lock()?.join_group(&welcome)?;
        Ok(JoinedGroup {
            group_id: j.group_id,
            epoch: j.epoch,
            added_by: j.added_by.into(),
            members: members(j.members),
        })
    }

    pub fn encrypt_message(&self, group_id: Vec<u8>, plaintext: Vec<u8>) -> Result<Vec<u8>> {
        self.lock()?.encrypt_message(&group_id, &plaintext)
    }

    pub fn process_message(&self, group_id: Vec<u8>, message: Vec<u8>) -> Result<ProcessedMessage> {
        Ok(self.lock()?.process_message(&group_id, &message)?.into())
    }

    pub fn group_epoch(&self, group_id: Vec<u8>) -> Result<u64> {
        self.lock()?.group_epoch(&group_id)
    }

    pub fn group_members(&self, group_id: Vec<u8>) -> Result<Vec<GroupMember>> {
        Ok(members(self.lock()?.group_members(&group_id)?))
    }

    pub fn is_group_active(&self, group_id: Vec<u8>) -> Result<bool> {
        self.lock()?.is_group_active(&group_id)
    }

    pub fn group_ids(&self) -> Result<Vec<Vec<u8>>> {
        Ok(self.lock()?.group_ids())
    }

    pub fn delete_group(&self, group_id: Vec<u8>) -> Result<()> {
        self.lock()?.delete_group(&group_id)
    }
}

// --- LinkRequester ----------------------------------------------------------

/// New device's side of linking.
#[derive(uniffi::Object)]
pub struct LinkRequester {
    secret: linking::LinkSecret,
}

#[uniffi::export]
impl LinkRequester {
    #[uniffi::constructor]
    pub fn new(device_id: String) -> Result<Arc<Self>> {
        Ok(Arc::new(Self {
            secret: linking::LinkSecret::new(&device_id)?,
        }))
    }

    /// Bytes to show as a QR code.
    pub fn request(&self) -> Result<Vec<u8>> {
        self.secret.request().to_bytes()
    }

    /// Decrypts the existing device's response and returns the code to
    /// compare.
    pub fn complete(&self, response: Vec<u8>) -> Result<LinkResult> {
        let resp = linking::LinkResponse::from_bytes(&response)?;
        let (payload, code) = self.secret.complete(&resp)?;
        Ok(LinkResult {
            user_id: payload.user_id.clone(),
            identity_secret_key: payload.identity_secret_key.clone(),
            backup_key: payload.backup_key.clone(),
            code,
        })
    }
}

// --- Free functions ---------------------------------------------------------

/// Verifies a signed device list. Pass the last accepted list for that
/// person as `previous` to reject rollbacks.
#[uniffi::export]
pub fn verify_device_list(
    signed_list: Vec<u8>,
    identity_public_key: Vec<u8>,
    previous: Option<DeviceList>,
) -> Result<DeviceList> {
    let prev: Option<identity::DeviceList> = previous.map(Into::into);
    Ok(identity::SignedDeviceList::from_bytes(&signed_list)?
        .verify(&identity_public_key, prev.as_ref())?
        .into())
}

/// A new 24-word recovery code.
#[uniffi::export]
pub fn generate_recovery_code() -> Result<String> {
    backup::generate_recovery_code()
}

/// The 32-byte backup key behind a recovery code.
#[uniffi::export]
pub fn backup_key_from_recovery_code(code: String) -> Result<Vec<u8>> {
    Ok(backup::backup_key_from_recovery_code(&code)?
        .as_bytes()
        .to_vec())
}

#[uniffi::export]
pub fn open_backup(backup_key: Vec<u8>, blob: Vec<u8>) -> Result<BackupContents> {
    let p = backup::open_backup(&backup::BackupKey::from_bytes(&backup_key)?, &blob)?;
    Ok(BackupContents {
        user_id: p.user_id.clone(),
        identity_secret_key: p.identity_secret_key.clone(),
        history: p.history.clone(),
    })
}

#[uniffi::export]
pub fn encrypt_attachment(plaintext: Vec<u8>) -> Result<EncryptedAttachment> {
    let (ciphertext, key) = attachments::encrypt_attachment(&plaintext)?;
    Ok(EncryptedAttachment {
        ciphertext,
        key: (&key).into(),
    })
}

#[uniffi::export]
pub fn decrypt_attachment(ciphertext: Vec<u8>, key: AttachmentKey) -> Result<Vec<u8>> {
    attachments::decrypt_attachment(&ciphertext, &(&key).try_into()?)
}

/// The 77-byte encoding of an attachment key, for embedding in posts.
#[uniffi::export]
pub fn attachment_key_to_bytes(key: AttachmentKey) -> Result<Vec<u8>> {
    let k: attachments::AttachmentKey = (&key).try_into()?;
    Ok(k.to_bytes())
}

#[uniffi::export]
pub fn attachment_key_from_bytes(bytes: Vec<u8>) -> Result<AttachmentKey> {
    Ok((&attachments::AttachmentKey::from_bytes(&bytes)?).into())
}

/// A random 32-byte key for sealing device state (for platforms that store
/// raw keys in their secure storage).
#[uniffi::export]
pub fn generate_state_key() -> Result<Vec<u8>> {
    Ok(state::StateKey::generate()?.as_bytes().to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn object_api_roundtrip() {
        let alice = CryptoDevice::new("alice".into(), "phone".into()).unwrap();
        let bob = CryptoDevice::new("bob".into(), "phone".into()).unwrap();
        let gid = b"fam".to_vec();
        alice.create_group(gid.clone()).unwrap();
        let kps = bob.generate_key_packages(2).unwrap();
        let bundle = alice
            .add_devices(gid.clone(), vec![kps[0].clone()])
            .unwrap();
        assert_eq!(alice.merge_pending_commit(gid.clone()).unwrap(), 1);
        let joined = bob.join_group(bundle.welcome.unwrap()).unwrap();
        assert_eq!(joined.added_by.user_id, "alice");
        let ct = alice.encrypt_message(gid.clone(), b"hi".to_vec()).unwrap();
        match bob.process_message(gid.clone(), ct).unwrap() {
            ProcessedMessage::Application {
                plaintext, sender, ..
            } => {
                assert_eq!(plaintext, b"hi");
                assert_eq!(sender.device_id, "phone");
            }
            other => panic!("{other:?}"),
        }

        // State survives sealing.
        let key = generate_state_key().unwrap();
        let sealed = bob.export_sealed_state(key.clone()).unwrap();
        let bob2 = CryptoDevice::from_sealed_state(sealed, key).unwrap();
        assert_eq!(bob2.group_epoch(gid.clone()).unwrap(), 1);
        assert_eq!(bob2.group_members(gid.clone()).unwrap().len(), 2);
        assert!(CryptoDevice::from_sealed_state(vec![1, 2, 3], vec![0; 32]).is_err());

        let removal = alice
            .remove_devices(
                gid.clone(),
                vec![MemberId {
                    user_id: "bob".into(),
                    device_id: "phone".into(),
                }],
            )
            .unwrap();
        alice.merge_pending_commit(gid.clone()).unwrap();
        match bob2.process_message(gid.clone(), removal.commit).unwrap() {
            ProcessedMessage::CommitApplied { self_removed, .. } => assert!(self_removed),
            other => panic!("{other:?}"),
        }
        assert!(!bob2.is_group_active(gid.clone()).unwrap());
    }

    #[test]
    fn self_update_and_last_resort() {
        let alice = CryptoDevice::new("alice".into(), "phone".into()).unwrap();
        let bob = CryptoDevice::new("bob".into(), "phone".into()).unwrap();
        let lr = bob.generate_last_resort_key_package().unwrap();
        for gid in [b"one".to_vec(), b"two".to_vec()] {
            alice.create_group(gid.clone()).unwrap();
            let claim = alice.self_update(gid.clone()).unwrap();
            assert_eq!((claim.epoch, claim.new_epoch), (0, 1));
            assert!(claim.welcome.is_none());
            assert!(alice.has_pending_commit(gid.clone()).unwrap());
            assert_eq!(alice.merge_pending_commit(gid.clone()).unwrap(), 1);
            let add = alice.add_devices(gid.clone(), vec![lr.clone()]).unwrap();
            alice.merge_pending_commit(gid.clone()).unwrap();
            let joined = bob.join_group(add.welcome.unwrap()).unwrap();
            assert_eq!(joined.group_id, gid);
            assert_eq!(joined.epoch, 2);
        }
        assert_eq!(bob.group_ids().unwrap().len(), 2);
    }

    #[test]
    fn identity_backup_and_linking() {
        let phone = CryptoDevice::new("alice".into(), "phone".into()).unwrap();
        assert_eq!(
            phone.seal_backup(vec![0; 32], vec![]).unwrap_err(),
            CryptoError::NoIdentityKey
        );
        let pk = phone.generate_identity().unwrap();
        let list = DeviceList {
            user_id: "alice".into(),
            version: 1,
            devices: vec![DeviceEntry {
                device_id: "phone".into(),
                mls_signature_public_key: phone.signature_public_key().unwrap(),
                added_at_unix: 0,
            }],
        };
        let signed = phone.sign_device_list(list.clone()).unwrap();
        assert_eq!(
            verify_device_list(signed.clone(), pk.clone(), None).unwrap(),
            list
        );
        assert!(verify_device_list(signed, pk.clone(), Some(list)).is_err());

        let code = generate_recovery_code().unwrap();
        let bk = backup_key_from_recovery_code(code).unwrap();
        let blob = phone.seal_backup(bk.clone(), b"history".to_vec()).unwrap();
        let contents = open_backup(bk.clone(), blob).unwrap();
        assert_eq!(contents.history, b"history");

        let tablet = CryptoDevice::new("alice".into(), "tablet".into()).unwrap();
        let requester = LinkRequester::new("tablet".into()).unwrap();
        let approval = phone
            .approve_link(requester.request().unwrap(), bk.clone())
            .unwrap();
        let result = requester.complete(approval.response).unwrap();
        assert_eq!(result.code, approval.code);
        assert_eq!(result.backup_key, bk);
        assert_eq!(
            tablet
                .set_identity_secret(result.identity_secret_key)
                .unwrap(),
            pk
        );
    }

    #[test]
    fn attachments() {
        let enc = encrypt_attachment(b"photo".to_vec()).unwrap();
        let bytes = attachment_key_to_bytes(enc.key.clone()).unwrap();
        let key = attachment_key_from_bytes(bytes).unwrap();
        assert_eq!(
            decrypt_attachment(enc.ciphertext.clone(), key).unwrap(),
            b"photo"
        );
        let mut bad = enc.key.clone();
        bad.nonce.pop();
        assert!(decrypt_attachment(enc.ciphertext, bad).is_err());
    }
}
