//! Per-person identity key (Ed25519) and the signed device list.
//!
//! A person's identity key signs the list of their devices. Other devices
//! trust an MLS member only if its (device id, MLS signature key) appears in
//! the owner's device list signed by the owner's identity key, so the server
//! cannot add a device of its own.
//!
//! Signed bytes: `"breuer device list v1" || 0x00 || postcard(DeviceList)`.
//! The postcard encoding of the list is carried verbatim inside
//! [`SignedDeviceList`], so verification never depends on re-encoding.

use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::error::{CryptoError, Result};
use crate::random::random_array;

/// Domain-separation prefix for device-list signatures.
const DEVICE_LIST_CONTEXT: &[u8] = b"breuer device list v1\x00";
/// Version tag of the [`SignedDeviceList`] wire encoding.
const SIGNED_LIST_VERSION: u8 = 1;

/// A person's long-term Ed25519 identity key.
pub struct IdentityKey {
    signing: SigningKey,
}

impl std::fmt::Debug for IdentityKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("IdentityKey")
            .field("public", &self.public_key())
            .finish_non_exhaustive()
    }
}

impl IdentityKey {
    /// Generates a fresh identity key from OS randomness.
    pub fn generate() -> Result<Self> {
        let secret = Zeroizing::new(random_array::<32>()?);
        Ok(Self {
            signing: SigningKey::from_bytes(&secret),
        })
    }

    /// Restores an identity key from its 32-byte secret (Ed25519 seed).
    pub fn from_secret_bytes(secret: &[u8]) -> Result<Self> {
        let secret: Zeroizing<[u8; 32]> =
            Zeroizing::new(secret.try_into().map_err(|_| {
                CryptoError::InvalidInput("identity secret must be 32 bytes".into())
            })?);
        Ok(Self {
            signing: SigningKey::from_bytes(&secret),
        })
    }

    /// The 32-byte secret (Ed25519 seed). Handle with care.
    pub fn secret_bytes(&self) -> Zeroizing<[u8; 32]> {
        Zeroizing::new(self.signing.to_bytes())
    }

    /// The 32-byte Ed25519 public key.
    pub fn public_key(&self) -> [u8; 32] {
        self.signing.verifying_key().to_bytes()
    }

    /// Signs a device list.
    pub fn sign(&self, list: &DeviceList) -> Result<SignedDeviceList> {
        list.validate()?;
        let content =
            postcard::to_stdvec(list).map_err(|e| CryptoError::Encoding(e.to_string()))?;
        let signature = self.signing.sign(&signed_bytes(&content));
        Ok(SignedDeviceList {
            content,
            signature: signature.to_bytes().to_vec(),
        })
    }
}

impl Clone for IdentityKey {
    fn clone(&self) -> Self {
        Self {
            signing: SigningKey::from_bytes(&self.signing.to_bytes()),
        }
    }
}

fn signed_bytes(content: &[u8]) -> Vec<u8> {
    let mut msg = Vec::with_capacity(DEVICE_LIST_CONTEXT.len() + content.len());
    msg.extend_from_slice(DEVICE_LIST_CONTEXT);
    msg.extend_from_slice(content);
    msg
}

/// One device of a person.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceEntry {
    /// The device id (also encoded in the device's MLS credential).
    pub device_id: String,
    /// The device's MLS signature public key (Ed25519, 32 bytes).
    pub mls_signature_public_key: Vec<u8>,
    /// When the device was added, Unix seconds (informational).
    pub added_at_unix: u64,
}

/// The list of a person's devices. `version` must strictly increase with
/// every change so that an old list cannot be replayed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DeviceList {
    pub user_id: String,
    pub version: u64,
    pub devices: Vec<DeviceEntry>,
}

