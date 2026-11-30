//! Shared end-to-end encryption core for the Breuer family app.
//!
//! The crate wraps OpenMLS (RFC 9420) for group messaging and adds the small,
//! documented constructions the app needs around it: signed device lists,
//! attachment encryption, recovery-code backups, new-device linking and
//! sealed state persistence. See `README.md` for the exact constructions.
//!
//! Platform bindings:
//! - iOS and Android through UniFFI (module [`ffi`], every non-wasm target);
//! - the web through wasm-bindgen (module `wasm`, feature `wasm`).

pub mod attachments;
pub mod backup;
pub mod device;
mod envelope;
mod error;
pub mod groups;
pub mod identity;
pub mod linking;
mod random;
pub mod state;

#[cfg(not(target_arch = "wasm32"))]
pub mod ffi;

#[cfg(feature = "wasm")]
pub mod wasm;

pub use attachments::{AttachmentKey, decrypt_attachment, encrypt_attachment};
pub use backup::{
    BackupKey, BackupPayload, backup_key_from_recovery_code, generate_recovery_code, open_backup,
    seal_backup,
};
pub use device::{
    CIPHERSUITE, Device, MemberId, decode_credential_identity, encode_credential_identity,
};
pub use error::{CryptoError, Result};
pub use groups::{CommitBundle, GroupMember, JoinedGroup, ProcessedMessage};
pub use identity::{DeviceEntry, DeviceList, IdentityKey, SignedDeviceList};
pub use linking::{LinkPayload, LinkRequest, LinkResponse, LinkSecret, approve_link};
pub use state::{StateKey, open_state, seal_state};

#[cfg(not(target_arch = "wasm32"))]
uniffi::setup_scaffolding!();
