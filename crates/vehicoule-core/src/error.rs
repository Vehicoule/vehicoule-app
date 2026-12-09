//! Typed domain errors emitted by `vehicoule-core` (never localized user-facing prose).

use thiserror::Error;
use vehicoule_contract::ContractError;
use vehicoule_egress::EgressError;

/// Canonical error enum for domain, storage, catalog, artwork, download, and playback operations.
#[derive(Debug, Clone, Error)]
pub enum CoreError {
    #[error("storage error: {0}")]
    Storage(String),
    #[error("not found: {0}")]
    NotFound(String),
    #[error("invalid input: {0}")]
    InvalidInput(String),
    #[error("invalid backup format: {0}")]
    BackupFormat(String),
    #[error("egress error: {0}")]
    Egress(#[from] EgressError),
    #[error("provider error: {0:?}")]
    Provider(ContractError),
    #[error("no active provider for capability")]
    NoActiveProvider,
    #[error("no matching playback candidate")]
    NoMatch,
    #[error("matching playback candidate requires user review")]
    MatchNeedsReview,
    #[error("playback error: {0}")]
    Playback(String),
    #[error("no platform player attached")]
    PlatformPlayerUnavailable,
    #[error("download cancelled")]
    DownloadCancelled,
    #[error("grant revoked")]
    Revoked,
    #[error("io error: {0}")]
    Io(String),
}

impl From<rusqlite::Error> for CoreError {
    fn from(err: rusqlite::Error) -> Self {
        Self::Storage(err.to_string())
    }
}

impl From<std::io::Error> for CoreError {
    fn from(err: std::io::Error) -> Self {
        Self::Io(err.to_string())
    }
}
