//! Catalog & unified search service over Contract `1.1` plugins and local FTS5.
//!
//! Enforces the zero-matching fast path (`docs/PLAN.md` §2 & §5): when a catalog plugin
//! also provides `resolve-stream`, ingested tracks immediately receive both
//! `RefRole::Catalog` and `RefRole::Playback` references.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use tokio::task::JoinSet;
use vehicoule_contract::{
    CatalogAlbumInput, CatalogAlbumOutput, CatalogArtistInput, CatalogArtistOutput,
    CatalogHomeInput, CatalogHomeOutput, CatalogPlaylistInput, CatalogPlaylistOutput, CatalogTrack,
    LyricsInput, LyricsOutput, LyricsSearchInput, SearchInput, SearchItem, TrackCandidate,
};
use vehicoule_egress::{CallCancel, EgressError};

use crate::db::{LibraryStore, encode_preview_url_extra};
use crate::error::CoreError;
use crate::gateway::{ProviderDescriptor, ProviderGateway};
use crate::model::{MediaId, MediaItem, MediaKind, RefRole, Universe};
use crate::snapshots::{HomeCatalogShelf, HomeSnapshot, SnapshotHub};

/// A provider result that becomes a library entry only when explicitly selected.
#[derive(Debug, Clone)]
pub struct RemoteSearchHit {
    pub plugin_id: String,
    pub provider_name: String,
    pub provider_id: String,
    pub item: MediaItem,
    pub preview_url: Option<String>,
}

/// A remote provider that failed during a unified search, with its display name for UI
/// attribution.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FailedProvider {
    pub plugin_id: String,
    pub name: String,
}

/// A lyric-search match from a remote provider, carrying provider attribution.
#[derive(Debug, Clone)]
pub struct LyricMatch {
    pub plugin_id: String,
    pub provider_name: String,
    pub candidate: TrackCandidate,
}

/// Combined results from local FTS5 and active remote search / lyrics-search plugins.
#[derive(Debug, Clone)]
pub struct UnifiedSearchResults {
    pub query: String,
    pub local_items: Vec<MediaItem>,
    pub remote_items: Vec<RemoteSearchHit>,
    pub lyric_matches: Vec<LyricMatch>,
    pub failed_providers: Vec<FailedProvider>,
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

    /// Runs a unified search concurrently across local FTS5, active `search` plugins, and
    /// (optionally) `lyrics-search` plugins, merging results in deterministic provider order.
    /// When `kind` is `Some(k)`, the hint is forwarded to remote plugins via `SearchInput.kind`,
    /// applied to the local FTS5 query, and enforced as a defense-in-depth post-filter on both
    /// local and remote results (plugins may ignore the hint).
    pub async fn search_unified(
        &self,
        query: &str,
        universe: Universe,
        kind: Option<MediaKind>,
        limit: usize,
        include_lyrics_search: bool,
        cancel: CallCancel,
    ) -> Result<UnifiedSearchResults, CoreError> {
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        let store_for_fts = self.store.clone();
        let fts_query = query.to_string();
        let cancel_for_fts = cancel.clone();
        let mut local_task = Some(tokio::task::spawn_blocking(move || {
            if cancel_for_fts.is_cancelled() {
                return Ok(Vec::new());
            }
            store_for_fts.search_fts(&fts_query, Some(universe), kind, limit)
        }));

        let providers = self.gateway.active_providers();
        let provider_names: HashMap<String, String> = providers
            .iter()
            .map(|p| {
                let name = if p.name.trim().is_empty() {
                    p.id.clone()
                } else {
                    p.name.clone()
                };
                (p.id.clone(), name)
            })
            .collect();
        let search_providers: Vec<String> = providers
            .iter()
            .filter(|p| p.supports_universe(universe) && p.has_capability("search"))
            .map(|p| p.id.clone())
            .collect();
        let lyric_providers: Vec<String> = if include_lyrics_search {
            providers
                .iter()
                .filter(|p| p.supports_universe(universe) && p.has_capability("lyrics-search"))
                .map(|p| p.id.clone())
                .collect()
        } else {
            Vec::new()
        };

        enum ProviderTaskResult {
            Search(usize, Result<Vec<SearchItem>, CoreError>),
            Lyrics(usize, Result<Vec<TrackCandidate>, CoreError>),
        }

        let mut tasks = JoinSet::new();
        for (idx, plugin_id) in search_providers.iter().cloned().enumerate() {
            let gateway = Arc::clone(&self.gateway);
            let input = SearchInput {
                query: query.to_string(),
                universe: Some(universe.as_str().to_string()),
                kind: kind.map(|k| k.as_str().to_string()),
                limit,
                locale: None,
            };
            let task_cancel = cancel.clone();
            tasks.spawn(async move {
                let res = gateway
                    .search(&plugin_id, input, task_cancel)
                    .await
                    .map(|out| out.items);
                ProviderTaskResult::Search(idx, res)
            });
        }
        for (idx, plugin_id) in lyric_providers.iter().cloned().enumerate() {
            let gateway = Arc::clone(&self.gateway);
            let input = LyricsSearchInput {
                lyric_query: query.to_string(),
                limit: limit.min(10),
            };
            let task_cancel = cancel.clone();
            tasks.spawn(async move {
                let res = gateway
                    .lyrics_search(&plugin_id, input, task_cancel)
                    .await
                    .map(|out| out.candidates);
                ProviderTaskResult::Lyrics(idx, res)
            });
        }

        let mut search_results: Vec<Option<Result<Vec<SearchItem>, CoreError>>> =
            (0..search_providers.len()).map(|_| None).collect();
        let mut lyric_results: Vec<Option<Result<Vec<TrackCandidate>, CoreError>>> =
            (0..lyric_providers.len()).map(|_| None).collect();
        let mut local_result: Option<Result<Vec<MediaItem>, CoreError>> = None;

        async fn drain_local_on_abort(
            local_task: Option<tokio::task::JoinHandle<Result<Vec<MediaItem>, CoreError>>>,
        ) {
            if let Some(handle) = local_task {
                handle.abort();
                let _ = tokio::time::timeout(Duration::from_millis(50), handle).await;
            }
        }

        loop {
            let next = tokio::select! {
                biased;
                _ = cancel.cancelled() => {
                    tasks.abort_all();
                    drain_local_on_abort(local_task.take()).await;
                    return Err(CoreError::Egress(EgressError::Cancelled));
                }
                res = async { local_task.as_mut().expect("checked").await }, if local_task.is_some() => {
                    local_task = None;
                    let items = res.map_err(|e| CoreError::Storage(format!("local search task panicked: {e}")))?;
                    local_result = Some(items);
                    continue;
                }
                res = tasks.join_next() => res,
            };
            let Some(joined) = next else {
                break;
            };
            match joined {
                Ok(ProviderTaskResult::Search(idx, res)) => {
                    if let Err(
                        err @ (CoreError::Revoked
                        | CoreError::Egress(EgressError::Revoked | EgressError::Cancelled)),
                    ) = &res
                    {
                        tasks.abort_all();
                        drain_local_on_abort(local_task.take()).await;
                        return Err(err.clone());
                    }
                    search_results[idx] = Some(res);
                }
                Ok(ProviderTaskResult::Lyrics(idx, res)) => {
                    if let Err(
                        err @ (CoreError::Revoked
                        | CoreError::Egress(EgressError::Revoked | EgressError::Cancelled)),
                    ) = &res
                    {
                        tasks.abort_all();
                        drain_local_on_abort(local_task.take()).await;
                        return Err(err.clone());
                    }
                    lyric_results[idx] = Some(res);
                }
                Err(_) => {}
            }
        }

        if cancel.is_cancelled() {
            drain_local_on_abort(local_task.take()).await;
            return Err(EgressError::Cancelled.into());
        }

        let local_items = match local_result {
            Some(res) => res?,
            None => local_task
                .take()
                .expect("local task still pending")
                .await
                .map_err(|e| CoreError::Storage(format!("local search task panicked: {e}")))??,
        };
        let local_ids: HashSet<MediaId> = local_items.iter().map(|item| item.id.clone()).collect();
        let now_ms = now_epoch_ms();

        let provider_name = |plugin_id: &str| -> String {
            provider_names
                .get(plugin_id)
                .cloned()
                .unwrap_or_else(|| plugin_id.to_string())
        };

        let mut failed_providers: Vec<FailedProvider> = Vec::new();
        let mut raw_hits = Vec::new();
        let mut seen_refs = HashSet::new();
        for (idx, plugin_id) in search_providers.iter().enumerate() {
            match search_results[idx].take() {
                Some(Ok(items)) => {
                    for item in items {
                        if let Some(item_kind) = MediaKind::parse(&item.kind)
                            && item_kind.universe() == universe
                            && seen_refs.insert((plugin_id.clone(), item.provider_id.clone()))
                        {
                            raw_hits.push((plugin_id.clone(), item_kind, item));
                        }
                    }
                }
                Some(Err(_)) | None => failed_providers.push(FailedProvider {
                    plugin_id: plugin_id.clone(),
                    name: provider_name(plugin_id),
                }),
            }
        }

        let store_for_dedup = self.store.clone();
        let provider_names_for_dedup = provider_names.clone();
        let remote_items =
            tokio::task::spawn_blocking(move || -> Result<Vec<RemoteSearchHit>, CoreError> {
                let mut hits = Vec::with_capacity(raw_hits.len());
                for (plugin_id, item_kind, item) in raw_hits {
                    if store_for_dedup
                        .find_by_provider_ref(&plugin_id, RefRole::Catalog, &item.provider_id)?
                        .is_some_and(|existing| local_ids.contains(&existing.id))
                    {
                        continue;
                    }
                    let media_item = search_media_item(&plugin_id, item_kind, &item, now_ms);
                    let name = provider_names_for_dedup
                        .get(&plugin_id)
                        .cloned()
                        .unwrap_or_else(|| plugin_id.clone());
                    hits.push(RemoteSearchHit {
                        plugin_id,
                        provider_name: name,
                        provider_id: item.provider_id,
                        item: media_item,
                        preview_url: None,
                    });
                }
                Ok(hits)
            })
            .await
            .map_err(|e| CoreError::Storage(format!("search dedup task panicked: {e}")))??;

        let mut lyric_matches = Vec::new();
        for (idx, plugin_id) in lyric_providers.iter().enumerate() {
            match lyric_results[idx].take() {
                Some(Ok(candidates)) => {
                    for cand in candidates {
                        lyric_matches.push(LyricMatch {
                            plugin_id: plugin_id.clone(),
                            provider_name: provider_name(plugin_id),
                            candidate: cand,
                        });
                    }
                }
                Some(Err(_)) | None => {
                    if !failed_providers.iter().any(|f| f.plugin_id == *plugin_id) {
                        failed_providers.push(FailedProvider {
                            plugin_id: plugin_id.clone(),
                            name: provider_name(plugin_id),
                        });
                    }
                }
            }
        }

        // Defense-in-depth: plugins may ignore the `kind` hint, so filter any mismatched
        // results post-hoc before returning.
        let (local_items, remote_items) = match kind {
            Some(k) => (
                local_items
                    .into_iter()
                    .filter(|item| item.kind == k)
                    .collect(),
                remote_items
                    .into_iter()
                    .filter(|hit| hit.item.kind == k)
                    .collect(),
            ),
            None => (local_items, remote_items),
        };

        if cancel.is_cancelled() {
            return Err(EgressError::Cancelled.into());
        }
        Ok(UnifiedSearchResults {
            query: query.to_string(),
            local_items,
            remote_items,
            lyric_matches,
            failed_providers,
        })
    }

