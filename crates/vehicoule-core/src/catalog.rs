//! Catalog & unified search service over Contract `1.1` plugins and local FTS5.
//!
//! Enforces the zero-matching fast path (`docs/PLAN.md` §2 & §5): when a catalog plugin
//! also provides `resolve-stream`, ingested tracks immediately receive both
//! `RefRole::Catalog` and `RefRole::Playback` references.

use std::collections::HashSet;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use vehicoule_contract::{
    CatalogAlbumInput, CatalogAlbumOutput, CatalogArtistInput, CatalogArtistOutput,
    CatalogHomeInput, CatalogHomeOutput, CatalogPlaylistInput, CatalogPlaylistOutput, CatalogTrack,
    LyricsSearchInput, SearchInput, SearchItem, TrackCandidate,
};
use vehicoule_egress::{CallCancel, EgressError};

use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::{ProviderDescriptor, ProviderGateway};
use crate::model::{MediaId, MediaItem, MediaKind, ProviderRef, RefRole, Universe};

/// Combined results from local FTS5 and active remote search / lyrics-search plugins.
#[derive(Debug, Clone)]
pub struct UnifiedSearchResults {
    pub query: String,
    pub local_items: Vec<MediaItem>,
    pub remote_items: Vec<MediaItem>,
    pub lyric_matches: Vec<(String, TrackCandidate)>,
}

/// High-level catalog & search facade backed by [`LibraryStore`] and [`ProviderGateway`].
#[derive(Clone)]
pub struct CatalogService {
    store: LibraryStore,
    gateway: Arc<dyn ProviderGateway>,
}

impl CatalogService {
    pub fn new(store: LibraryStore, gateway: Arc<dyn ProviderGateway>) -> Self {
        Self { store, gateway }
    }

    /// Runs a unified search across local FTS5, active `search` plugins, and (optionally)
    /// `lyrics-search` plugins.
    pub async fn search_unified(
        &self,
        query: &str,
        universe: Universe,
        limit: usize,
        include_lyrics_search: bool,
        cancel: CallCancel,
    ) -> Result<UnifiedSearchResults, CoreError> {
        let local_items = self.store.search_fts(query, Some(universe), limit)?;
        let providers = self.gateway.active_providers();
        let now_ms = now_epoch_ms();

        let mut remote_items = Vec::new();
        let mut seen_ids = HashSet::new();
        for provider in providers
            .iter()
            .filter(|p| p.supports_universe(universe) && p.has_capability("search"))
        {
            if cancel.is_cancelled() {
                return Err(CoreError::Egress(EgressError::Cancelled));
            }
            let input = SearchInput {
                query: query.to_string(),
                universe: Some(universe.as_str().to_string()),
                kind: None,
                limit,
                locale: None,
            };
            match self
                .gateway
                .search(&provider.id, input, cancel.clone())
                .await
            {
                Ok(output) => {
                    let direct_playback = provider.has_capability("resolve-stream");
                    for item in &output.items {
                        let ingested = self.ingest_search_item(
                            &provider.id,
                            universe,
                            direct_playback,
                            item,
                            now_ms,
                        )?;
                        if seen_ids.insert(ingested.id.clone()) {
                            remote_items.push(ingested);
                        }
                    }
                }
                Err(err @ (CoreError::Revoked | CoreError::Egress(EgressError::Cancelled))) => {
                    return Err(err);
                }
                Err(_) => {}
            }
        }

        let mut lyric_matches = Vec::new();
        if include_lyrics_search {
            for provider in providers
                .iter()
                .filter(|p| p.supports_universe(universe) && p.has_capability("lyrics-search"))
            {
                if cancel.is_cancelled() {
                    return Err(CoreError::Egress(EgressError::Cancelled));
                }
                let input = LyricsSearchInput {
                    lyric_query: query.to_string(),
                    limit: limit.min(10),
                };
                match self
                    .gateway
                    .lyrics_search(&provider.id, input, cancel.clone())
                    .await
                {
                    Ok(output) => {
                        for cand in output.candidates {
                            lyric_matches.push((provider.id.clone(), cand));
                        }
                    }
                    Err(err @ (CoreError::Revoked | CoreError::Egress(EgressError::Cancelled))) => {
                        return Err(err);
                    }
                    Err(_) => {}
                }
            }
        }

        Ok(UnifiedSearchResults {
            query: query.to_string(),
            local_items,
            remote_items,
            lyric_matches,
        })
    }

