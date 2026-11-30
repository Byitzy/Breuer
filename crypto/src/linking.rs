//! Approving a new device from an existing one.
//!
//! 1. The new device creates an ephemeral X25519 key pair and shows a
//!    [`LinkRequest`] (its public key and device id) as a QR code.
//! 2. The existing device scans it and calls [`approve_link`]. It creates
//!    its own ephemeral X25519 key pair, computes the shared secret and
//!    encrypts a [`LinkPayload`] (user id, identity secret key, backup key).
//!    It sends the [`LinkResponse`] through the server and shows a 6-digit
//!    code.
//! 3. The new device calls [`LinkSecret::complete`], which decrypts the
//!    payload and computes the same code. Both people compare the codes;
//!    only if they match does the new device keep the payload and the
//!    existing device add it to the signed device list.
//!
//! # Construction
//!
//! ```text
//! N  = new device ephemeral public key, E = existing device ephemeral public key
//! transcript = "breuer link v1" || 0x00 || N || E || u16be(len(device_id)) || device_id
//! shared     = X25519(e, N) = X25519(n, E)   (all-zero output rejected)
//! prk        = HKDF-SHA256-Extract(salt = "breuer link salt v1", ikm = shared)
//! key        = HKDF-Expand(prk, info = "breuer link key v1"  || transcript, 32)
//! code       = u64be(HKDF-Expand(prk, info = "breuer link code v1" || transcript, 8)) mod 10^6
//! response   = AES-256-GCM envelope (magic "BRLK", version 1, random nonce) of
//!              postcard(LinkPayload) under `key`
//! ```
//!
//! The code depends on the shared secret, not only on the public keys: an
//! attacker who replaces the response (the server path) cannot predict the
//! existing device's code, so it matches only with probability 10^-6. This
//! relies on the request travelling over the QR code (proximity), not
//! through the server.

use hkdf::Hkdf;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use crate::envelope::{self, MAGIC_LINK};
use crate::error::{CryptoError, Result};
use crate::random::random_array;

const LINK_CONTEXT: &[u8] = b"breuer link v1\x00";
const LINK_SALT: &[u8] = b"breuer link salt v1";
const LINK_KEY_INFO: &[u8] = b"breuer link key v1";
const LINK_CODE_INFO: &[u8] = b"breuer link code v1";
const LINK_WIRE_VERSION: u8 = 1;

/// Shown by the new device as a QR code.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LinkRequest {
    pub device_id: String,
    pub ephemeral_public_key: [u8; 32],
}

/// Sent by the existing device (through the server) to the new device.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LinkResponse {
    pub ephemeral_public_key: [u8; 32],
    pub sealed_payload: Vec<u8>,
}

/// The secrets handed to the new device.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize, Zeroize, ZeroizeOnDrop)]
pub struct LinkPayload {
    pub user_id: String,
    /// Identity secret key (Ed25519 seed, 32 bytes).
    pub identity_secret_key: Vec<u8>,
    /// Backup key (32 bytes).
    pub backup_key: Vec<u8>,
}

impl std::fmt::Debug for LinkPayload {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LinkPayload")
            .field("user_id", &self.user_id)
            .finish_non_exhaustive()
    }
}

fn encode<T: Serialize>(value: &T) -> Result<Vec<u8>> {
    let mut out = vec![LINK_WIRE_VERSION];
    out.extend(postcard::to_stdvec(value).map_err(|e| CryptoError::Encoding(e.to_string()))?);
    Ok(out)
}

fn decode<T: for<'de> Deserialize<'de>>(bytes: &[u8]) -> Result<T> {
    match bytes.split_first() {
        Some((&LINK_WIRE_VERSION, rest)) => Ok(postcard::from_bytes(rest)?),
        Some(_) => Err(CryptoError::UnsupportedVersion),
        None => Err(CryptoError::Decoding("empty".into())),
    }
}

impl LinkRequest {
    /// `0x01 || postcard(LinkRequest)`; small enough for a QR code.
    pub fn to_bytes(&self) -> Result<Vec<u8>> {
        encode(self)
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        let r: Self = decode(bytes)?;
        if r.device_id.is_empty() || r.device_id.len() > 255 {
            return Err(CryptoError::InvalidInput("bad device id".into()));
        }
        Ok(r)
    }
}

