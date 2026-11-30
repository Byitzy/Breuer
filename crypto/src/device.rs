//! A device: its OpenMLS provider (crypto + in-memory storage), its MLS
//! signature key pair and credential, and (optionally) its owner's identity
//! key.
//!
//! # Credential identity format
//!
//! Each device uses an MLS `BasicCredential` whose identity bytes are
//!
//! ```text
//! 0x01 (format version)
//! || u16 big-endian length of user_id   || user_id   (UTF-8)
//! || u16 big-endian length of device_id || device_id (UTF-8)
//! ```
//!
//! Both ids must be non-empty and at most 255 bytes. Decoding rejects any
//! other version, invalid UTF-8 and trailing bytes.

use std::collections::BTreeSet;

use openmls::prelude::*;
use openmls_basic_credential::SignatureKeyPair;
use openmls_memory_storage::MemoryStorage;
use openmls_rust_crypto::RustCrypto;
use openmls_traits::OpenMlsProvider;
use openmls_traits::types::SignatureScheme;

use crate::error::{CryptoError, Result};
use crate::identity::{DeviceList, IdentityKey, SignedDeviceList};

/// The only ciphersuite the app uses.
pub const CIPHERSUITE: Ciphersuite = Ciphersuite::MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519;

const IDENTITY_FORMAT_VERSION: u8 = 1;
const MAX_ID_LEN: usize = 255;
/// Upper bound on key packages generated per call.
pub const MAX_KEY_PACKAGES_PER_CALL: u32 = 500;

/// A (user, device) pair, as carried in MLS credentials.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct MemberId {
    pub user_id: String,
    pub device_id: String,
}

impl std::fmt::Display for MemberId {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}/{}", self.user_id, self.device_id)
    }
}

fn check_id(name: &str, value: &str) -> Result<()> {
    if value.is_empty() {
        return Err(CryptoError::InvalidInput(format!("{name} is empty")));
    }
    if value.len() > MAX_ID_LEN {
        return Err(CryptoError::InvalidInput(format!(
            "{name} is longer than {MAX_ID_LEN} bytes"
        )));
    }
    Ok(())
}

/// Encodes (user_id, device_id) into BasicCredential identity bytes.
pub fn encode_credential_identity(user_id: &str, device_id: &str) -> Result<Vec<u8>> {
    check_id("user_id", user_id)?;
    check_id("device_id", device_id)?;
    let mut out = Vec::with_capacity(5 + user_id.len() + device_id.len());
    out.push(IDENTITY_FORMAT_VERSION);
    for part in [user_id, device_id] {
        out.extend_from_slice(&(part.len() as u16).to_be_bytes());
        out.extend_from_slice(part.as_bytes());
    }
    Ok(out)
}

/// Decodes BasicCredential identity bytes into (user_id, device_id).
pub fn decode_credential_identity(bytes: &[u8]) -> Result<MemberId> {
    let bad = |m: &str| CryptoError::Decoding(format!("credential identity: {m}"));
    let (&version, mut rest) = bytes.split_first().ok_or_else(|| bad("empty"))?;
    if version != IDENTITY_FORMAT_VERSION {
        return Err(CryptoError::UnsupportedVersion);
    }
    let mut parts = Vec::with_capacity(2);
    for _ in 0..2 {
        if rest.len() < 2 {
            return Err(bad("truncated length"));
        }
        let len = u16::from_be_bytes([rest[0], rest[1]]) as usize;
        rest = &rest[2..];
        if rest.len() < len {
            return Err(bad("truncated value"));
        }
        let s = std::str::from_utf8(&rest[..len]).map_err(|_| bad("not UTF-8"))?;
        parts.push(s.to_owned());
        rest = &rest[len..];
    }
    if !rest.is_empty() {
        return Err(bad("trailing bytes"));
    }
    let device_id = parts.pop().unwrap_or_default();
    let user_id = parts.pop().unwrap_or_default();
    check_id("user_id", &user_id)?;
    check_id("device_id", &device_id)?;
    Ok(MemberId { user_id, device_id })
}

/// Extracts the (user, device) from an MLS credential.
pub(crate) fn member_id_from_credential(credential: &Credential) -> Result<MemberId> {
    let basic = BasicCredential::try_from(credential.clone())
        .map_err(|_| CryptoError::Decoding("not a basic credential".into()))?;
    decode_credential_identity(basic.identity())
}

/// OpenMLS provider: RustCrypto for cryptography and randomness, plus an
/// in-memory key-value store that can be exported and re-imported.
#[derive(Default, Debug)]
pub(crate) struct Provider {
    crypto: RustCrypto,
    storage: MemoryStorage,
}

impl Provider {
    pub(crate) fn with_storage(storage: MemoryStorage) -> Self {
        Self {
            crypto: RustCrypto::default(),
            storage,
        }
    }
}

impl OpenMlsProvider for Provider {
    type CryptoProvider = RustCrypto;
    type RandProvider = RustCrypto;
    type StorageProvider = MemoryStorage;

    fn storage(&self) -> &Self::StorageProvider {
        &self.storage
    }