    /// Fetches Contract `1.1` `catalogHome` shelves from a specific or default catalog plugin.
    pub async fn catalog_home(
        &self,
        plugin_id: Option<&str>,
        universe: Universe,
        locale: Option<String>,
        continuation: Option<String>,
        cancel: CallCancel,
    ) -> Result<(String, CatalogHomeOutput), CoreError> {
        let provider = self.resolve_catalog_provider(plugin_id, universe)?;
        let out = self
            .gateway
            .catalog_home(
                &provider.id,
                CatalogHomeInput {
                    universe: Some(universe.as_str().to_string()),
                    locale,
                    continuation,
                },
                cancel,
            )
            .await?;
        Ok((provider.id, out))
    }

    /// Fetches Contract `1.1` `catalogAlbum` and ingests all tracks into [`LibraryStore`].
    pub async fn catalog_album(
        &self,
        plugin_id: Option<&str>,
        provider_album_id: &str,
        locale: Option<String>,
        cancel: CallCancel,
    ) -> Result<(CatalogAlbumOutput, Vec<MediaItem>), CoreError> {
        let provider = self.resolve_catalog_provider(plugin_id, Universe::Music)?;
        let out = self
            .gateway
            .catalog_album(
                &provider.id,
                CatalogAlbumInput {
                    provider_id: provider_album_id.to_string(),
                    locale,
                },
                cancel,
            )
            .await?;
        let now_ms = now_epoch_ms();
        let direct_playback = provider.has_capability("resolve-stream");
        let mut tracks = Vec::with_capacity(out.tracks.len());
        for track in &out.tracks {
            tracks.push(self.ingest_catalog_track(
                &provider.id,
                direct_playback,
                track,
                out.artwork_url.as_deref(),
                now_ms,
            )?);
        }
        Ok((out, tracks))
    }

    /// Fetches Contract `1.1` `catalogArtist` and ingests its top tracks into [`LibraryStore`].
    pub async fn catalog_artist(
        &self,
        plugin_id: Option<&str>,
        provider_artist_id: &str,
        locale: Option<String>,
        cancel: CallCancel,
    ) -> Result<(CatalogArtistOutput, Vec<MediaItem>), CoreError> {
        let provider = self.resolve_catalog_provider(plugin_id, Universe::Music)?;
        let out = self
            .gateway
            .catalog_artist(
                &provider.id,
                CatalogArtistInput {
                    provider_id: provider_artist_id.to_string(),
                    locale,
                },
                cancel,
            )
            .await?;
        let now_ms = now_epoch_ms();
        let direct_playback = provider.has_capability("resolve-stream");
        let mut top_tracks = Vec::with_capacity(out.top_tracks.len());
        for track in &out.top_tracks {
            top_tracks.push(self.ingest_catalog_track(
                &provider.id,
                direct_playback,
                track,
                None,
                now_ms,
            )?);
        }
        Ok((out, top_tracks))
    }

    /// Fetches Contract `1.1` `catalogPlaylist` and ingests its tracks into [`LibraryStore`].
    pub async fn catalog_playlist(
        &self,
        plugin_id: Option<&str>,
        provider_playlist_id: &str,
        locale: Option<String>,
        continuation: Option<String>,
        cancel: CallCancel,
    ) -> Result<(CatalogPlaylistOutput, Vec<MediaItem>), CoreError> {
        let provider = self.resolve_catalog_provider(plugin_id, Universe::Music)?;
        let out = self
            .gateway
            .catalog_playlist(
                &provider.id,
                CatalogPlaylistInput {
                    provider_id: provider_playlist_id.to_string(),
                    locale,
                    continuation,
                },
                cancel,
            )
            .await?;
        let now_ms = now_epoch_ms();
        let direct_playback = provider.has_capability("resolve-stream");
        let mut tracks = Vec::with_capacity(out.tracks.len());
        for track in &out.tracks {
            tracks.push(self.ingest_catalog_track(
                &provider.id,
                direct_playback,
                track,
                None,
                now_ms,
            )?);
        }
        Ok((out, tracks))
    }