impl LinkResponse {
    /// `0x01 || postcard(LinkResponse)`.
    pub fn to_bytes(&self) -> Result<Vec<u8>> {
        encode(self)
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self> {
        decode(bytes)
    }
}

/// The new device's side: the ephemeral secret and the request it shows.
pub struct LinkSecret {
    secret: StaticSecret,
    request: LinkRequest,
}

impl std::fmt::Debug for LinkSecret {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LinkSecret")
            .field("request", &self.request)
            .finish_non_exhaustive()
    }
}

struct Keys {
    key: Zeroizing<[u8; 32]>,
    code: String,
}

fn derive(
    shared: &x25519_dalek::SharedSecret,
    new_pk: &[u8; 32],
    existing_pk: &[u8; 32],
    device_id: &str,
) -> Result<Keys> {
    if !shared.was_contributory() {
        return Err(CryptoError::InvalidInput(
            "invalid ephemeral public key".into(),
        ));
    }
    let mut transcript = Vec::with_capacity(LINK_CONTEXT.len() + 66 + device_id.len());
    transcript.extend_from_slice(LINK_CONTEXT);
    transcript.extend_from_slice(new_pk);
    transcript.extend_from_slice(existing_pk);
    transcript.extend_from_slice(&(device_id.len() as u16).to_be_bytes());
    transcript.extend_from_slice(device_id.as_bytes());

    let hk = Hkdf::<Sha256>::new(Some(LINK_SALT), shared.as_bytes());
    let mut key = Zeroizing::new([0u8; 32]);
    hk.expand_multi_info(&[LINK_KEY_INFO, &transcript], key.as_mut())
        .map_err(|_| CryptoError::Encoding("hkdf".into()))?;
    let mut code_bytes = [0u8; 8];
    hk.expand_multi_info(&[LINK_CODE_INFO, &transcript], &mut code_bytes)
        .map_err(|_| CryptoError::Encoding("hkdf".into()))?;
    let code = format!("{:06}", u64::from_be_bytes(code_bytes) % 1_000_000);
    Ok(Keys { key, code })
}

impl LinkSecret {
    /// New device: creates the ephemeral key pair and the request to show.
    pub fn new(device_id: &str) -> Result<Self> {
        if device_id.is_empty() || device_id.len() > 255 {
            return Err(CryptoError::InvalidInput("bad device id".into()));
        }
        let secret = StaticSecret::from(*Zeroizing::new(random_array::<32>()?));
        let request = LinkRequest {
            device_id: device_id.to_owned(),
            ephemeral_public_key: PublicKey::from(&secret).to_bytes(),
        };
        Ok(Self { secret, request })
    }

    pub fn request(&self) -> &LinkRequest {
        &self.request
    }

    /// New device: decrypts the response. Returns the payload and the
    /// 6-digit code to compare with the existing device. Use the payload
    /// only after the person confirms that the codes match.
    pub fn complete(&self, response: &LinkResponse) -> Result<(LinkPayload, String)> {
        let existing_pk = PublicKey::from(response.ephemeral_public_key);
        let shared = self.secret.diffie_hellman(&existing_pk);
        let keys = derive(
            &shared,
            &self.request.ephemeral_public_key,
            &response.ephemeral_public_key,
            &self.request.device_id,
        )?;
        let plain = Zeroizing::new(envelope::open(
            &keys.key,
            MAGIC_LINK,
            &response.sealed_payload,
        )?);
        let payload: LinkPayload = postcard::from_bytes(&plain)?;
        Ok((payload, keys.code))
    }
}

