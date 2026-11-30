//! The single error type used across the crate and exported over FFI.

/// Every failure the crypto core can report.
///
/// Over UniFFI this is a flat error: Swift and Kotlin see the variant plus
/// its human-readable message.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Error), uniffi(flat_error))]
pub enum CryptoError {
    /// A caller-supplied value is malformed (bad length, empty id, ...).
    #[error("invalid input: {0}")]
    InvalidInput(String),
    /// Bytes could not be decoded into the expected structure.
    #[error("decoding failed: {0}")]
    Decoding(String),
    /// A structure could not be encoded.
    #[error("encoding failed: {0}")]
    Encoding(String),
    /// An encrypted blob has an unknown format or version.
    #[error("unsupported format or version")]
    UnsupportedVersion,
    /// Authenticated decryption failed (wrong key or tampered data).
    #[error("decryption failed")]
    DecryptionFailed,
    /// A signature did not verify.
    #[error("invalid signature")]
    InvalidSignature,
    /// An attachment's ciphertext does not match its recorded hash.
    #[error("attachment hash mismatch")]
    HashMismatch,
    /// A signed device list is older than (or as old as) the known one, or
    /// belongs to a different user.
    #[error("device list rollback or mismatch: {0}")]
    DeviceListRollback(String),
    /// The recovery code is not a valid 24-word BIP39 English phrase.
    #[error("invalid recovery code")]
    InvalidRecoveryCode,
    /// The operating system random number generator failed.
    #[error("random number generator failure")]
    Random,
    /// This device has no identity key.
    #[error("no identity key on this device")]
    NoIdentityKey,
    /// No group with this id is stored on this device.
    #[error("group not found")]
    GroupNotFound,
    /// A group with this id already exists on this device.
    #[error("group already exists")]
    GroupAlreadyExists,
    /// The group has a pending commit; merge or clear it first.
    #[error("group has a pending commit")]
    PendingCommit,
    /// The group has no pending commit to merge.
    #[error("group has no pending commit")]
    NoPendingCommit,
    /// The given (user, device) is not a member of the group.
    #[error("member not found: {0}")]
    MemberNotFound(String),
    /// The (user, device) is already a member of the group.
    #[error("member already in group: {0}")]
    MemberAlreadyInGroup(String),
    /// This device is no longer a member of the group.
    #[error("this device is no longer a member of the group")]
    NotAMember,
    /// A message for a different group was passed in.
    #[error("message belongs to a different group")]
    WrongGroup,
    /// A message of a kind this API does not handle (for example a standalone
    /// proposal or an external join).
    #[error("unexpected message: {0}")]
    UnexpectedMessage(String),
    /// The message could not be processed by MLS (wrong epoch, cannot
    /// decrypt, invalid commit, ...).
    #[error("mls error: {0}")]
    Mls(String),
    /// Storage of MLS state failed.
    #[error("storage error: {0}")]
    Storage(String),
}

/// Crate-wide result alias.
pub type Result<T> = std::result::Result<T, CryptoError>;

impl CryptoError {
    pub(crate) fn mls(e: impl std::fmt::Debug) -> Self {
        CryptoError::Mls(format!("{e:?}"))
    }
}

impl From<postcard::Error> for CryptoError {
    fn from(e: postcard::Error) -> Self {
        CryptoError::Decoding(e.to_string())
    }
}

impl From<tls_codec::Error> for CryptoError {
    fn from(e: tls_codec::Error) -> Self {
        CryptoError::Decoding(format!("{e:?}"))
    }
}
