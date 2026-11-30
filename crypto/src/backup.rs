//! Recovery code and encrypted backups.
//!
//! - Recovery code: 24 English BIP39 words encoding 256 bits of entropy
//!   (plus the standard 8-bit checksum).
//! - Backup key: `HKDF-SHA256(salt = "breuer recovery salt v1",
//!   ikm = the 32 entropy bytes, info = "breuer backup v1")`, 32 bytes.
//!   No password stretching is needed: the input already has 256 bits of
//!   entropy. (The BIP39 seed/PBKDF2 step is deliberately not used.)
//! - Backup blob: the crate's AES-256-GCM envelope with magic `BRBK`,
//!   version 1, a random 96-bit nonce, over `postcard(BackupPayload)`.

use bip39::{Language, Mnemonic};
use hkdf::Hkdf;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::envelope::{self, MAGIC_BACKUP};
use crate::error::{CryptoError, Result};
use crate::random::random_array;

const BACKUP_SALT: &[u8] = b"breuer recovery salt v1";
const BACKUP_INFO: &[u8] = b"breuer backup v1";
/// Number of words in a recovery code.
pub const RECOVERY_WORDS: usize = 24;

/// The 32-byte key that encrypts a person's backups.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct BackupKey(pub(crate) [u8; 32]);

impl std::fmt::Debug for BackupKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("BackupKey(..)")
    }
}

impl BackupKey {
    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        Ok(Self(bytes.try_into().map_err(|_| {
            CryptoError::InvalidInput("backup key must be 32 bytes".into())
        })?))
    }

    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

/// What a backup contains.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct BackupPayload {
    pub user_id: String,
    /// The person's identity secret key (Ed25519 seed, 32 bytes).
    pub identity_secret_key: Vec<u8>,
    /// Opaque app history (messages, posts, attachment keys), encoded by the
    /// app.
    pub history: Vec<u8>,
}

impl std::fmt::Debug for BackupPayload {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("BackupPayload")
            .field("user_id", &self.user_id)
            .field("history_len", &self.history.len())
            .finish_non_exhaustive()
    }
}

/// Generates a new 24-word recovery code (256-bit entropy).
pub fn generate_recovery_code() -> Result<String> {
    let entropy = Zeroizing::new(random_array::<32>()?);
    let mnemonic = Mnemonic::from_entropy_in(Language::English, entropy.as_slice())
        .map_err(|_| CryptoError::Random)?;
    Ok(mnemonic.to_string())
}

/// Normalizes user input: lower case, single spaces.
fn normalize(code: &str) -> Zeroizing<String> {
    Zeroizing::new(
        code.split_whitespace()
            .map(str::to_lowercase)
            .collect::<Vec<_>>()
            .join(" "),
    )
}

/// Derives the backup key from a recovery code. Accepts any case and extra
/// whitespace; rejects wrong word counts, unknown words and bad checksums.
pub fn backup_key_from_recovery_code(code: &str) -> Result<BackupKey> {
    let normalized = normalize(code);
    if normalized.split(' ').count() != RECOVERY_WORDS {
        return Err(CryptoError::InvalidRecoveryCode);
    }
    let mnemonic = Mnemonic::parse_in_normalized(Language::English, &normalized)
        .map_err(|_| CryptoError::InvalidRecoveryCode)?;
    let entropy = Zeroizing::new(mnemonic.to_entropy());
    if entropy.len() != 32 {
        return Err(CryptoError::InvalidRecoveryCode);
    }
    let hk = Hkdf::<Sha256>::new(Some(BACKUP_SALT), &entropy);
    let mut key = [0u8; 32];
    hk.expand(BACKUP_INFO, &mut key)
        .map_err(|_| CryptoError::InvalidRecoveryCode)?;
    Ok(BackupKey(key))
}

/// Encrypts a backup payload.
pub fn seal_backup(key: &BackupKey, payload: &BackupPayload) -> Result<Vec<u8>> {
    if payload.identity_secret_key.len() != 32 {
        return Err(CryptoError::InvalidInput(
            "identity secret key must be 32 bytes".into(),
        ));
    }
    let plain = Zeroizing::new(
        postcard::to_stdvec(payload).map_err(|e| CryptoError::Encoding(e.to_string()))?,
    );
    envelope::seal(&key.0, MAGIC_BACKUP, &plain)
}