/// Existing device: answers a scanned [`LinkRequest`]. Returns the response
/// to send and the 6-digit code to show.
pub fn approve_link(
    request: &LinkRequest,
    payload: &LinkPayload,
) -> Result<(LinkResponse, String)> {
    if payload.identity_secret_key.len() != 32 || payload.backup_key.len() != 32 {
        return Err(CryptoError::InvalidInput(
            "identity and backup keys must be 32 bytes".into(),
        ));
    }
    let secret = StaticSecret::from(*Zeroizing::new(random_array::<32>()?));
    let existing_pk = PublicKey::from(&secret).to_bytes();
    let shared = secret.diffie_hellman(&PublicKey::from(request.ephemeral_public_key));
    let keys = derive(
        &shared,
        &request.ephemeral_public_key,
        &existing_pk,
        &request.device_id,
    )?;
    let plain = Zeroizing::new(
        postcard::to_stdvec(payload).map_err(|e| CryptoError::Encoding(e.to_string()))?,
    );
    let sealed_payload = envelope::seal(&keys.key, MAGIC_LINK, &plain)?;
    Ok((
        LinkResponse {
            ephemeral_public_key: existing_pk,
            sealed_payload,
        },
        keys.code,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn payload() -> LinkPayload {
        LinkPayload {
            user_id: "alice".into(),
            identity_secret_key: vec![1; 32],
            backup_key: vec![2; 32],
        }
    }

    #[test]
    fn codes_match_and_payload_arrives() {
        let new_device = LinkSecret::new("tablet").unwrap();
        let qr = new_device.request().to_bytes().unwrap();
        let scanned = LinkRequest::from_bytes(&qr).unwrap();
        let (response, code_existing) = approve_link(&scanned, &payload()).unwrap();
        let wire = response.to_bytes().unwrap();
        let (got, code_new) = new_device
            .complete(&LinkResponse::from_bytes(&wire).unwrap())
            .unwrap();
        assert_eq!(got, payload());
        assert_eq!(code_existing, code_new);
        assert_eq!(code_new.len(), 6);
        assert!(code_new.chars().all(|c| c.is_ascii_digit()));
    }

    #[test]
    fn wrong_ephemeral_key_fails() {
        let new_device = LinkSecret::new("tablet").unwrap();
        let other = LinkSecret::new("tablet").unwrap();
        let (response, _) = approve_link(new_device.request(), &payload()).unwrap();
        assert_eq!(
            other.complete(&response).unwrap_err(),
            CryptoError::DecryptionFailed
        );
    }

    #[test]
    fn tampering_fails() {
        let new_device = LinkSecret::new("tablet").unwrap();
        let (response, _) = approve_link(new_device.request(), &payload()).unwrap();
        for i in 0..response.sealed_payload.len() {
            let mut t = response.clone();
            t.sealed_payload[i] ^= 1;
            assert!(new_device.complete(&t).is_err(), "byte {i}");
        }
        let mut t = response.clone();
        t.ephemeral_public_key[0] ^= 1;
        assert!(new_device.complete(&t).is_err());
    }

    #[test]
    fn substituted_device_id_changes_everything() {
        let new_device = LinkSecret::new("tablet").unwrap();
        let mut req = new_device.request().clone();
        req.device_id = "evil".into();
        let (response, _) = approve_link(&req, &payload()).unwrap();
        assert!(new_device.complete(&response).is_err());
    }

    #[test]
    fn substituted_response_shows_different_code() {
        // An attacker on the server path answers with its own payload.
        let new_device = LinkSecret::new("tablet").unwrap();
        let (_, code_existing) = approve_link(new_device.request(), &payload()).unwrap();
        let mut fake = payload();
        fake.identity_secret_key = vec![7; 32];
        let (attacker_response, _) = approve_link(new_device.request(), &fake).unwrap();
        let (_, code_new) = new_device.complete(&attacker_response).unwrap();
        // Equal only with probability 10^-6.
        assert_ne!(code_existing, code_new);
    }

    #[test]
    fn low_order_key_rejected() {
        let req = LinkRequest {
            device_id: "tablet".into(),
            ephemeral_public_key: [0; 32],
        };
        assert!(matches!(
            approve_link(&req, &payload()),
            Err(CryptoError::InvalidInput(_))
        ));
    }

    #[test]
    fn bad_inputs_rejected() {
        assert!(LinkSecret::new("").is_err());
        let req = LinkSecret::new("t").unwrap().request().clone();
        let mut bad = payload();
        bad.backup_key = vec![0; 3];
        assert!(approve_link(&req, &bad).is_err());
        assert_eq!(
            LinkRequest::from_bytes(&[2, 0]),
            Err(CryptoError::UnsupportedVersion)
        );
        assert!(LinkResponse::from_bytes(&[]).is_err());
        assert!(LinkRequest::from_bytes(&[1, 0xff]).is_err());
    }
}
