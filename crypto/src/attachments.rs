//! Photo and file encryption.
//!
//! Each file gets a fresh random 256-bit key and a random 96-bit nonce and
//! is encrypted with AES-256-GCM (associated data:
//! `"breuer attachment v1"`). The key, nonce and SHA-256 of the ciphertext
//! travel inside the (MLS-encrypted) post or message; only the ciphertext
//! is uploaded. Decryption checks the hash before decrypting, so a swapped
//! upload is detected even before authentication.

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Key, Nonce};
use sha2::{Digest, Sha256};
use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::error::{CryptoError, Result};
use crate::random::random_array;

const ATTACHMENT_AAD: &[u8] = b"breuer attachment v1";
/// Version tag of the [`AttachmentKey::to_bytes`] encoding.
const ATTACHMENT_KEY_VERSION: u8 = 1;
const ENCODED_LEN: usize = 1 + 32 + 12 + 32;

/// Everything needed to fetch-verify-decrypt one attachment.
#[derive(Clone, PartialEq, Eq, Zeroize, ZeroizeOnDrop)]
pub struct AttachmentKey {
    pub key: [u8; 32],
    pub nonce: [u8; 12],
    /// SHA-256 of the ciphertext.
    pub sha256: [u8; 32],
}

impl std::fmt::Debug for AttachmentKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AttachmentKey")
            .field("sha256", &self.sha256)
            .finish_non_exhaustive()
    }
}

impl AttachmentKey {
    /// Fixed 77-byte encoding: `0x01 || key (32) || nonce (12) || sha256 (32)`.
    pub fn to_bytes(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(ENCODED_LEN);
        out.push(ATTACHMENT_KEY_VERSION);
        out.extend_from_slice(&self.key);
        out.extend_from_slice(&self.nonce);
        out.extend_from_slice(&self.sha256);
        out
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        if bytes.len() != ENCODED_LEN {
            return Err(CryptoError::Decoding(
                "attachment key has the wrong length".into(),
            ));
        }
        if bytes[0] != ATTACHMENT_KEY_VERSION {
            return Err(CryptoError::UnsupportedVersion);
        }
        let mut k = AttachmentKey {
            key: [0; 32],
            nonce: [0; 12],
            sha256: [0; 32],
        };
        k.key.copy_from_slice(&bytes[1..33]);
        k.nonce.copy_from_slice(&bytes[33..45]);
        k.sha256.copy_from_slice(&bytes[45..77]);
        Ok(k)
    }
}

/// Encrypts a file. Returns the ciphertext to upload and its key record.
pub fn encrypt_attachment(plaintext: &[u8]) -> Result<(Vec<u8>, AttachmentKey)> {
    let mut key = AttachmentKey {
        key: random_array()?,
        nonce: random_array()?,
        sha256: [0; 32],
    };
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&key.key));
    let ciphertext = cipher
        .encrypt(
            Nonce::from_slice(&key.nonce),
            Payload {
                msg: plaintext,
                aad: ATTACHMENT_AAD,
            },
        )
        .map_err(|_| CryptoError::Encoding("aes-gcm encryption failed".into()))?;
    key.sha256 = Sha256::digest(&ciphertext).into();
    Ok((ciphertext, key))
}

/// Verifies the ciphertext's hash, then decrypts it.
pub fn decrypt_attachment(ciphertext: &[u8], key: &AttachmentKey) -> Result<Vec<u8>> {
    let digest: [u8; 32] = Sha256::digest(ciphertext).into();
    if digest != key.sha256 {
        return Err(CryptoError::HashMismatch);
    }
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&key.key));
    cipher
        .decrypt(
            Nonce::from_slice(&key.nonce),
            Payload {
                msg: ciphertext,
                aad: ATTACHMENT_AAD,
            },
        )
        .map_err(|_| CryptoError::DecryptionFailed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip() {
        let photo = vec![0xAB; 100_000];
        let (ct, key) = encrypt_attachment(&photo).unwrap();
        assert_ne!(&ct[..photo.len()], &photo[..]);
        assert_eq!(ct.len(), photo.len() + 16);
        assert_eq!(decrypt_attachment(&ct, &key).unwrap(), photo);
    }

    #[test]
    fn empty_file() {
        let (ct, key) = encrypt_attachment(b"").unwrap();
        assert_eq!(decrypt_attachment(&ct, &key).unwrap(), b"");
    }

    #[test]
    fn fresh_keys_each_time() {
        let (a, ka) = encrypt_attachment(b"same").unwrap();
        let (b, kb) = encrypt_attachment(b"same").unwrap();
        assert_ne!(a, b);
        assert_ne!(ka.key, kb.key);
        assert_ne!(ka.nonce, kb.nonce);
    }

    #[test]
    fn tampered_ciphertext_fails_hash() {
        let (mut ct, key) = encrypt_attachment(b"family photo").unwrap();
        ct[0] ^= 1;
        assert_eq!(
            decrypt_attachment(&ct, &key),
            Err(CryptoError::HashMismatch)
        );
    }

    #[test]
    fn wrong_key_fails() {
        let (ct, mut key) = encrypt_attachment(b"family photo").unwrap();
        key.key[0] ^= 1;
        assert_eq!(
            decrypt_attachment(&ct, &key),
            Err(CryptoError::DecryptionFailed)
        );
    }

    #[test]
    fn tampered_ciphertext_with_matching_hash_fails_auth() {
        let (mut ct, mut key) = encrypt_attachment(b"family photo").unwrap();
        ct[3] ^= 1;
        key.sha256 = Sha256::digest(&ct).into();
        assert_eq!(
            decrypt_attachment(&ct, &key),
            Err(CryptoError::DecryptionFailed)
        );
    }

    #[test]
    fn key_encoding() {
        let (ct, key) = encrypt_attachment(b"x").unwrap();
        let bytes = key.to_bytes();
        assert_eq!(bytes.len(), 77);
        let back = AttachmentKey::from_bytes(&bytes).unwrap();
        assert_eq!(back, key);
        assert_eq!(decrypt_attachment(&ct, &back).unwrap(), b"x");
        assert!(AttachmentKey::from_bytes(&bytes[..76]).is_err());
        let mut v2 = bytes.clone();
        v2[0] = 2;
        assert_eq!(
            AttachmentKey::from_bytes(&v2),
            Err(CryptoError::UnsupportedVersion)
        );
    }
}
