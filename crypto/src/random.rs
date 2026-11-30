//! Operating-system randomness (getrandom).

use crate::error::{CryptoError, Result};

/// Fills a fixed-size array with OS randomness.
pub(crate) fn random_array<const N: usize>() -> Result<[u8; N]> {
    let mut out = [0u8; N];
    getrandom::fill(&mut out).map_err(|_| CryptoError::Random)?;
    Ok(out)
}