impl DeviceList {
    fn validate(&self) -> Result<()> {
        if self.user_id.is_empty() {
            return Err(CryptoError::InvalidInput("user_id is empty".into()));
        }
        let mut seen = std::collections::BTreeSet::new();
        for d in &self.devices {
            if d.device_id.is_empty() {
                return Err(CryptoError::InvalidInput("device_id is empty".into()));
            }
            if !seen.insert(d.device_id.as_str()) {
                return Err(CryptoError::InvalidInput(format!(
                    "duplicate device_id {}",
                    d.device_id
                )));
            }
        }
        Ok(())
    }

    /// The entry for `device_id`, if listed.
    pub fn device(&self, device_id: &str) -> Option<&DeviceEntry> {
        self.devices.iter().find(|d| d.device_id == device_id)
    }

    /// True when `device_id` is listed with exactly this MLS signature key.
    /// Use it to check a group member against its owner's verified list.
    pub fn authorizes(&self, device_id: &str, mls_signature_public_key: &[u8]) -> bool {
        self.device(device_id)
            .is_some_and(|d| d.mls_signature_public_key == mls_signature_public_key)
    }
}

/// A device list with its identity-key signature, as stored on the server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SignedDeviceList {
    /// postcard encoding of the [`DeviceList`], exactly as signed.
    content: Vec<u8>,
    /// Ed25519 signature (64 bytes).
    signature: Vec<u8>,
}

impl SignedDeviceList {
    /// Wire encoding: `0x01 || postcard(SignedDeviceList)`.
    pub fn to_bytes(&self) -> Result<Vec<u8>> {
        let mut out = vec![SIGNED_LIST_VERSION];
        out.extend(postcard::to_stdvec(self).map_err(|e| CryptoError::Encoding(e.to_string()))?);
        Ok(out)
    }