    fn crypto(&self) -> &Self::CryptoProvider {
        &self.crypto
    }

    fn rand(&self) -> &Self::RandProvider {
        &self.crypto
    }
}

/// One device's complete cryptographic state.
#[derive(Debug)]
pub struct Device {
    pub(crate) provider: Provider,
    pub(crate) member: MemberId,
    pub(crate) signer: SignatureKeyPair,
    pub(crate) identity: Option<IdentityKey>,
    /// Ids of the MLS groups this device has created or joined.
    pub(crate) groups: BTreeSet<Vec<u8>>,
}

impl Device {
    /// Creates a new device with a fresh MLS signature key pair (Ed25519).
    pub fn new(user_id: &str, device_id: &str) -> Result<Self> {
        check_id("user_id", user_id)?;
        check_id("device_id", device_id)?;
        let provider = Provider::default();
        let signer = SignatureKeyPair::new(SignatureScheme::ED25519).map_err(CryptoError::mls)?;
        signer
            .store(provider.storage())
            .map_err(|e| CryptoError::Storage(format!("{e:?}")))?;
        Ok(Self {
            provider,
            member: MemberId {
                user_id: user_id.to_owned(),
                device_id: device_id.to_owned(),
            },
            signer,
            identity: None,
            groups: BTreeSet::new(),
        })
    }

    pub fn user_id(&self) -> &str {
        &self.member.user_id
    }

    pub fn device_id(&self) -> &str {
        &self.member.device_id
    }

    pub fn member_id(&self) -> &MemberId {
        &self.member
    }

    /// The MLS signature public key (Ed25519, 32 bytes). This is the value
    /// that goes into the owner's signed device list.
    pub fn signature_public_key(&self) -> Vec<u8> {
        self.signer.to_public_vec()
    }

    pub(crate) fn credential_with_key(&self) -> Result<CredentialWithKey> {
        let identity = encode_credential_identity(&self.member.user_id, &self.member.device_id)?;
        Ok(CredentialWithKey {
            credential: BasicCredential::new(identity).into(),
            signature_key: self.signer.public().into(),
        })
    }

    /// Generates `count` fresh one-time KeyPackages for upload. Each one is
    /// an MLS message (`MLSMessage` with a `KeyPackage` body) in TLS encoding.
    /// Their private keys stay in this device's storage until used.
    pub fn generate_key_packages(&self, count: u32) -> Result<Vec<Vec<u8>>> {
        if count == 0 || count > MAX_KEY_PACKAGES_PER_CALL {
            return Err(CryptoError::InvalidInput(format!(
                "count must be between 1 and {MAX_KEY_PACKAGES_PER_CALL}"
            )));
        }
        let cwk = self.credential_with_key()?;
        (0..count)
            .map(|_| {
                let bundle = KeyPackage::builder()
                    .build(CIPHERSUITE, &self.provider, &self.signer, cwk.clone())
                    .map_err(CryptoError::mls)?;
                MlsMessageOut::from(bundle.key_package().clone())
                    .to_bytes()
                    .map_err(|e| CryptoError::Encoding(format!("{e:?}")))
            })
            .collect()
    }

    /// Generates one *last-resort* KeyPackage (RFC 9420, section 17.3 /
    /// OpenMLS `KeyPackageBuilder::mark_as_last_resort`). It carries the
    /// `last_resort` KeyPackage extension (listed in the leaf's
    /// capabilities, as validation requires), and OpenMLS keeps its private
    /// keys after a Welcome uses it, so the same package can be used for any
    /// number of Welcomes. The server hands it out only when the device's
    /// one-time packages have run out. Because its keys are reused, a device
    /// that joined with it should refresh its leaf soon
    /// ([`Device::self_update`]) and upload a new last-resort package.
    pub fn generate_last_resort_key_package(&self) -> Result<Vec<u8>> {
        let capabilities = Capabilities::builder()
            .extensions(vec![ExtensionType::LastResort])
            .build();
        let bundle = KeyPackage::builder()
            .leaf_node_capabilities(capabilities)
            .mark_as_last_resort()
            .build(
                CIPHERSUITE,
                &self.provider,
                &self.signer,
                self.credential_with_key()?,
            )
            .map_err(CryptoError::mls)?;
        MlsMessageOut::from(bundle.key_package().clone())
            .to_bytes()
            .map_err(|e| CryptoError::Encoding(format!("{e:?}")))
    }

    // --- Identity key ---------------------------------------------------

    /// Generates a new identity key for this person (first device only).
    /// Fails if the device already has one.
    pub fn generate_identity(&mut self) -> Result<[u8; 32]> {
        if self.identity.is_some() {
            return Err(CryptoError::InvalidInput(
                "device already has an identity key".into(),
            ));
        }
        let id = IdentityKey::generate()?;
        let pk = id.public_key();
        self.identity = Some(id);
        Ok(pk)
    }

