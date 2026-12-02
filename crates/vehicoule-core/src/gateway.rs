//! Crate boundary decoupling `vehicoule-core` from `vehicoule-plugins-host` (`wasmi`).
//!
//! `vehicoule-core` never depends on a Wasm runtime; host crates (`vehicoule-ffi`, `desktop/`)
//! implement [`ProviderGateway`] over `PluginRuntime`.

use std::future::Future;
use std::pin::Pin;

use vehicoule_contract::{
    CandidatesInput, CandidatesOutput, CatalogAlbumInput, CatalogAlbumOutput, CatalogArtistInput,
    CatalogArtistOutput, CatalogHomeInput, CatalogHomeOutput, CatalogPlaylistInput,
    CatalogPlaylistOutput, LyricsInput, LyricsOutput, LyricsSearchInput, LyricsSearchOutput,
    ResolveInput, ResolveOutput, SearchInput, SearchOutput,
};
use vehicoule_egress::{CallCancel, EgressClient, GrantToken};

use crate::error::CoreError;
use crate::model::Universe;

/// Boxed `Send` future alias used across the [`ProviderGateway`] crate boundary.
pub type BoxFuture<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// Summary of an active plugin exposed across the crate boundary.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProviderDescriptor {
    pub id: String,
    pub name: String,
    pub version: String,
    pub universes: Vec<Universe>,
    pub capabilities: Vec<String>,
}

impl ProviderDescriptor {
    pub fn has_capability(&self, capability: &str) -> bool {
        self.capabilities.iter().any(|c| c == capability)
    }

    pub fn supports_universe(&self, universe: Universe) -> bool {
        self.universes.is_empty() || self.universes.contains(&universe)
    }
}

/// Async crate boundary through which `vehicoule-core` invokes Contract `1.1` plugin methods
/// and retrieves each plugin's allowlisted [`EgressClient`] + revocable [`GrantToken`].
pub trait ProviderGateway: Send + Sync {
    fn active_providers(&self) -> Vec<ProviderDescriptor>;

    fn search<'a>(
        &'a self,
        plugin_id: &'a str,
        input: SearchInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<SearchOutput, CoreError>>;

    fn catalog_home<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogHomeInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>>;

    fn catalog_album<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogAlbumInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>>;

    fn catalog_artist<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogArtistInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>>;

    fn catalog_playlist<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogPlaylistInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>>;

    fn candidates<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CandidatesInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>>;

    fn resolve<'a>(
        &'a self,
        plugin_id: &'a str,
        input: ResolveInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>>;

    fn lyrics<'a>(
        &'a self,
        plugin_id: &'a str,
        input: LyricsInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<LyricsOutput, CoreError>>;

    fn lyrics_search<'a>(
        &'a self,
        plugin_id: &'a str,
        input: LyricsSearchInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>>;

    fn egress_for(&self, plugin_id: &str) -> Option<(EgressClient, GrantToken)>;
}

/// Fail-closed [`ProviderGateway`] with zero active remote plugins (offline / pre-plugin boot).
#[derive(Debug, Default, Clone, Copy)]
pub struct OfflineProviderGateway;

macro_rules! offline_gateway_methods {
    ($($name:ident($in:ty) -> $out:ty;)*) => {$(
        fn $name<'a>(&'a self, _: &'a str, _: $in, _: CallCancel) -> BoxFuture<'a, Result<$out, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }
    )*};
}

impl ProviderGateway for OfflineProviderGateway {
    fn active_providers(&self) -> Vec<ProviderDescriptor> {
        Vec::new()
    }

    offline_gateway_methods! {
        search(SearchInput) -> SearchOutput;
        catalog_home(CatalogHomeInput) -> CatalogHomeOutput;
        catalog_album(CatalogAlbumInput) -> CatalogAlbumOutput;
        catalog_artist(CatalogArtistInput) -> CatalogArtistOutput;
        catalog_playlist(CatalogPlaylistInput) -> CatalogPlaylistOutput;
        candidates(CandidatesInput) -> CandidatesOutput;
        resolve(ResolveInput) -> ResolveOutput;
        lyrics(LyricsInput) -> LyricsOutput;
        lyrics_search(LyricsSearchInput) -> LyricsSearchOutput;
    }

    fn egress_for(&self, _plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
        None
    }
}