    /// Parses the wire encoding. Does not verify; call [`Self::verify`].
    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        match bytes.split_first() {
            Some((&SIGNED_LIST_VERSION, rest)) => Ok(postcard::from_bytes(rest)?),
            Some(_) => Err(CryptoError::UnsupportedVersion),
            None => Err(CryptoError::Decoding("empty device list".into())),
        }
    }

    /// Verifies the signature with the owner's identity public key and,
    /// when `previous` (the last list this device accepted for that person)
    /// is given, rejects a different user id or a version that is not
    /// strictly newer. Returns the verified list.
    pub fn verify(
        &self,
        identity_public_key: &[u8],
        previous: Option<&DeviceList>,
    ) -> Result<DeviceList> {
        let pk: [u8; 32] = identity_public_key.try_into().map_err(|_| {
            CryptoError::InvalidInput("identity public key must be 32 bytes".into())
        })?;
        let vk = VerifyingKey::from_bytes(&pk).map_err(|_| CryptoError::InvalidSignature)?;
        let sig =
            Signature::from_slice(&self.signature).map_err(|_| CryptoError::InvalidSignature)?;
        vk.verify_strict(&signed_bytes(&self.content), &sig)
            .map_err(|_| CryptoError::InvalidSignature)?;
        let list: DeviceList = postcard::from_bytes(&self.content)?;
        list.validate()?;
        if let Some(prev) = previous {
            if prev.user_id != list.user_id {
                return Err(CryptoError::DeviceListRollback(
                    "device list is for a different user".into(),
                ));
            }
            if list.version <= prev.version {
                return Err(CryptoError::DeviceListRollback(format!(
                    "version {} is not newer than {}",
                    list.version, prev.version
                )));
            }
        }
        Ok(list)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(version: u64) -> DeviceList {
        DeviceList {
            user_id: "alice".into(),
            version,
            devices: vec![
                DeviceEntry {
                    device_id: "phone".into(),
                    mls_signature_public_key: vec![1; 32],
                    added_at_unix: 1_700_000_000,
                },
                DeviceEntry {
                    device_id: "tablet".into(),
                    mls_signature_public_key: vec![2; 32],
                    added_at_unix: 1_700_000_100,
                },
            ],
        }
    }

    #[test]
    fn sign_and_verify() {
        let id = IdentityKey::generate().unwrap();
        let signed = id.sign(&sample(1)).unwrap();
        let bytes = signed.to_bytes().unwrap();
        let parsed = SignedDeviceList::from_bytes(&bytes).unwrap();
        let list = parsed.verify(&id.public_key(), None).unwrap();
        assert_eq!(list, sample(1));
        assert!(list.authorizes("phone", &[1; 32]));
        assert!(!list.authorizes("phone", &[2; 32]));
        assert!(!list.authorizes("laptop", &[1; 32]));
    }

    #[test]
    fn wrong_key_rejected() {
        let id = IdentityKey::generate().unwrap();
        let other = IdentityKey::generate().unwrap();
        let signed = id.sign(&sample(1)).unwrap();
        assert_eq!(
            signed.verify(&other.public_key(), None),
            Err(CryptoError::InvalidSignature)
        );
        assert!(signed.verify(&[0u8; 5], None).is_err());
    }

    #[test]
    fn tampering_rejected() {
        let id = IdentityKey::generate().unwrap();
        let signed = id.sign(&sample(1)).unwrap();
        let bytes = signed.to_bytes().unwrap();
        // Flip every byte after the version tag in turn.
        for i in 1..bytes.len() {
            let mut t = bytes.clone();
            t[i] ^= 0x01;
            if let Ok(parsed) = SignedDeviceList::from_bytes(&t) {
                assert!(parsed.verify(&id.public_key(), None).is_err(), "byte {i}");
            }
        }
        // Swapping in different content with the old signature fails.
        let mut forged = signed.clone();
        forged.content = postcard::to_stdvec(&sample(2)).unwrap();
        assert_eq!(
            forged.verify(&id.public_key(), None),
            Err(CryptoError::InvalidSignature)
        );
    }

    #[test]
    fn rollback_rejected() {
        let id = IdentityKey::generate().unwrap();
        let v1 = id.sign(&sample(1)).unwrap();
        let v2 = id.sign(&sample(2)).unwrap();
        let known = v2.verify(&id.public_key(), None).unwrap();
        assert!(matches!(
            v1.verify(&id.public_key(), Some(&known)),
            Err(CryptoError::DeviceListRollback(_))
        ));
        assert!(matches!(
            v2.verify(&id.public_key(), Some(&known)),
            Err(CryptoError::DeviceListRollback(_))
        ));
        let v3 = id.sign(&sample(3)).unwrap();
        assert_eq!(
            v3.verify(&id.public_key(), Some(&known)).unwrap().version,
            3
        );
    }

    #[test]
    fn other_user_rejected() {
        let id = IdentityKey::generate().unwrap();
        let mut bob = sample(5);
        bob.user_id = "bob".into();
        let signed = id.sign(&bob).unwrap();
        assert!(matches!(
            signed.verify(&id.public_key(), Some(&sample(1))),
            Err(CryptoError::DeviceListRollback(_))
        ));
    }

    #[test]
    fn invalid_lists_not_signed() {
        let id = IdentityKey::generate().unwrap();
        let mut dup = sample(1);
        dup.devices[1].device_id = "phone".into();
        assert!(id.sign(&dup).is_err());
        let mut empty_user = sample(1);
        empty_user.user_id.clear();
        assert!(id.sign(&empty_user).is_err());
    }

    #[test]
    fn secret_roundtrip() {
        let id = IdentityKey::generate().unwrap();
        let restored = IdentityKey::from_secret_bytes(id.secret_bytes().as_slice()).unwrap();
        assert_eq!(id.public_key(), restored.public_key());
        assert!(IdentityKey::from_secret_bytes(&[1, 2, 3]).is_err());
    }

    #[test]
    fn unknown_version_rejected() {
        assert_eq!(
            SignedDeviceList::from_bytes(&[9, 0, 0]),
            Err(CryptoError::UnsupportedVersion)
        );
        assert!(SignedDeviceList::from_bytes(&[]).is_err());
    }
}