    /// Installs an identity key received through linking or a backup.
    pub fn set_identity_secret(&mut self, secret: &[u8]) -> Result<[u8; 32]> {
        let id = IdentityKey::from_secret_bytes(secret)?;
        let pk = id.public_key();
        self.identity = Some(id);
        Ok(pk)
    }

    pub fn identity(&self) -> Option<&IdentityKey> {
        self.identity.as_ref()
    }

    pub fn identity_public_key(&self) -> Option<[u8; 32]> {
        self.identity.as_ref().map(IdentityKey::public_key)
    }

    /// Signs a device list with this person's identity key.
    pub fn sign_device_list(&self, list: &DeviceList) -> Result<SignedDeviceList> {
        if list.user_id != self.member.user_id {
            return Err(CryptoError::InvalidInput(
                "device list is for another user".into(),
            ));
        }
        self.identity
            .as_ref()
            .ok_or(CryptoError::NoIdentityKey)?
            .sign(list)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identity_encoding_roundtrip() {
        let bytes = encode_credential_identity("user-1", "phone").unwrap();
        assert_eq!(bytes[0], 1);
        assert_eq!(&bytes[1..3], &[0, 6]);
        let id = decode_credential_identity(&bytes).unwrap();
        assert_eq!(id.user_id, "user-1");
        assert_eq!(id.device_id, "phone");
    }

    #[test]
    fn identity_encoding_is_unambiguous() {
        let a = encode_credential_identity("ab", "c").unwrap();
        let b = encode_credential_identity("a", "bc").unwrap();
        assert_ne!(a, b);
    }

    #[test]
    fn identity_decoding_rejects_bad_input() {
        let good = encode_credential_identity("u", "d").unwrap();
        let mut trailing = good.clone();
        trailing.push(0);
        assert!(decode_credential_identity(&trailing).is_err());
        assert!(decode_credential_identity(&good[..good.len() - 1]).is_err());
        let mut wrong_version = good.clone();
        wrong_version[0] = 2;
        assert_eq!(
            decode_credential_identity(&wrong_version),
            Err(CryptoError::UnsupportedVersion)
        );
        assert!(decode_credential_identity(&[]).is_err());
        assert!(decode_credential_identity(&[1, 0, 1, 0xff, 0, 1, b'd']).is_err());
        assert!(decode_credential_identity(&[1, 0, 0, 0, 1, b'd']).is_err());
    }

    #[test]
    fn ids_validated() {
        assert!(Device::new("", "d").is_err());
        assert!(Device::new("u", "").is_err());
        assert!(Device::new(&"x".repeat(256), "d").is_err());
        assert!(encode_credential_identity(&"x".repeat(255), "d").is_ok());
    }

    #[test]
    fn key_packages_are_valid_and_distinct() {
        let device = Device::new("alice", "phone").unwrap();
        let kps = device.generate_key_packages(3).unwrap();
        assert_eq!(kps.len(), 3);
        assert_ne!(kps[0], kps[1]);
        let provider = Provider::default();
        for kp in &kps {
            let parsed = crate::groups::parse_key_package(&provider, kp).unwrap();
            let who = member_id_from_credential(parsed.leaf_node().credential()).unwrap();
            assert_eq!(who.user_id, "alice");
            assert_eq!(who.device_id, "phone");
            assert_eq!(
                parsed.leaf_node().signature_key().as_slice(),
                device.signature_public_key()
            );
        }
        assert!(device.generate_key_packages(0).is_err());
        assert!(
            device
                .generate_key_packages(MAX_KEY_PACKAGES_PER_CALL + 1)
                .is_err()
        );
    }

    #[test]
    fn last_resort_key_package_is_marked() {
        let device = Device::new("alice", "phone").unwrap();
        let provider = Provider::default();
        let lr = device.generate_last_resort_key_package().unwrap();
        let parsed = crate::groups::parse_key_package(&provider, &lr).unwrap();
        assert!(parsed.last_resort());
        assert!(
            parsed
                .leaf_node()
                .capabilities()
                .extensions()
                .contains(&ExtensionType::LastResort)
        );
        let one_time = device.generate_key_packages(1).unwrap();
        let parsed = crate::groups::parse_key_package(&provider, &one_time[0]).unwrap();
        assert!(!parsed.last_resort());
    }

    #[test]
    fn identity_management() {
        let mut device = Device::new("alice", "phone").unwrap();
        let list = DeviceList {
            user_id: "alice".into(),
            version: 1,
            devices: vec![],
        };
        assert_eq!(
            device.sign_device_list(&list).unwrap_err(),
            CryptoError::NoIdentityKey
        );
        let pk = device.generate_identity().unwrap();
        assert!(device.generate_identity().is_err());
        let signed = device.sign_device_list(&list).unwrap();
        assert!(signed.verify(&pk, None).is_ok());
        let other = DeviceList {
            user_id: "bob".into(),
            ..list
        };
        assert!(device.sign_device_list(&other).is_err());

        let mut second = Device::new("alice", "tablet").unwrap();
        let secret = device.identity().unwrap().secret_bytes();
        assert_eq!(second.set_identity_secret(secret.as_slice()).unwrap(), pk);
    }
}