    /// Fetches synced/plain lyrics for `input` from a specific or active `lyrics` plugin,
    /// falling back deterministically across active `lyrics` plugins when `plugin_id` is `None`.
    pub async fn fetch_lyrics(
        &self,
        plugin_id: Option<&str>,
        universe: Universe,
        input: LyricsInput,
        cancel: CallCancel,
    ) -> Result<(String, LyricsOutput), CoreError> {
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        let active = self.gateway.active_providers();
        let candidates: Vec<String> = if let Some(id) = plugin_id {
            active
                .into_iter()
                .filter(|p| p.id == id && p.has_capability("lyrics"))
                .map(|p| p.id)
                .collect()
        } else {
            active
                .into_iter()
                .filter(|p| p.supports_universe(universe) && p.has_capability("lyrics"))
                .map(|p| p.id)
                .collect()
        };
        if candidates.is_empty() {
            return Err(CoreError::NoActiveProvider);
        }

        let mut last_err: Option<CoreError> = None;
        for pid in candidates {
            if cancel.is_cancelled() {
                return Err(CoreError::Egress(EgressError::Cancelled));
            }
            match self
                .gateway
                .lyrics(&pid, input.clone(), cancel.clone())
                .await
            {
                Ok(output) => return Ok((pid, output)),
                Err(err @ CoreError::Egress(EgressError::Cancelled)) => return Err(err),
                Err(err) => {
                    if last_err.is_none() || matches!(last_err, Some(CoreError::NoMatch)) {
                        last_err = Some(err);
                    }
                }
            }
        }
        Err(last_err.unwrap_or(CoreError::NoMatch))
    }