    /// Ingests a [`CatalogTrack`] into SQLite, reusing any existing [`MediaId`] for that provider.
    /// When `supports_resolve_stream` is true, attaches both `RefRole::Catalog` and
    /// `RefRole::Playback` so playback resolves directly with zero matching overhead.
    pub fn ingest_catalog_track(
        &self,
        plugin_id: &str,
        supports_resolve_stream: bool,
        track: &CatalogTrack,
        fallback_artwork_url: Option<&str>,
        now_ms: i64,
    ) -> Result<MediaItem, CoreError> {
        let existing = match self.store.find_by_provider_ref(
            plugin_id,
            RefRole::Catalog,
            &track.provider_id,
        )? {
            Some(prev) => Some(prev),
            None => {
                self.store
                    .find_by_provider_ref(plugin_id, RefRole::Playback, &track.provider_id)?
            }
        };

        let (id, created_at_ms, liked, liked_at_ms) = match existing {
            Some(prev) => (prev.id, prev.created_at_ms, prev.liked, prev.liked_at_ms),
            None => (MediaId::new(), now_ms, false, None),
        };

        let artwork_url = track
            .artwork_url
            .clone()
            .or_else(|| fallback_artwork_url.map(str::to_string));
        let explicit = track
            .edition_hints
            .as_ref()
            .and_then(|h| h.explicit)
            .unwrap_or(false);

        let item = MediaItem {
            id: id.clone(),
            universe: Universe::Music,
            kind: MediaKind::Track,
            title: track.title.clone(),
            subtitle: None,
            artists: track.artists.clone(),
            album: track.album.clone(),
            album_id: track.album_id.clone(),
            track_number: track.track_number,
            disc_number: track.disc_number,
            duration_ms: track.duration_ms,
            isrc: track.isrc.clone(),
            artwork_plugin_id: artwork_url.as_ref().map(|_| plugin_id.to_string()),
            artwork_url,
            explicit,
            liked,
            liked_at_ms,
            created_at_ms,
            updated_at_ms: now_ms,
        };
        self.store.upsert_media_item(&item)?;
        self.attach_catalog_and_optional_playback_refs(
            &id,
            plugin_id,
            &track.provider_id,
            supports_resolve_stream,
            now_ms,
        )?;
        Ok(item)
    }

    /// Ingests a [`SearchItem`] into SQLite with the same zero-matching rule for playable tracks.
    pub fn ingest_search_item(
        &self,
        plugin_id: &str,
        universe: Universe,
        supports_resolve_stream: bool,
        search_item: &SearchItem,
        now_ms: i64,
    ) -> Result<MediaItem, CoreError> {
        let kind = MediaKind::parse(&search_item.kind).unwrap_or(MediaKind::Track);
        let existing = match self.store.find_by_provider_ref(
            plugin_id,
            RefRole::Catalog,
            &search_item.provider_id,
        )? {
            Some(prev) => Some(prev),
            None => self.store.find_by_provider_ref(
                plugin_id,
                RefRole::Playback,
                &search_item.provider_id,
            )?,
        };

        let (id, created_at_ms, liked, liked_at_ms) = match existing {
            Some(prev) => (prev.id, prev.created_at_ms, prev.liked, prev.liked_at_ms),
            None => (MediaId::new(), now_ms, false, None),
        };

        let explicit = search_item
            .edition_hints
            .as_ref()
            .and_then(|h| h.explicit)
            .unwrap_or(false);

        let item = MediaItem {
            id: id.clone(),
            universe,
            kind,
            title: search_item.title.clone(),
            subtitle: None,
            artists: search_item.artists.clone(),
            album: search_item.album.clone(),
            album_id: None,
            track_number: None,
            disc_number: None,
            duration_ms: search_item.duration_ms,
            isrc: search_item.isrc.clone(),
            artwork_plugin_id: search_item
                .artwork_url
                .as_ref()
                .map(|_| plugin_id.to_string()),
            artwork_url: search_item.artwork_url.clone(),
            explicit,
            liked,
            liked_at_ms,
            created_at_ms,
            updated_at_ms: now_ms,
        };
        self.store.upsert_media_item(&item)?;
        let attach_playback = supports_resolve_stream
            && matches!(
                kind,
                MediaKind::Track | MediaKind::Movie | MediaKind::Episode
            );
        self.attach_catalog_and_optional_playback_refs(
            &id,
            plugin_id,
            &search_item.provider_id,
            attach_playback,
            now_ms,
        )?;
        Ok(item)
    }

    fn attach_catalog_and_optional_playback_refs(
        &self,
        media_id: &MediaId,
        plugin_id: &str,
        provider_item_id: &str,
        attach_playback: bool,
        now_ms: i64,
    ) -> Result<(), CoreError> {
        self.store.attach_provider_ref(&ProviderRef {
            media_id: media_id.clone(),
            plugin_id: plugin_id.to_string(),
            role: RefRole::Catalog,
            provider_item_id: provider_item_id.to_string(),
            pinned_by_user: false,
            extra_json: None,
            updated_at_ms: now_ms,
        })?;
        if attach_playback {
            self.store.attach_provider_ref(&ProviderRef {
                media_id: media_id.clone(),
                plugin_id: plugin_id.to_string(),
                role: RefRole::Playback,
                provider_item_id: provider_item_id.to_string(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: now_ms,
            })?;
        }
        Ok(())
    }

    fn resolve_catalog_provider(
        &self,
        plugin_id: Option<&str>,
        universe: Universe,
    ) -> Result<ProviderDescriptor, CoreError> {
        let active = self.gateway.active_providers();
        if let Some(id) = plugin_id {
            return active
                .into_iter()
                .find(|p| p.id == id && p.has_capability("catalog"))
                .ok_or(CoreError::NoActiveProvider);
        }
        active
            .into_iter()
            .find(|p| p.supports_universe(universe) && p.has_capability("catalog"))
            .ok_or(CoreError::NoActiveProvider)
    }
}

fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::gateway::BoxFuture;
    use vehicoule_contract::{
        CandidatesInput, CandidatesOutput, LyricsInput, LyricsOutput, LyricsSearchOutput,
        ResolveInput, ResolveOutput, SearchOutput,
    };
    use vehicoule_egress::{EgressClient, GrantToken};

