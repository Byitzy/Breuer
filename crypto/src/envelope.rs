//! The one AES-256-GCM envelope format used for every sealed blob in this
//! crate (backups, device state, link payloads).
//!
//! Layout:
//!
//! ```text
//! magic (4 bytes) || version (1 byte, = 1) || nonce (12 bytes) || AES-256-GCM ciphertext and 16-byte tag
//! ```
//!
//! The 5-byte header (magic and version) is the AES-GCM associated data, so
//! a blob of one kind cannot be opened as another kind and the version cannot
//! be changed. The nonce is 96 random bits, fresh for every seal.

use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Key, Nonce};

use crate::error::{CryptoError, Result};
use crate::random::random_array;

pub(crate) const ENVELOPE_VERSION: u8 = 1;
const HEADER_LEN: usize = 5;
const NONCE_LEN: usize = 12;
const TAG_LEN: usize = 16;

/// Magic for backup blobs.
pub(crate) const MAGIC_BACKUP: [u8; 4] = *b"BRBK";
/// Magic for sealed device state.
pub(crate) const MAGIC_STATE: [u8; 4] = *b"BRST";
/// Magic for the payload sent from an existing device to a new device.
pub(crate) const MAGIC_LINK: [u8; 4] = *b"BRLK";

fn header(magic: [u8; 4]) -> [u8; HEADER_LEN] {
    [magic[0], magic[1], magic[2], magic[3], ENVELOPE_VERSION]
}

/// Encrypts `plaintext` under `key` into an envelope of kind `magic`.
pub(crate) fn seal(key: &[u8; 32], magic: [u8; 4], plaintext: &[u8]) -> Result<Vec<u8>> {
    let nonce: [u8; NONCE_LEN] = random_array()?;
    let header = header(magic);
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(key));
    let ciphertext = cipher
        .encrypt(
            Nonce::from_slice(&nonce),
            Payload {
                msg: plaintext,
                aad: &header,
            },
        )
        .map_err(|_| CryptoError::Encoding("aes-gcm encryption failed".into()))?;
    let mut out = Vec::with_capacity(HEADER_LEN + NONCE_LEN + ciphertext.len());
    out.extend_from_slice(&header);
    out.extend_from_slice(&nonce);
    out.extend_from_slice(&ciphertext);
    Ok(out)
}

/// Decrypts an envelope of kind `magic`.
pub(crate) fn open(key: &[u8; 32], magic: [u8; 4], blob: &[u8]) -> Result<Vec<u8>> {
    if blob.len() < HEADER_LEN + NONCE_LEN + TAG_LEN {
        return Err(CryptoError::Decoding("envelope too short".into()));
    }
    if blob[..4] != magic || blob[4] != ENVELOPE_VERSION {
        return Err(CryptoError::UnsupportedVersion);
    }
    let (header, rest) = blob.split_at(HEADER_LEN);
    let (nonce, ciphertext) = rest.split_at(NONCE_LEN);
    let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(key));
    cipher
        .decrypt(
            Nonce::from_slice(nonce),
            Payload {
                msg: ciphertext,
                aad: header,
            },
        )
        .map_err(|_| CryptoError::DecryptionFailed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip() {
        let key = [7u8; 32];
        let blob = seal(&key, MAGIC_BACKUP, b"hello").unwrap();
        assert_eq!(&blob[..5], b"BRBK\x01");
        assert_eq!(open(&key, MAGIC_BACKUP, &blob).unwrap(), b"hello");
    }

    #[test]
    fn nonces_are_fresh() {
        let key = [7u8; 32];
        let a = seal(&key, MAGIC_BACKUP, b"same").unwrap();
        let b = seal(&key, MAGIC_BACKUP, b"same").unwrap();
        assert_ne!(a, b);
    }

    #[test]
    fn wrong_key_fails() {
        let blob = seal(&[1u8; 32], MAGIC_STATE, b"x").unwrap();
        assert_eq!(
            open(&[2u8; 32], MAGIC_STATE, &blob),
            Err(CryptoError::DecryptionFailed)
        );
    }

    #[test]
    fn wrong_kind_fails() {
        let blob = seal(&[1u8; 32], MAGIC_STATE, b"x").unwrap();
        assert_eq!(
            open(&[1u8; 32], MAGIC_BACKUP, &blob),
            Err(CryptoError::UnsupportedVersion)
        );
    }

    #[test]
    fn tampering_fails() {
        let key = [3u8; 32];
        let blob = seal(&key, MAGIC_LINK, b"payload").unwrap();
        for i in 0..blob.len() {
            let mut t = blob.clone();
            t[i] ^= 0x01;
            assert!(
                open(&key, MAGIC_LINK, &t).is_err(),
                "byte {i} not authenticated"
            );
        }
    }

    #[test]
    fn truncated_fails() {
        let key = [3u8; 32];
        let blob = seal(&key, MAGIC_LINK, b"").unwrap();
        assert!(open(&key, MAGIC_LINK, &blob[..blob.len() - 1]).is_err());
        assert!(open(&key, MAGIC_LINK, &[]).is_err());
    }
}