    /// Convenience wrapper fetching lyrics directly for a stored [`MediaItem`].
    pub async fn lyrics_for_item(
        &self,
        item: &MediaItem,
        plugin_id: Option<&str>,
        cancel: CallCancel,
    ) -> Result<(String, LyricsOutput), CoreError> {
        self.fetch_lyrics(
            plugin_id,
            item.universe,
            LyricsInput {
                title: item.title.clone(),
                artists: item.artists.clone(),
                album: item.album.clone(),
                duration_ms: item.duration_ms,
                isrc: item.isrc.clone(),
            },
            cancel,
        )
        .await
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

    /// Collects Contract `1.1` `catalogHome` shelves concurrently across all active `catalog`
    /// plugins supporting `universe`, preserving each shelf's originating `plugin_id` and
    /// deterministic provider ordering.
    ///
    /// Local-first & fault-tolerant: returns an empty list when no catalog plugins are active,
    /// skips individual providers that are offline, revoked, or fail transiently, and aborts
    /// immediately if `cancel` is triggered.
    pub async fn collect_home_shelves(
        &self,
        universe: Universe,
        locale: Option<String>,
        cancel: CallCancel,
    ) -> Result<Vec<HomeCatalogShelf>, CoreError> {
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        let catalog_providers: Vec<String> = self
            .gateway
            .active_providers()
            .into_iter()
            .filter(|p| p.supports_universe(universe) && p.has_capability("catalog"))
            .map(|p| p.id)
            .collect();
        if catalog_providers.is_empty() {
            return Ok(Vec::new());
        }

        let mut tasks = JoinSet::new();
        for (idx, plugin_id) in catalog_providers.iter().cloned().enumerate() {
            let gateway = Arc::clone(&self.gateway);
            let input = CatalogHomeInput {
                universe: Some(universe.as_str().to_string()),
                locale: locale.clone(),
                continuation: None,
            };
            let task_cancel = cancel.clone();
            tasks.spawn(async move {
                let res = gateway.catalog_home(&plugin_id, input, task_cancel).await;
                (idx, plugin_id, res)
            });
        }

        let mut ordered: Vec<Vec<HomeCatalogShelf>> =
            (0..catalog_providers.len()).map(|_| Vec::new()).collect();
        loop {
            let next = tokio::select! {
                biased;
                _ = cancel.cancelled() => {
                    tasks.abort_all();
                    return Err(CoreError::Egress(EgressError::Cancelled));
                }
                res = tasks.join_next() => res,
            };
            let Some(joined) = next else {
                break;
            };
            match joined {
                Ok((idx, plugin_id, Ok(output))) => {
                    ordered[idx] = output
                        .shelves
                        .into_iter()
                        .map(|shelf| HomeCatalogShelf {
                            plugin_id: plugin_id.clone(),
                            shelf,
                        })
                        .collect();
                }
                Ok((_, _, Err(CoreError::Egress(EgressError::Cancelled)))) => {
                    tasks.abort_all();
                    return Err(CoreError::Egress(EgressError::Cancelled));
                }
                Ok((_, _, Err(_))) | Err(_) => {}
            }
        }
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        Ok(ordered.into_iter().flatten().collect())
    }

    /// Rebuilds and publishes [`HomeSnapshot`] combining SQLite local sections with shelves
    /// collected from active `catalog` plugins for `universe`.
    ///
    /// Atomically cancels any prior in-flight Home refresh and reserves the Home snapshot
    /// generation before invoking remote plugins so a slow earlier refresh cannot overwrite
    /// a newer universe switch or refresh.
    pub async fn refresh_home(
        &self,
        snapshots: &SnapshotHub,
        universe: Universe,
        locale: Option<String>,
        cancel: CallCancel,
    ) -> Result<HomeSnapshot, CoreError> {
        if cancel.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        let (version, token) = snapshots.begin_home_refresh(Some(cancel));
        let shelves = self
            .collect_home_shelves(universe, locale, token.clone())
            .await?;
        if token.is_cancelled() {
            return Err(CoreError::Egress(EgressError::Cancelled));
        }
        snapshots
            .finish_home_refresh(version, &self.store, universe, shelves)
            .await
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

    /// Atomically ingests a [`CatalogTrack`] into SQLite inside a single `BEGIN IMMEDIATE`
    /// transaction, reusing any existing [`MediaId`] for that provider.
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
        self.ingest_catalog_track_with_preview(
            plugin_id,
            supports_resolve_stream,
            track,
            fallback_artwork_url,
            None,
            now_ms,
        )
    }

    /// Variant of [`Self::ingest_catalog_track`] that also persists an optional catalog
    /// `preview_url` in `RefRole::Catalog`'s `extra_json` for acoustic verification.
    pub fn ingest_catalog_track_with_preview(
        &self,
        plugin_id: &str,
        supports_resolve_stream: bool,
        track: &CatalogTrack,
        fallback_artwork_url: Option<&str>,
        preview_url: Option<&str>,
        now_ms: i64,
    ) -> Result<MediaItem, CoreError> {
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
            id: MediaId::new(),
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
            liked: false,
            liked_at_ms: None,
            created_at_ms: now_ms,
            updated_at_ms: now_ms,
        };
        let extra = preview_url.and_then(encode_preview_url_extra);
        self.store.ingest_provider_item_with_extra(
            plugin_id,
            &track.provider_id,
            supports_resolve_stream,
            extra.as_deref(),
            item,
        )
    }

    /// Materializes a selected discovery with the active provider's current capabilities.
    pub fn save_search_hit(&self, hit: RemoteSearchHit) -> Result<MediaItem, CoreError> {
        let RemoteSearchHit {
            plugin_id,
            provider_name: _,
            provider_id,
            mut item,
            preview_url,
        } = hit;
        let provider = self
            .gateway
            .active_providers()
            .into_iter()
            .find(|provider| {
                provider.id == plugin_id
                    && provider.supports_universe(item.universe)
                    && provider.has_capability("search")
            })
            .ok_or(CoreError::NoActiveProvider)?;
        let attach_playback = provider.has_capability("resolve-stream")
            && matches!(
                item.kind,
                MediaKind::Track | MediaKind::Movie | MediaKind::Episode
            );
        item.id = MediaId::new();
        item.liked = false;
        item.liked_at_ms = None;
        item.artwork_plugin_id = item.artwork_url.as_ref().map(|_| plugin_id.clone());
        item.created_at_ms = now_epoch_ms();
        item.updated_at_ms = item.created_at_ms;
        let extra = preview_url.as_deref().and_then(encode_preview_url_extra);
        self.store.ingest_provider_item_with_extra(
            &plugin_id,
            &provider_id,
            attach_playback,
            extra.as_deref(),
            item,
        )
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
                .find(|p| {
                    p.id == id && p.supports_universe(universe) && p.has_capability("catalog")
                })
                .ok_or(CoreError::NoActiveProvider);
        }
        active
            .into_iter()
            .find(|p| p.supports_universe(universe) && p.has_capability("catalog"))
            .ok_or(CoreError::NoActiveProvider)
    }
}