    struct StubGateway {
        providers: Vec<ProviderDescriptor>,
    }

    impl ProviderGateway for StubGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            self.providers.clone()
        }

        fn search<'a>(
            &'a self,
            _plugin_id: &'a str,
            input: SearchInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
            Box::pin(async move {
                Ok(SearchOutput {
                    query: input.query,
                    items: vec![SearchItem {
                        provider_id: "vid123".into(),
                        kind: "track".into(),
                        title: "Bohemian Rhapsody".into(),
                        artists: vec!["Queen".into()],
                        album: Some("A Night at the Opera".into()),
                        duration_ms: Some(355_000),
                        isrc: None,
                        artwork_url: None,
                        edition_hints: None,
                    }],
                })
            })
        }

        fn catalog_home<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: CatalogHomeInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
            Box::pin(async {
                Ok(CatalogHomeOutput {
                    shelves: vec![],
                    continuation: None,
                })
            })
        }

        fn catalog_album<'a>(
            &'a self,
            _plugin_id: &'a str,
            input: CatalogAlbumInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>> {
            Box::pin(async move {
                Ok(CatalogAlbumOutput {
                    provider_id: input.provider_id,
                    title: "Discovery".into(),
                    artists: vec!["Daft Punk".into()],
                    artist_ids: vec![],
                    year: Some(2001),
                    artwork_url: Some("https://example.invalid/art.jpg".into()),
                    description: None,
                    tracks: vec![CatalogTrack {
                        provider_id: "track-1".into(),
                        title: "One More Time".into(),
                        artists: vec!["Daft Punk".into()],
                        album: Some("Discovery".into()),
                        album_id: None,
                        track_number: Some(1),
                        disc_number: Some(1),
                        duration_ms: Some(320_000),
                        isrc: None,
                        artwork_url: None,
                        edition_hints: None,
                    }],
                })
            })
        }

        fn catalog_artist<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: CatalogArtistInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn catalog_playlist<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: CatalogPlaylistInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn candidates<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: CandidatesInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn resolve<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: ResolveInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn lyrics<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: LyricsInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<LyricsOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn lyrics_search<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: LyricsSearchInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn egress_for(&self, _plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
            None
        }
    }

    #[tokio::test]
    async fn zero_matching_fast_path_attaches_playback_ref_only_when_capable() {
        let store = LibraryStore::open_in_memory().unwrap();
        let gateway = Arc::new(StubGateway {
            providers: vec![
                ProviderDescriptor {
                    id: "org.vehicoule.ytm".into(),
                    name: "YouTube Music".into(),
                    version: "0.4.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["catalog".into(), "search".into(), "resolve-stream".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.catalog_only".into(),
                    name: "Catalog Only".into(),
                    version: "0.1.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["catalog".into()],
                },
            ],
        });
        let catalog = CatalogService::new(store.clone(), gateway);

        // YTM supports both catalog & resolve-stream -> Playback ref attached immediately.
        let (_, ytm_tracks) = catalog
            .catalog_album(Some("org.vehicoule.ytm"), "alb-1", None, CallCancel::new())
            .await
            .unwrap();
        let refs = store.refs_for_media(&ytm_tracks[0].id).unwrap();
        assert!(refs.iter().any(|r| r.role == RefRole::Catalog));
        assert!(refs.iter().any(|r| r.role == RefRole::Playback));

        // Catalog-only plugin -> Catalog ref only, no Playback ref (requires matcher later).
        let (_, cat_tracks) = catalog
            .catalog_album(
                Some("org.vehicoule.catalog_only"),
                "alb-1",
                None,
                CallCancel::new(),
            )
            .await
            .unwrap();
        let refs2 = store.refs_for_media(&cat_tracks[0].id).unwrap();
        assert!(refs2.iter().any(|r| r.role == RefRole::Catalog));
        assert!(!refs2.iter().any(|r| r.role == RefRole::Playback));
    }
}