/// Decrypts a backup blob.
pub fn open_backup(key: &BackupKey, blob: &[u8]) -> Result<BackupPayload> {
    let plain = Zeroizing::new(envelope::open(&key.0, MAGIC_BACKUP, blob)?);
    Ok(postcard::from_bytes(&plain)?)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn payload() -> BackupPayload {
        BackupPayload {
            user_id: "alice".into(),
            identity_secret_key: vec![9; 32],
            history: b"posts and photo keys".to_vec(),
        }
    }

    #[test]
    fn code_has_24_words_and_derives_stable_key() {
        let code = generate_recovery_code().unwrap();
        assert_eq!(code.split(' ').count(), 24);
        let k1 = backup_key_from_recovery_code(&code).unwrap();
        let k2 = backup_key_from_recovery_code(&format!(
            "  {}  ",
            code.to_uppercase().replace(' ', "\n ")
        ))
        .unwrap();
        assert_eq!(k1, k2);
        let other = generate_recovery_code().unwrap();
        assert_ne!(code, other);
        assert_ne!(k1, backup_key_from_recovery_code(&other).unwrap());
    }

    #[test]
    fn known_vector() {
        // BIP39 all-zero 256-bit entropy vector.
        let code = "abandon abandon abandon abandon abandon abandon abandon abandon \
                    abandon abandon abandon abandon abandon abandon abandon abandon \
                    abandon abandon abandon abandon abandon abandon abandon art";
        let key = backup_key_from_recovery_code(code).unwrap();
        let hk = Hkdf::<Sha256>::new(Some(b"breuer recovery salt v1".as_slice()), &[0u8; 32]);
        let mut expected = [0u8; 32];
        hk.expand(b"breuer backup v1", &mut expected).unwrap();
        assert_eq!(key.as_bytes(), &expected);
    }

    #[test]
    fn invalid_codes_rejected() {
        let code = generate_recovery_code().unwrap();
        let words: Vec<&str> = code.split(' ').collect();
        // Too few words.
        assert_eq!(
            backup_key_from_recovery_code(&words[..23].join(" ")),
            Err(CryptoError::InvalidRecoveryCode)
        );
        // 12-word codes are valid BIP39 but not accepted.
        let twelve = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
        assert_eq!(
            backup_key_from_recovery_code(twelve),
            Err(CryptoError::InvalidRecoveryCode)
        );
        // Unknown word.
        let mut bad = words.clone();
        bad[5] = "notaword";
        assert_eq!(
            backup_key_from_recovery_code(&bad.join(" ")),
            Err(CryptoError::InvalidRecoveryCode)
        );
        // Checksum failure: swap two different words.
        let mut swapped = words.clone();
        let j = (1..24).find(|&j| swapped[j] != swapped[0]).unwrap();
        swapped.swap(0, j);
        // A swap can, rarely, keep the checksum valid; then it must at least
        // derive a different key.
        match backup_key_from_recovery_code(&swapped.join(" ")) {
            Err(e) => assert_eq!(e, CryptoError::InvalidRecoveryCode),
            Ok(k) => assert_ne!(k, backup_key_from_recovery_code(&code).unwrap()),
        }
        assert_eq!(
            backup_key_from_recovery_code(""),
            Err(CryptoError::InvalidRecoveryCode)
        );
    }

    #[test]
    fn seal_and_open() {
        let key = backup_key_from_recovery_code(&generate_recovery_code().unwrap()).unwrap();
        let blob = seal_backup(&key, &payload()).unwrap();
        assert_eq!(&blob[..5], b"BRBK\x01");
        assert_eq!(open_backup(&key, &blob).unwrap(), payload());
    }

    #[test]
    fn wrong_code_fails() {
        let key = backup_key_from_recovery_code(&generate_recovery_code().unwrap()).unwrap();
        let other = backup_key_from_recovery_code(&generate_recovery_code().unwrap()).unwrap();
        let blob = seal_backup(&key, &payload()).unwrap();
        assert_eq!(
            open_backup(&other, &blob),
            Err(CryptoError::DecryptionFailed)
        );
    }

    #[test]
    fn tampering_and_versions_fail() {
        let key = BackupKey::from_bytes(&[5; 32]).unwrap();
        let blob = seal_backup(&key, &payload()).unwrap();
        let mut t = blob.clone();
        let last = t.len() - 1;
        t[last] ^= 1;
        assert_eq!(open_backup(&key, &t), Err(CryptoError::DecryptionFailed));
        let mut v = blob.clone();
        v[4] = 2;
        assert_eq!(open_backup(&key, &v), Err(CryptoError::UnsupportedVersion));
        assert!(BackupKey::from_bytes(&[1; 31]).is_err());
        let mut bad = payload();
        bad.identity_secret_key = vec![1; 31];
        assert!(seal_backup(&key, &bad).is_err());
    }
}