fn search_media_item(
    plugin_id: &str,
    kind: MediaKind,
    search_item: &SearchItem,
    now_ms: i64,
) -> MediaItem {
    let explicit = search_item
        .edition_hints
        .as_ref()
        .and_then(|h| h.explicit)
        .unwrap_or(false);

    MediaItem {
        id: MediaId::new(),
        universe: kind.universe(),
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
        liked: false,
        liked_at_ms: None,
        created_at_ms: now_ms,
        updated_at_ms: now_ms,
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
    use crate::model::{PlaybackProgress, ProviderRef, RefRole};
    use vehicoule_contract::{
        CandidatesInput, CandidatesOutput, CatalogShelf, LyricsInput, LyricsOutput,
        LyricsSearchOutput, ResolveInput, ResolveOutput, SearchOutput,
    };
    use vehicoule_egress::{EgressClient, GrantToken};

    struct StubGateway {
        providers: Vec<ProviderDescriptor>,
        failing_search_plugins: Vec<String>,
        failing_home_plugins: Vec<String>,
        home_title_from_plugin: bool,
        home_gate: Option<(tokio::sync::watch::Sender<bool>, Arc<tokio::sync::Notify>)>,
    }

    impl StubGateway {
        fn with_providers(providers: Vec<ProviderDescriptor>) -> Self {
            Self {
                providers,
                failing_search_plugins: Vec::new(),
                failing_home_plugins: Vec::new(),
                home_title_from_plugin: false,
                home_gate: None,
            }
        }
    }

    impl ProviderGateway for StubGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            self.providers.clone()
        }

        fn search<'a>(
            &'a self,
            plugin_id: &'a str,
            input: SearchInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
            let should_fail = self.failing_search_plugins.iter().any(|id| id == plugin_id);
            let plugin_id = plugin_id.to_string();
            Box::pin(async move {
                if should_fail {
                    return Err(CoreError::Io("simulated provider outage".into()));
                }
                let item = SearchItem {
                    provider_id: format!("vid-{}", plugin_id),
                    kind: "track".into(),
                    title: "Bohemian Rhapsody".into(),
                    artists: vec!["Queen".into()],
                    album: Some("A Night at the Opera".into()),
                    duration_ms: Some(355_000),
                    isrc: None,
                    artwork_url: None,
                    edition_hints: None,
                };
                // A malformed hit must not shadow a later valid hit with the same ID.
                let mut unknown = item.clone();
                unknown.kind = "unsupported".into();
                let mut video = item.clone();
                video.kind = "episode".into();
                video.provider_id.push_str("-episode");
                let mut book = item.clone();
                book.kind = "manga".into();
                Ok(SearchOutput {
                    query: input.query,
                    items: vec![unknown, video, item.clone(), item, book],
                })
            })
        }

        fn catalog_home<'a>(
            &'a self,
            plugin_id: &'a str,
            _input: CatalogHomeInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
            let pid = plugin_id.to_string();
            let should_fail = self.failing_home_plugins.iter().any(|id| id == plugin_id);
            let title_from_plugin = self.home_title_from_plugin;
            let gate = self.home_gate.as_ref().map(|(started, release)| {
                let _ = started.send(true);
                Arc::clone(release)
            });
            Box::pin(async move {
                if let Some(release) = gate {
                    release.notified().await;
                }
                if should_fail {
                    return Err(CoreError::Egress(EgressError::Offline("offline".into())));
                }
                if title_from_plugin {
                    return Ok(CatalogHomeOutput {
                        shelves: vec![CatalogShelf {
                            id: Some(format!("shelf-{pid}")),
                            title: format!("From {pid}"),
                            subtitle: None,
                            items: Vec::new(),
                        }],
                        continuation: None,
                    });
                }
                Ok(CatalogHomeOutput {
                    shelves: vec![vehicoule_contract::CatalogShelf {
                        id: Some("shelf-quick".into()),
                        title: "Quick Picks".into(),
                        subtitle: None,
                        items: vec![vehicoule_contract::CatalogItemRef {
                            provider_id: "vid-home-1".into(),
                            kind: "track".into(),
                            title: "Aerodynamic".into(),
                            subtitle: Some("Daft Punk".into()),
                            artwork_url: None,
                            explicit: None,
                        }],
                    }],
                    continuation: Some("next-token".into()),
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
            input: CatalogArtistInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>> {
            Box::pin(async move {
                Ok(CatalogArtistOutput {
                    provider_id: input.provider_id,
                    name: "Daft Punk".into(),
                    artwork_url: None,
                    description: None,
                    top_tracks: vec![CatalogTrack {
                        provider_id: "artist-top-1".into(),
                        title: "Get Lucky".into(),
                        artists: vec!["Daft Punk".into()],
                        album: Some("Random Access Memories".into()),
                        album_id: None,
                        track_number: Some(8),
                        disc_number: Some(1),
                        duration_ms: Some(369_000),
                        isrc: None,
                        artwork_url: None,
                        edition_hints: None,
                    }],
                    shelves: vec![],
                })
            })
        }

        fn catalog_playlist<'a>(
            &'a self,
            _plugin_id: &'a str,
            input: CatalogPlaylistInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>> {
            Box::pin(async move {
                Ok(CatalogPlaylistOutput {
                    provider_id: input.provider_id,
                    title: "French Touch".into(),
                    author: Some("Curator".into()),
                    artwork_url: None,
                    description: None,
                    track_count: Some(1),
                    tracks: vec![CatalogTrack {
                        provider_id: "pl-track-1".into(),
                        title: "Music Sounds Better With You".into(),
                        artists: vec!["Stardust".into()],
                        album: None,
                        album_id: None,
                        track_number: None,
                        disc_number: None,
                        duration_ms: Some(261_000),
                        isrc: None,
                        artwork_url: None,
                        edition_hints: None,
                    }],
                    continuation: None,
                })
            })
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
            input: LyricsSearchInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
            Box::pin(async move {
                Ok(LyricsSearchOutput {
                    query: input.lyric_query,
                    candidates: vec![TrackCandidate {
                        provider_id: "lrc-1".into(),
                        title: "Bohemian Rhapsody".into(),
                        artists: vec!["Queen".into()],
                        album: Some("A Night at the Opera".into()),
                        duration_ms: Some(355_000),
                        isrc: None,
                        artwork_url: None,
                        edition_hints: vehicoule_contract::EditionHints::default(),
                    }],
                })
            })
        }

        fn egress_for(&self, _plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
            None
        }
    }

    #[tokio::test]
    async fn media_identity_survives_provider_collisions_across_universes() {
        let store = LibraryStore::open_in_memory().unwrap();
        let catalog = CatalogService::new(
            store.clone(),
            Arc::new(StubGateway::with_providers(vec![ProviderDescriptor {
                id: "multi".into(),
                name: "Multi".into(),
                version: "1".into(),
                universes: vec![Universe::Music, Universe::Books, Universe::Video],
                capabilities: vec!["search".into(), "resolve-stream".into()],
            }])),
        );
        for (universe, kind) in [
            (Universe::Books, MediaKind::Comic),
            (Universe::Video, MediaKind::Episode),
            (Universe::Music, MediaKind::Track),
        ] {
            let hits = catalog
                .search_unified("Bohemian", universe, None, 10, false, CallCancel::new())
                .await
                .unwrap()
                .remote_items;
            assert_eq!(hits.len(), 1);
            let hit = hits.into_iter().next().unwrap();
            assert_eq!(hit.item.kind, kind);
            let result = catalog.save_search_hit(hit);
            if universe == Universe::Music {
                assert!(matches!(result, Err(CoreError::InvalidInput(_))));
            } else {
                let item = result.unwrap();
                assert_eq!(
                    store
                        .refs_for_media(&item.id)
                        .unwrap()
                        .iter()
                        .any(|r| r.role == RefRole::Playback),
                    universe == Universe::Video
                );
            }
        }
        let book = store
            .find_by_provider_ref("multi", RefRole::Catalog, "vid-multi")
            .unwrap()
            .unwrap();
        assert_eq!(book.kind, MediaKind::Comic);
        assert!(
            store
                .search_fts("Bohemian", Some(Universe::Music), None, 10)
                .unwrap()
                .is_empty()
        );
    }

    #[tokio::test]
    async fn zero_matching_fast_path_attaches_playback_ref_only_when_capable() {
        let store = LibraryStore::open_in_memory().unwrap();
        let gateway = Arc::new(StubGateway::with_providers(vec![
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
        ]));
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

    #[tokio::test]
    async fn search_unified_merges_local_remote_and_lyric_matches_with_dedup() {
        let store = LibraryStore::open_in_memory().unwrap();
        store
            .upsert_media_item(&MediaItem {
                id: MediaId("local-bohemian".into()),
                universe: Universe::Music,
                kind: MediaKind::Track,
                title: "Bohemian Rhapsody (Local)".into(),
                subtitle: None,
                artists: vec!["Queen".into()],
                album: None,
                album_id: None,
                track_number: None,
                disc_number: None,
                duration_ms: Some(355_000),
                isrc: None,
                artwork_url: None,
                artwork_plugin_id: None,
                explicit: false,
                liked: false,
                liked_at_ms: None,
                created_at_ms: 1,
                updated_at_ms: 1,
            })
            .unwrap();

        let gateway = Arc::new(StubGateway::with_providers(vec![
            ProviderDescriptor {
                id: "org.vehicoule.ytm".into(),
                name: "YTM".into(),
                version: "0.4.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec!["search".into(), "resolve-stream".into()],
            },
            ProviderDescriptor {
                id: "org.vehicoule.lrclib".into(),
                name: "LRCLIB".into(),
                version: "0.2.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec!["lyrics-search".into()],
            },
        ]));
        let catalog = CatalogService::new(store, gateway);

        let res = catalog
            .search_unified(
                "Bohemian",
                Universe::Music,
                None,
                10,
                true,
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(res.local_items.len(), 1);
        assert_eq!(res.local_items[0].id.as_str(), "local-bohemian");
        // Duplicate SearchItem returned by provider must be deduplicated into 1 remote item.
        assert_eq!(res.remote_items.len(), 1);
        assert_eq!(res.lyric_matches.len(), 1);
        assert_eq!(res.lyric_matches[0].plugin_id, "org.vehicoule.lrclib");

        let repeated = catalog
            .search_unified(
                "Bohemian",
                Universe::Music,
                None,
                10,
                false,
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(repeated.local_items.len(), 1);
        assert_eq!(repeated.remote_items.len(), 1);

        let saved = catalog
            .save_search_hit(repeated.remote_items.into_iter().next().unwrap())
            .unwrap();
        let after_save = catalog
            .search_unified(
                "Bohemian",
                Universe::Music,
                None,
                10,
                false,
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert!(
            after_save
                .local_items
                .iter()
                .any(|item| item.id == saved.id)
        );
        assert!(after_save.remote_items.is_empty());
    }

    #[tokio::test]
    async fn catalog_home_artist_and_playlist_ingest_tracks() {
        let store = LibraryStore::open_in_memory().unwrap();
        let gateway = Arc::new(StubGateway::with_providers(vec![ProviderDescriptor {
            id: "org.vehicoule.ytm".into(),
            name: "YTM".into(),
            version: "0.4.0".into(),
            universes: vec![Universe::Music],
            capabilities: vec!["catalog".into(), "resolve-stream".into()],
        }]));
        let catalog = CatalogService::new(store.clone(), gateway);

        assert!(matches!(
            catalog
                .catalog_home(
                    Some("org.vehicoule.ytm"),
                    Universe::Video,
                    None,
                    None,
                    CallCancel::new()
                )
                .await,
            Err(CoreError::NoActiveProvider)
        ));
        let (plugin_id, home) = catalog
            .catalog_home(None, Universe::Music, None, None, CallCancel::new())
            .await
            .unwrap();
        assert_eq!(plugin_id, "org.vehicoule.ytm");
        assert_eq!(home.shelves.len(), 1);
        assert_eq!(home.continuation.as_deref(), Some("next-token"));

        let (artist, top_tracks) = catalog
            .catalog_artist(None, "artist-dp", None, CallCancel::new())
            .await
            .unwrap();
        assert_eq!(artist.name, "Daft Punk");
        assert_eq!(top_tracks.len(), 1);
        let artist_refs = store.refs_for_media(&top_tracks[0].id).unwrap();
        assert!(artist_refs.iter().any(|r| r.role == RefRole::Playback));

        let (playlist, pl_tracks) = catalog
            .catalog_playlist(None, "pl-ft", None, None, CallCancel::new())
            .await
            .unwrap();
        assert_eq!(playlist.title, "French Touch");
        assert_eq!(pl_tracks.len(), 1);
        let pl_refs = store.refs_for_media(&pl_tracks[0].id).unwrap();
        assert!(pl_refs.iter().any(|r| r.role == RefRole::Playback));
    }

    #[tokio::test]
    async fn search_unified_resilient_to_partial_provider_failure() {
        let store = LibraryStore::open_in_memory().unwrap();
        let gateway = Arc::new(StubGateway {
            failing_search_plugins: vec!["org.vehicoule.broken".into()],
            ..StubGateway::with_providers(vec![
                ProviderDescriptor {
                    id: "org.vehicoule.broken".into(),
                    name: "Broken".into(),
                    version: "0.1.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["search".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.healthy".into(),
                    name: "Healthy".into(),
                    version: "0.1.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["search".into(), "resolve-stream".into()],
                },
            ])
        });
        let catalog = CatalogService::new(store, gateway);

        let res = catalog
            .search_unified("Queen", Universe::Music, None, 10, false, CallCancel::new())
            .await
            .unwrap();
        assert_eq!(res.remote_items.len(), 1);
        assert_eq!(res.remote_items[0].item.title, "Bohemian Rhapsody");
        assert_eq!(
            res.failed_providers,
            [FailedProvider {
                plugin_id: "org.vehicoule.broken".into(),
                name: "Broken".into(),
            }]
        );
    }

    #[tokio::test]
    async fn catalog_returns_no_active_provider_when_none_installed() {
        let store = LibraryStore::open_in_memory().unwrap();
        let gateway = Arc::new(StubGateway::with_providers(vec![]));
        let catalog = CatalogService::new(store, gateway);

        let err = catalog
            .catalog_home(None, Universe::Music, None, None, CallCancel::new())
            .await
            .unwrap_err();
        assert!(matches!(err, CoreError::NoActiveProvider));
    }

    #[test]
    fn concurrent_ingestion_returns_single_media_id_and_preserves_user_state() {
        use std::path::PathBuf;
        use std::sync::Barrier;
        use std::thread;

        use uuid::Uuid;

        struct TempDirGuard(PathBuf);
        impl Drop for TempDirGuard {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }

        let dir = TempDirGuard(
            std::env::temp_dir().join(format!("vehicoule-catalog-race-{}", Uuid::new_v4())),
        );
        let db_path = dir.0.join("library.sqlite");
        let root_store = LibraryStore::open(&db_path).expect("open wal store");

        let track = CatalogTrack {
            provider_id: "ytm-atomic-track".into(),
            title: "Instant Crush".into(),
            artists: vec!["Daft Punk".into()],
            album: Some("Random Access Memories".into()),
            album_id: Some("alb-ram".into()),
            track_number: Some(5),
            disc_number: Some(1),
            duration_ms: Some(337_000),
            isrc: Some("USQX91300105".into()),
            artwork_url: None,
            edition_hints: None,
        };
        let search_item = SearchItem {
            provider_id: "ytm-atomic-track".into(),
            kind: "track".into(),
            title: "Instant Crush".into(),
            artists: vec!["Daft Punk".into()],
            album: Some("Random Access Memories".into()),
            duration_ms: Some(337_000),
            isrc: None,
            artwork_url: None,
            edition_hints: None,
        };

        // Wave 1: 8 independent SQLite connections racing to ingest the exact same track.
        let workers = 8usize;
        let barrier = Arc::new(Barrier::new(workers));
        let mut handles = Vec::with_capacity(workers);
        for i in 0..workers {
            let path = db_path.clone();
            let bar = Arc::clone(&barrier);
            let tr = track.clone();
            let si = search_item.clone();
            handles.push(thread::spawn(move || {
                let store = LibraryStore::open(&path).expect("worker open wal store");
                let gateway = Arc::new(StubGateway::with_providers(vec![ProviderDescriptor {
                    id: "org.vehicoule.ytm".into(),
                    name: "YTM".into(),
                    version: "0.4.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["search".into(), "resolve-stream".into()],
                }]));
                let catalog = CatalogService::new(store, gateway);
                bar.wait();
                if i % 2 == 0 {
                    catalog
                        .ingest_catalog_track(
                            "org.vehicoule.ytm",
                            true,
                            &tr,
                            None,
                            1_000 + i as i64,
                        )
                        .expect("ingest catalog track")
                        .id
                } else {
                    catalog
                        .save_search_hit(RemoteSearchHit {
                            plugin_id: "org.vehicoule.ytm".into(),
                            provider_name: "YTM".into(),
                            provider_id: si.provider_id.clone(),
                            item: search_media_item(
                                "org.vehicoule.ytm",
                                MediaKind::Track,
                                &si,
                                1_000 + i as i64,
                            ),
                            preview_url: None,
                        })
                        .expect("ingest search item")
                        .id
                }
            }));
        }

        let ids: Vec<MediaId> = handles
            .into_iter()
            .map(|h| h.join().expect("worker panicked"))
            .collect();
        let canonical_id = ids[0].clone();
        assert!(
            ids.iter().all(|id| id == &canonical_id),
            "all concurrent ingestions must resolve to one canonical MediaId: {ids:?}"
        );

        // Attach user state (like + playback progress) to the canonical MediaId.
        root_store.set_liked(&canonical_id, true, 2_000).unwrap();
        root_store
            .upsert_progress(&PlaybackProgress {
                media_id: canonical_id.clone(),
                position_ms: 95_000,
                duration_ms: Some(337_000),
                completed: false,
                updated_at_ms: 2_100,
            })
            .unwrap();

        // Wave 2: re-ingest concurrently and verify user likes, progress, and ID survive intact.
        let barrier2 = Arc::new(Barrier::new(workers));
        let mut handles2 = Vec::with_capacity(workers);
        for i in 0..workers {
            let path = db_path.clone();
            let bar = Arc::clone(&barrier2);
            let tr = track.clone();
            handles2.push(thread::spawn(move || {
                let store = LibraryStore::open(&path).expect("worker open wal store");
                let gateway = Arc::new(StubGateway::with_providers(vec![]));
                let catalog = CatalogService::new(store, gateway);
                bar.wait();
                catalog
                    .ingest_catalog_track("org.vehicoule.ytm", true, &tr, None, 3_000 + i as i64)
                    .expect("re-ingest catalog track")
            }));
        }
        for h in handles2 {
            let item = h.join().expect("wave 2 worker panicked");
            assert_eq!(item.id, canonical_id);
            assert!(item.liked, "re-ingestion must preserve liked state");
        }

        let stored = root_store.get_media_item(&canonical_id).unwrap().unwrap();
        assert!(stored.liked);
        let prog = root_store.recent_progress(Universe::Music, 10).unwrap();
        assert_eq!(prog.len(), 1);
        assert_eq!(prog[0].0.id, canonical_id);
        assert_eq!(prog[0].1.position_ms, 95_000);
        assert_eq!(
            root_store
                .search_fts("Instant Crush", Some(Universe::Music), None, 10)
                .unwrap()
                .len(),
            1
        );
    }

    #[test]
    fn non_explicit_attach_provider_ref_does_not_rebind_existing_media_id() {
        let store = LibraryStore::open_in_memory().unwrap();
        let make_item = |title: &str| MediaItem {
            id: MediaId::new(),
            universe: Universe::Music,
            kind: MediaKind::Track,
            title: title.into(),
            subtitle: None,
            artists: vec![],
            album: None,
            album_id: None,
            track_number: None,
            disc_number: None,
            duration_ms: None,
            isrc: None,
            artwork_url: None,
            artwork_plugin_id: None,
            explicit: false,
            liked: false,
            liked_at_ms: None,
            created_at_ms: 1_000,
            updated_at_ms: 1_000,
        };

        let original = make_item("Original");
        let interloper = make_item("Interloper");
        store.upsert_media_item(&original).unwrap();
        store.upsert_media_item(&interloper).unwrap();

        store
            .attach_provider_ref(&ProviderRef {
                media_id: original.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Catalog,
                provider_item_id: "ytm-shared".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 1_100,
            })
            .unwrap();
        store
            .attach_provider_ref(&ProviderRef {
                media_id: interloper.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Catalog,
                provider_item_id: "ytm-shared".into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 1_200,
            })
            .unwrap();

        let resolved = store
            .find_by_provider_ref("org.vehicoule.ytm", RefRole::Catalog, "ytm-shared")
            .unwrap()
            .expect("provider ref exists");
        assert_eq!(resolved.id, original.id);
    }

    #[tokio::test]
    async fn collect_home_shelves_aggregates_healthy_providers_and_degrades_offline_cleanly() {
        let store = LibraryStore::open_in_memory().unwrap();
        let gw = Arc::new(StubGateway {
            failing_home_plugins: vec!["org.vehicoule.offline".into()],
            home_title_from_plugin: true,
            ..StubGateway::with_providers(vec![
                ProviderDescriptor {
                    id: "org.vehicoule.offline".into(),
                    name: "Offline".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["catalog".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.ytm".into(),
                    name: "YTM".into(),
                    version: "0.4.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["catalog".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.books".into(),
                    name: "Books".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Books],
                    capabilities: vec!["catalog".into()],
                },
            ])
        });
        let svc = CatalogService::new(store, gw);
        let hub = SnapshotHub::new();

        let snap = svc
            .refresh_home(&hub, Universe::Music, None, CallCancel::new())
            .await
            .unwrap();
        assert_eq!(snap.catalog_shelves.len(), 1);
        assert_eq!(snap.catalog_shelves[0].plugin_id, "org.vehicoule.ytm");
        assert_eq!(
            snap.catalog_shelves[0].shelf.title,
            "From org.vehicoule.ytm"
        );

        // Universe with no active catalog providers degrades cleanly to empty shelves.
        let video = svc
            .refresh_home(&hub, Universe::Video, None, CallCancel::new())
            .await
            .unwrap();
        assert!(video.catalog_shelves.is_empty());
    }

    #[tokio::test]
    async fn refresh_home_fences_slow_catalog_call_against_newer_universe_switch() {
        use tokio::sync::{Notify, watch};

        let (started_tx, mut started_rx) = watch::channel(false);
        let release = Arc::new(Notify::new());
        let store = LibraryStore::open_in_memory().unwrap();
        let svc = CatalogService::new(
            store,
            Arc::new(StubGateway {
                home_title_from_plugin: true,
                home_gate: Some((started_tx, Arc::clone(&release))),
                ..StubGateway::with_providers(vec![ProviderDescriptor {
                    id: "org.vehicoule.slow".into(),
                    name: "Slow".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["catalog".into()],
                }])
            }),
        );
        let hub = SnapshotHub::new();

        let svc_music = svc.clone();
        let hub_music = hub.clone();
        let slow_music = tokio::spawn(async move {
            svc_music
                .refresh_home(&hub_music, Universe::Music, None, CallCancel::new())
                .await
        });
        started_rx.wait_for(|&s| s).await.unwrap();

        // User switches to Video while Music catalogHome is still in flight.
        let video_snap = svc
            .refresh_home(&hub, Universe::Video, None, CallCancel::new())
            .await
            .unwrap();
        assert_eq!(video_snap.universe, Universe::Video);

        // Slow Music refresh finishes later and MUST be fenced out as Cancelled.
        release.notify_waiters();
        let music_res = slow_music.await.unwrap();
        assert!(matches!(
            music_res,
            Err(CoreError::Egress(EgressError::Cancelled))
        ));
        assert_eq!(hub.home_snapshot().universe, Universe::Video);
        assert!(hub.home_snapshot().catalog_shelves.is_empty());
    }

    #[tokio::test]
    async fn search_unified_and_collect_home_shelves_query_providers_concurrently_in_deterministic_order()
     {
        use tokio::sync::Barrier;

        struct ConcurrentGateway {
            search_barrier: Arc<Barrier>,
            home_barrier: Arc<Barrier>,
        }

        impl ProviderGateway for ConcurrentGateway {
            fn active_providers(&self) -> Vec<ProviderDescriptor> {
                vec![
                    ProviderDescriptor {
                        id: "org.vehicoule.a".into(),
                        name: "A".into(),
                        version: "1.0.0".into(),
                        universes: vec![Universe::Music],
                        capabilities: vec!["search".into(), "catalog".into(), "lyrics".into()],
                    },
                    ProviderDescriptor {
                        id: "org.vehicoule.b".into(),
                        name: "B".into(),
                        version: "1.0.0".into(),
                        universes: vec![Universe::Music],
                        capabilities: vec!["search".into(), "catalog".into(), "lyrics".into()],
                    },
                ]
            }
            fn search<'a>(
                &'a self,
                plugin_id: &'a str,
                input: SearchInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
                let barrier = Arc::clone(&self.search_barrier);
                let pid = plugin_id.to_string();
                Box::pin(async move {
                    // Barrier requires BOTH providers to execute concurrently; sequential execution would time out.
                    barrier.wait().await;
                    Ok(SearchOutput {
                        query: input.query,
                        items: vec![SearchItem {
                            provider_id: format!("id-{pid}"),
                            kind: "track".into(),
                            title: format!("Hit {pid}"),
                            artists: vec!["Artist".into()],
                            album: None,
                            duration_ms: Some(120_000),
                            isrc: None,
                            artwork_url: None,
                            edition_hints: None,
                        }],
                    })
                })
            }
            fn catalog_home<'a>(
                &'a self,
                plugin_id: &'a str,
                _: CatalogHomeInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
                let barrier = Arc::clone(&self.home_barrier);
                let pid = plugin_id.to_string();
                Box::pin(async move {
                    barrier.wait().await;
                    Ok(CatalogHomeOutput {
                        shelves: vec![CatalogShelf {
                            id: Some(format!("s-{pid}")),
                            title: format!("Shelf {pid}"),
                            subtitle: None,
                            items: Vec::new(),
                        }],
                        continuation: None,
                    })
                })
            }
            fn catalog_album<'a>(
                &'a self,
                _: &'a str,
                _: CatalogAlbumInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn catalog_artist<'a>(
                &'a self,
                _: &'a str,
                _: CatalogArtistInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn catalog_playlist<'a>(
                &'a self,
                _: &'a str,
                _: CatalogPlaylistInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn candidates<'a>(
                &'a self,
                _: &'a str,
                _: CandidatesInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn resolve<'a>(
                &'a self,
                _: &'a str,
                _: ResolveInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn lyrics<'a>(
                &'a self,
                plugin_id: &'a str,
                input: LyricsInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<LyricsOutput, CoreError>> {
                let pid = plugin_id.to_string();
                Box::pin(async move {
                    if pid == "org.vehicoule.a" {
                        return Err(CoreError::NoMatch);
                    }
                    Ok(LyricsOutput {
                        provider_id: "lrc-b".into(),
                        track_name: input.title,
                        artist_name: input.artists.join(", "),
                        album_name: input.album,
                        duration_ms: input.duration_ms,
                        instrumental: false,
                        plain_lyrics: Some("Hello lyrics".into()),
                        synced_lyrics: Some("[00:01.00] Hello lyrics".into()),
                        has_word_sync: Some(false),
                    })
                })
            }
            fn lyrics_search<'a>(
                &'a self,
                _: &'a str,
                _: LyricsSearchInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn egress_for(&self, _: &str) -> Option<(EgressClient, GrantToken)> {
                None
            }
        }

        let store = LibraryStore::open_in_memory().unwrap();
        let svc = CatalogService::new(
            store,
            Arc::new(ConcurrentGateway {
                search_barrier: Arc::new(Barrier::new(2)),
                home_barrier: Arc::new(Barrier::new(2)),
            }),
        );

        let search_res = tokio::time::timeout(
            std::time::Duration::from_secs(2),
            svc.search_unified("query", Universe::Music, None, 10, false, CallCancel::new()),
        )
        .await
        .expect("search_unified must query providers concurrently")
        .unwrap();
        let search_plugins: Vec<&str> = search_res
            .remote_items
            .iter()
            .map(|h| h.plugin_id.as_str())
            .collect();
        assert_eq!(search_plugins, vec!["org.vehicoule.a", "org.vehicoule.b"]);

        let shelves = tokio::time::timeout(
            std::time::Duration::from_secs(2),
            svc.collect_home_shelves(Universe::Music, None, CallCancel::new()),
        )
        .await
        .expect("collect_home_shelves must query providers concurrently")
        .unwrap();
        let shelf_plugins: Vec<&str> = shelves.iter().map(|s| s.plugin_id.as_str()).collect();
        assert_eq!(shelf_plugins, vec!["org.vehicoule.a", "org.vehicoule.b"]);

        // Lyrics falls back cleanly from provider A (NoMatch) to provider B.
        let (lyrics_pid, lyrics) = svc
            .fetch_lyrics(
                None,
                Universe::Music,
                LyricsInput {
                    title: "Aerodynamic".into(),
                    artists: vec!["Daft Punk".into()],
                    album: Some("Discovery".into()),
                    duration_ms: Some(212_000),
                    isrc: None,
                },
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(lyrics_pid, "org.vehicoule.b");
        assert_eq!(
            lyrics.synced_lyrics.as_deref(),
            Some("[00:01.00] Hello lyrics")
        );
    }

    /// Gateway that captures the `SearchInput` it receives and returns configurable items,
    /// used to verify kind threading and defense-in-depth filtering.
    struct KindCaptureGateway {
        providers: Vec<ProviderDescriptor>,
        captured_inputs: Arc<tokio::sync::Mutex<Vec<(String, SearchInput)>>>,
        /// Items to return per plugin; may include kinds that ignore the hint.
        items_per_plugin: std::collections::HashMap<String, Vec<SearchItem>>,
        failing: Vec<String>,
    }

    impl ProviderGateway for KindCaptureGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            self.providers.clone()
        }

        fn search<'a>(
            &'a self,
            plugin_id: &'a str,
            input: SearchInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
            let pid = plugin_id.to_string();
            let captured = Arc::clone(&self.captured_inputs);
            let items = self.items_per_plugin.get(&pid).cloned().unwrap_or_default();
            let should_fail = self.failing.iter().any(|id| id == &pid);
            Box::pin(async move {
                captured.lock().await.push((pid.clone(), input.clone()));
                if should_fail {
                    return Err(CoreError::Io("simulated outage".into()));
                }
                Ok(SearchOutput {
                    query: input.query,
                    items,
                })
            })
        }

        fn catalog_home<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: CatalogHomeInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
        }

        fn catalog_album<'a>(
            &'a self,
            _plugin_id: &'a str,
            _input: CatalogAlbumInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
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
            plugin_id: &'a str,
            input: LyricsSearchInput,
            _cancel: CallCancel,
        ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
            let pid = plugin_id.to_string();
            Box::pin(async move {
                Ok(LyricsSearchOutput {
                    query: input.lyric_query,
                    candidates: vec![TrackCandidate {
                        provider_id: format!("lrc-{pid}"),
                        title: "Bohemian Rhapsody".into(),
                        artists: vec!["Queen".into()],
                        album: Some("A Night at the Opera".into()),
                        duration_ms: Some(355_000),
                        isrc: None,
                        artwork_url: None,
                        edition_hints: vehicoule_contract::EditionHints::default(),
                    }],
                })
            })
        }

        fn egress_for(&self, _plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
            None
        }
    }

    fn make_search_item(provider_id: &str, kind: &str, title: &str) -> SearchItem {
        SearchItem {
            provider_id: provider_id.into(),
            kind: kind.into(),
            title: title.into(),
            artists: vec!["Artist".into()],
            album: None,
            duration_ms: Some(180_000),
            isrc: None,
            artwork_url: None,
            edition_hints: None,
        }
    }

    #[tokio::test]
    async fn search_unified_threads_kind_to_plugins_and_filters_defense_in_depth() {
        let store = LibraryStore::open_in_memory().unwrap();
        // Local items: one track and one album with the same title.
        for kind in [MediaKind::Track, MediaKind::Album] {
            store
                .upsert_media_item(&MediaItem {
                    id: MediaId::new(),
                    universe: Universe::Music,
                    kind,
                    title: "Neon Horizon".into(),
                    subtitle: None,
                    artists: vec!["Synthwave".into()],
                    album: None,
                    album_id: None,
                    track_number: None,
                    disc_number: None,
                    duration_ms: Some(200_000),
                    isrc: None,
                    artwork_url: None,
                    artwork_plugin_id: None,
                    explicit: false,
                    liked: false,
                    liked_at_ms: None,
                    created_at_ms: 1_000,
                    updated_at_ms: 1_000,
                })
                .unwrap();
        }

        let captured = Arc::new(tokio::sync::Mutex::new(Vec::new()));
        let mut items_per_plugin = std::collections::HashMap::new();
        // Plugin ignores the kind hint and returns both a track and an album.
        items_per_plugin.insert(
            "org.vehicoule.ytm".to_string(),
            vec![
                make_search_item("ytm-track-1", "track", "Neon Horizon"),
                make_search_item("ytm-album-1", "album", "Neon Horizon"),
            ],
        );
        let gateway = Arc::new(KindCaptureGateway {
            providers: vec![ProviderDescriptor {
                id: "org.vehicoule.ytm".into(),
                name: "YouTube Music".into(),
                version: "0.4.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec!["search".into()],
            }],
            captured_inputs: Arc::clone(&captured),
            items_per_plugin,
            failing: Vec::new(),
        });
        let catalog = CatalogService::new(store, gateway);

        // Search with kind=Track: plugin receives the hint, defense-in-depth filters the album.
        let res = catalog
            .search_unified(
                "Neon",
                Universe::Music,
                Some(MediaKind::Track),
                10,
                false,
                CallCancel::new(),
            )
            .await
            .unwrap();

        // The plugin received kind="track" in SearchInput.
        {
            let inputs = captured.lock().await;
            assert_eq!(inputs.len(), 1);
            assert_eq!(inputs[0].1.kind.as_deref(), Some("track"));
        }

        // Defense-in-depth: only the track survives, the album is filtered out.
        assert_eq!(res.local_items.len(), 1);
        assert_eq!(res.local_items[0].kind, MediaKind::Track);
        assert_eq!(res.remote_items.len(), 1);
        assert_eq!(res.remote_items[0].item.kind, MediaKind::Track);
        assert_eq!(res.remote_items[0].provider_name, "YouTube Music");

        // Search with kind=Album: only the album survives.
        let res_album = catalog
            .search_unified(
                "Neon",
                Universe::Music,
                Some(MediaKind::Album),
                10,
                false,
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(res_album.local_items.len(), 1);
        assert_eq!(res_album.local_items[0].kind, MediaKind::Album);
        assert_eq!(res_album.remote_items.len(), 1);
        assert_eq!(res_album.remote_items[0].item.kind, MediaKind::Album);

        // Search with no kind: everything passes through.
        let res_all = catalog
            .search_unified("Neon", Universe::Music, None, 10, false, CallCancel::new())
            .await
            .unwrap();
        assert_eq!(res_all.local_items.len(), 2);
        assert_eq!(res_all.remote_items.len(), 2);
    }

    #[tokio::test]
    async fn search_unified_populates_provider_name_and_failed_provider_names() {
        let store = LibraryStore::open_in_memory().unwrap();
        let captured = Arc::new(tokio::sync::Mutex::new(Vec::new()));
        let mut items_per_plugin = std::collections::HashMap::new();
        items_per_plugin.insert(
            "org.vehicoule.healthy".to_string(),
            vec![make_search_item("h-1", "track", "Healthy Hit")],
        );
        let gateway = Arc::new(KindCaptureGateway {
            providers: vec![
                ProviderDescriptor {
                    id: "org.vehicoule.healthy".into(),
                    name: "Healthy Provider".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["search".into(), "lyrics-search".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.broken".into(),
                    name: "Broken Provider".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["search".into()],
                },
                // Empty name falls back to plugin_id.
                ProviderDescriptor {
                    id: "org.vehicoule.noname".into(),
                    name: "".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["search".into()],
                },
            ],
            captured_inputs: Arc::clone(&captured),
            items_per_plugin,
            failing: vec!["org.vehicoule.broken".into()],
        });
        let catalog = CatalogService::new(store, gateway);

        let res = catalog
            .search_unified("Hit", Universe::Music, None, 10, true, CallCancel::new())
            .await
            .unwrap();

        // Remote hits carry the display name.
        assert_eq!(res.remote_items.len(), 1);
        assert_eq!(res.remote_items[0].provider_name, "Healthy Provider");
        assert_eq!(res.remote_items[0].plugin_id, "org.vehicoule.healthy");

        // Lyric matches carry the display name too.
        assert_eq!(res.lyric_matches.len(), 1);
        assert_eq!(res.lyric_matches[0].provider_name, "Healthy Provider");
        assert_eq!(res.lyric_matches[0].plugin_id, "org.vehicoule.healthy");

        // Failed providers carry both plugin_id and display name.
        assert_eq!(
            res.failed_providers,
            [FailedProvider {
                plugin_id: "org.vehicoule.broken".into(),
                name: "Broken Provider".into(),
            }]
        );
    }

    #[tokio::test]
    async fn search_unified_provider_name_falls_back_to_plugin_id_when_empty() {
        let store = LibraryStore::open_in_memory().unwrap();
        let captured = Arc::new(tokio::sync::Mutex::new(Vec::new()));
        let mut items_per_plugin = std::collections::HashMap::new();
        items_per_plugin.insert(
            "org.vehicoule.noname".to_string(),
            vec![make_search_item("nn-1", "track", "No Name Hit")],
        );
        let gateway = Arc::new(KindCaptureGateway {
            providers: vec![ProviderDescriptor {
                id: "org.vehicoule.noname".into(),
                name: "   ".into(),
                version: "1.0.0".into(),
                universes: vec![Universe::Music],
                capabilities: vec!["search".into()],
            }],
            captured_inputs: Arc::clone(&captured),
            items_per_plugin,
            failing: Vec::new(),
        });
        let catalog = CatalogService::new(store, gateway);

        let res = catalog
            .search_unified(
                "No Name",
                Universe::Music,
                None,
                10,
                false,
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(res.remote_items.len(), 1);
        assert_eq!(res.remote_items[0].provider_name, "org.vehicoule.noname");
    }

    #[tokio::test]
    async fn search_unified_cancel_replace_cancels_previous_in_flight_search() {
        use tokio::sync::Notify;

        struct SlowGateway {
            started: Arc<Notify>,
            release: Arc<Notify>,
        }

        impl ProviderGateway for SlowGateway {
            fn active_providers(&self) -> Vec<ProviderDescriptor> {
                vec![ProviderDescriptor {
                    id: "org.vehicoule.slow".into(),
                    name: "Slow".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["search".into()],
                }]
            }

            fn search<'a>(
                &'a self,
                _plugin_id: &'a str,
                input: SearchInput,
                cancel: CallCancel,
            ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
                let started = Arc::clone(&self.started);
                let release = Arc::clone(&self.release);
                Box::pin(async move {
                    started.notify_one();
                    tokio::select! {
                        _ = release.notified() => {
                            Ok(SearchOutput { query: input.query, items: vec![] })
                        }
                        _ = cancel.cancelled() => {
                            Err(CoreError::Egress(EgressError::Cancelled))
                        }
                    }
                })
            }

            fn catalog_home<'a>(
                &'a self,
                _: &'a str,
                _: CatalogHomeInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn catalog_album<'a>(
                &'a self,
                _: &'a str,
                _: CatalogAlbumInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn catalog_artist<'a>(
                &'a self,
                _: &'a str,
                _: CatalogArtistInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn catalog_playlist<'a>(
                &'a self,
                _: &'a str,
                _: CatalogPlaylistInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn candidates<'a>(
                &'a self,
                _: &'a str,
                _: CandidatesInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn resolve<'a>(
                &'a self,
                _: &'a str,
                _: ResolveInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn lyrics<'a>(
                &'a self,
                _: &'a str,
                _: LyricsInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<LyricsOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn lyrics_search<'a>(
                &'a self,
                _: &'a str,
                _: LyricsSearchInput,
                _: CallCancel,
            ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
                Box::pin(async { Err(CoreError::NoActiveProvider) })
            }
            fn egress_for(&self, _: &str) -> Option<(EgressClient, GrantToken)> {
                None
            }
        }

        let store = LibraryStore::open_in_memory().unwrap();
        let started = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        let catalog = CatalogService::new(
            store,
            Arc::new(SlowGateway {
                started: Arc::clone(&started),
                release: Arc::clone(&release),
            }),
        );

        let cancel_first = CallCancel::new();
        let first = {
            let catalog = catalog.clone();
            let cancel = cancel_first.clone();
            tokio::spawn(async move {
                catalog
                    .search_unified("first", Universe::Music, None, 10, false, cancel)
                    .await
            })
        };

        // Wait until the first search is in-flight inside the plugin.
        started.notified().await;

        // Cancel-replace: cancelling the first token must surface Cancelled.
        cancel_first.cancel();
        let first_res = first.await.unwrap();
        assert!(matches!(
            first_res,
            Err(CoreError::Egress(EgressError::Cancelled))
        ));

        // A second search with a fresh token completes normally.
        release.notify_one();
        let second = catalog
            .search_unified(
                "second",
                Universe::Music,
                None,
                10,
                false,
                CallCancel::new(),
            )
            .await
            .unwrap();
        assert_eq!(second.query, "second");
    }
}
