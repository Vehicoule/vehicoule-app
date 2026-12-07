//! Shared [`ProviderGateway`] bridge over `vehicoule-plugins-host`'s in-process
//! `wasmi` [`PluginRuntime`], used by both `vehicoule-ffi` and `vehicoule-desktop`.
//!
//! All Wasm invocations execute on `tokio::task::spawn_blocking` so Tokio async
//! worker threads are never blocked during plugin execution.

use std::sync::Arc;

use serde::Serialize;
use serde::de::DeserializeOwned;
use vehicoule_core::contract::{
    CandidatesInput, CandidatesOutput, CatalogAlbumInput, CatalogAlbumOutput, CatalogArtistInput,
    CatalogArtistOutput, CatalogHomeInput, CatalogHomeOutput, CatalogPlaylistInput,
    CatalogPlaylistOutput, LyricsInput, LyricsOutput, LyricsSearchInput, LyricsSearchOutput,
    ResolveInput, ResolveOutput, SearchInput, SearchOutput,
};
use vehicoule_core::{BoxFuture, CoreError, ProviderDescriptor, ProviderGateway, Universe};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, GrantToken};
use vehicoule_plugins_host::{HostError, PluginRuntime, host_error_to_contract};

/// Bridges `vehicoule_core::ProviderGateway` to an in-process `wasmi` [`PluginRuntime`].
#[derive(Clone)]
pub struct PluginRuntimeGateway {
    plugins: Arc<PluginRuntime>,
    tokio: tokio::runtime::Handle,
}

impl PluginRuntimeGateway {
    pub fn new(plugins: Arc<PluginRuntime>, tokio: tokio::runtime::Handle) -> Self {
        Self { plugins, tokio }
    }

    fn invoke_async<'a, P, R>(
        &'a self,
        plugin_id: &'a str,
        method: &'static str,
        params: P,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<R, CoreError>>
    where
        P: Serialize + Send + 'static,
        R: DeserializeOwned + Send + 'static,
    {
        let plugins = Arc::clone(&self.plugins);
        let tokio_handle = self.tokio.clone();
        let plugin_id = plugin_id.to_string();
        Box::pin(async move {
            let res = tokio::task::spawn_blocking(move || {
                plugins.invoke::<P, R>(&plugin_id, method, &params, cancel, tokio_handle)
            })
            .await
            .map_err(|e| CoreError::Io(format!("plugin invoke task panicked: {e}")))?;
            res.map_err(map_host_error)
        })
    }
}

impl ProviderGateway for PluginRuntimeGateway {
    fn active_providers(&self) -> Vec<ProviderDescriptor> {
        self.plugins
            .active_entries()
            .into_iter()
            .map(|entry| ProviderDescriptor {
                id: entry.id,
                name: entry.name,
                version: entry.version,
                universes: entry
                    .universes
                    .iter()
                    .filter_map(|u| Universe::parse(u))
                    .collect(),
                capabilities: entry.capabilities,
            })
            .collect()
    }

    fn search<'a>(
        &'a self,
        plugin_id: &'a str,
        input: SearchInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
        match search_params(input) {
            Ok(params) => self.invoke_async(plugin_id, "search", params, cancel),
            Err(error) => Box::pin(async move { Err(error) }),
        }
    }

    fn catalog_home<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogHomeInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
        self.invoke_async(plugin_id, "catalogHome", input, cancel)
    }

    fn catalog_album<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogAlbumInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>> {
        self.invoke_async(plugin_id, "catalogAlbum", input, cancel)
    }

    fn catalog_artist<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogArtistInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>> {
        self.invoke_async(plugin_id, "catalogArtist", input, cancel)
    }

    fn catalog_playlist<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CatalogPlaylistInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>> {
        self.invoke_async(plugin_id, "catalogPlaylist", input, cancel)
    }

    fn candidates<'a>(
        &'a self,
        plugin_id: &'a str,
        input: CandidatesInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
        self.invoke_async(plugin_id, "candidates", input, cancel)
    }

    fn resolve<'a>(
        &'a self,
        plugin_id: &'a str,
        input: ResolveInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
        self.invoke_async(plugin_id, "resolve", input, cancel)
    }

    fn lyrics<'a>(
        &'a self,
        plugin_id: &'a str,
        input: LyricsInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<LyricsOutput, CoreError>> {
        self.invoke_async(plugin_id, "lyrics", input, cancel)
    }

    fn lyrics_search<'a>(
        &'a self,
        plugin_id: &'a str,
        input: LyricsSearchInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
        self.invoke_async(plugin_id, "lyricsSearch", input, cancel)
    }

    fn egress_for(&self, plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
        self.plugins.egress_and_grant_for(plugin_id)
    }
}

fn search_params(input: SearchInput) -> Result<serde_json::Value, CoreError> {
    let mut params =
        serde_json::to_value(input).map_err(|error| CoreError::InvalidInput(error.to_string()))?;
    // The pinned contract accepts absent optional search fields but rejects explicit null
    // for universe and kind. Preserve the shared DTO and normalize only its wire form.
    if let Some(fields) = params.as_object_mut() {
        fields.retain(|_, value| !value.is_null());
    }
    Ok(params)
}

/// Maps plugin host runtime errors into typed domain [`CoreError`] variants.
fn map_host_error(err: HostError) -> CoreError {
    match err {
        HostError::Revoked => CoreError::Revoked,
        HostError::Cancelled => CoreError::Egress(EgressError::Cancelled),
        HostError::NotInstalled(_) => CoreError::NoActiveProvider,
        HostError::PolicyDenied(detail) => CoreError::Egress(EgressError::PolicyDenied(detail)),
        HostError::Offline(detail) => CoreError::Egress(EgressError::Offline(detail)),
        HostError::UpstreamTimeout(detail) => {
            CoreError::Egress(EgressError::UpstreamTimeout(detail))
        }
        HostError::Timeout => CoreError::Egress(EgressError::DeadlineExceeded),
        other => CoreError::Provider(host_error_to_contract(&other)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn search_params_omit_unset_filters_before_guest_deserialization() {
        let wire = search_params(SearchInput {
            query: "Discovery".into(),
            universe: Some("music".into()),
            kind: None,
            limit: 10,
            locale: None,
        })
        .unwrap();
        assert!(wire.get("kind").is_none());
        let decoded: SearchInput = serde_json::from_value(wire).unwrap();
        assert_eq!(decoded.universe.as_deref(), Some("music"));
        assert_eq!(decoded.kind, None);
    }

    #[test]
    fn maps_host_errors_to_typed_core_errors() {
        assert!(matches!(
            map_host_error(HostError::Revoked),
            CoreError::Revoked
        ));
        assert!(matches!(
            map_host_error(HostError::Cancelled),
            CoreError::Egress(EgressError::Cancelled)
        ));
        assert!(matches!(
            map_host_error(HostError::NotInstalled("missing".into())),
            CoreError::NoActiveProvider
        ));
        assert!(matches!(
            map_host_error(HostError::Timeout),
            CoreError::Egress(EgressError::DeadlineExceeded)
        ));
        assert!(matches!(
            map_host_error(HostError::Offline("offline".into())),
            CoreError::Egress(EgressError::Offline(_))
        ));
    }

    #[test]
    fn empty_runtime_reports_zero_active_providers() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let plugins = Arc::new(PluginRuntime::new(vehicoule_plugins_host::Limits::default()));
        let gateway = PluginRuntimeGateway::new(plugins, rt.handle().clone());
        assert!(gateway.active_providers().is_empty());
        assert!(gateway.egress_for("org.vehicoule.ytm").is_none());
    }
}
