//! Exporting and re-importing a device's whole state, and sealing it at rest.
//!
//! Export format: `0x01 || postcard(StateV1)` where `StateV1` holds the
//! user and device ids, the MLS signature public key, the identity secret
//! key (if present), the list of group ids and every key-value entry of the
//! OpenMLS storage (sorted by key, so the encoding is deterministic). The
//! MLS signature private key lives in that storage.
//!
//! The export contains secret keys. Apps keep it only sealed:
//! [`seal_state`] / [`open_state`] use the crate's AES-256-GCM envelope
//! (magic `BRST`, version 1, random 96-bit nonce) under a 32-byte key held
//! by the platform (iOS Keychain, Android Keystore, WebCrypto).

use std::collections::{BTreeSet, HashMap};
use std::sync::RwLock;

use openmls_basic_credential::SignatureKeyPair;
use openmls_memory_storage::MemoryStorage;
use openmls_traits::OpenMlsProvider;
use openmls_traits::types::SignatureScheme;
use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::device::{Device, MemberId, Provider};
use crate::envelope::{self, MAGIC_STATE};
use crate::error::{CryptoError, Result};
use crate::identity::IdentityKey;

const STATE_VERSION: u8 = 1;

#[derive(Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
struct StateV1 {
    user_id: String,
    device_id: String,
    signature_public_key: Vec<u8>,
    identity_secret_key: Option<Vec<u8>>,
    groups: Vec<Vec<u8>>,
    storage: Vec<(Vec<u8>, Vec<u8>)>,
}

/// A 32-byte key that seals device state at rest.
#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct StateKey([u8; 32]);

impl std::fmt::Debug for StateKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("StateKey(..)")
    }
}

impl StateKey {
    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        Ok(Self(bytes.try_into().map_err(|_| {
            CryptoError::InvalidInput("state key must be 32 bytes".into())
        })?))
    }

    /// A fresh random key (for platforms that store a raw key).
    pub fn generate() -> Result<Self> {
        Ok(Self(crate::random::random_array()?))
    }

    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

/// Encrypts exported state for storage at rest.
pub fn seal_state(state: &[u8], key: &StateKey) -> Result<Vec<u8>> {
    envelope::seal(&key.0, MAGIC_STATE, state)
}

/// Decrypts state sealed with [`seal_state`].
pub fn open_state(blob: &[u8], key: &StateKey) -> Result<Zeroizing<Vec<u8>>> {
    Ok(Zeroizing::new(envelope::open(&key.0, MAGIC_STATE, blob)?))
}

impl Device {
    /// Exports the complete device state. Contains secrets; seal it with
    /// [`seal_state`] before writing it anywhere.
    pub fn export_state(&self) -> Result<Zeroizing<Vec<u8>>> {
        let mut storage: Vec<(Vec<u8>, Vec<u8>)> = {
            let values = self
                .provider
                .storage()
                .values
                .read()
                .map_err(|_| CryptoError::Storage("storage lock poisoned".into()))?;
            values.iter().map(|(k, v)| (k.clone(), v.clone())).collect()
        };
        storage.sort();
        let state = StateV1 {
            user_id: self.member.user_id.clone(),
            device_id: self.member.device_id.clone(),
            signature_public_key: self.signer.to_public_vec(),
            identity_secret_key: self.identity.as_ref().map(|i| i.secret_bytes().to_vec()),
            groups: self.groups.iter().cloned().collect(),
            storage,
        };
        let mut out = Zeroizing::new(vec![STATE_VERSION]);
        out.extend(postcard::to_stdvec(&state).map_err(|e| CryptoError::Encoding(e.to_string()))?);
        Ok(out)
    }

    /// Restores a device from [`Device::export_state`] output.
    pub fn import_state(bytes: &[u8]) -> Result<Self> {
        let rest = match bytes.split_first() {
            Some((&STATE_VERSION, rest)) => rest,
            Some(_) => return Err(CryptoError::UnsupportedVersion),
            None => return Err(CryptoError::Decoding("empty state".into())),
        };
        let mut state: StateV1 = postcard::from_bytes(rest)?;
        let map: HashMap<Vec<u8>, Vec<u8>> =
            std::mem::take(&mut state.storage).into_iter().collect();
        let provider = Provider::with_storage(MemoryStorage {
            values: RwLock::new(map),
        });
        let signer = SignatureKeyPair::read(
            provider.storage(),
            &state.signature_public_key,
            SignatureScheme::ED25519,
        )
        .ok_or_else(|| CryptoError::Decoding("signature key missing from state".into()))?;
        let identity = state
            .identity_secret_key
            .as_deref()
            .map(IdentityKey::from_secret_bytes)
            .transpose()?;
        // Validates the ids.
        crate::device::encode_credential_identity(&state.user_id, &state.device_id)?;
        Ok(Device {
            provider,
            member: MemberId {
                user_id: state.user_id.clone(),
                device_id: state.device_id.clone(),
            },
            signer,
            identity,
            groups: state.groups.iter().cloned().collect::<BTreeSet<_>>(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn export_import_roundtrip() {
        let mut d = Device::new("alice", "phone").unwrap();
        let pk = d.generate_identity().unwrap();
        d.create_group(b"family-1").unwrap();
        let exported = d.export_state().unwrap();
        let restored = Device::import_state(&exported).unwrap();
        assert_eq!(restored.user_id(), "alice");
        assert_eq!(restored.device_id(), "phone");
        assert_eq!(restored.signature_public_key(), d.signature_public_key());
        assert_eq!(restored.identity_public_key(), Some(pk));
        assert_eq!(restored.group_ids(), vec![b"family-1".to_vec()]);
        assert_eq!(restored.group_epoch(b"family-1").unwrap(), 0);
        // Deterministic encoding.
        assert_eq!(*restored.export_state().unwrap(), *exported);
    }

    #[test]
    fn seal_and_open() {
        let d = Device::new("alice", "phone").unwrap();
        let key = StateKey::generate().unwrap();
        let exported = d.export_state().unwrap();
        let sealed = seal_state(&exported, &key).unwrap();
        assert_eq!(&sealed[..5], b"BRST\x01");
        let opened = open_state(&sealed, &key).unwrap();
        assert_eq!(*opened, *exported);
        let other = StateKey::generate().unwrap();
        assert_eq!(
            open_state(&sealed, &other).unwrap_err(),
            CryptoError::DecryptionFailed
        );
        let mut t = sealed.clone();
        t[10] ^= 1;
        assert!(open_state(&t, &key).is_err());
        assert!(StateKey::from_bytes(&[0; 16]).is_err());
    }

    #[test]
    fn bad_state_rejected() {
        assert_eq!(
            Device::import_state(&[2, 0]).unwrap_err(),
            CryptoError::UnsupportedVersion
        );
        assert!(Device::import_state(&[]).is_err());
        assert!(Device::import_state(&[1, 0xff, 0xff]).is_err());
    }
}
