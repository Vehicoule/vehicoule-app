use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::{broadcast, mpsc, oneshot, watch};
use uuid::Uuid;
use vehicoule_contract::{CandidatesInput, ResolveInput, Stream};
use vehicoule_egress::{CallCancel, EgressClient, EgressError, GrantToken};

use super::coordinator::{CoordinatorActor, PlaybackCommand};
use super::preload::{PreResolveCompletion, PreResolvedSource};
use crate::db::LibraryStore;
use crate::error::CoreError;
use crate::gateway::ProviderGateway;
use crate::matcher::{AudioVerificationOutcome, MatchDecision, MatchTarget, rank_candidates};
use crate::model::{MediaId, MediaItem, ProviderRef, RefRole, RepeatMode};
use crate::snapshots::SnapshotHub;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use vehicoule_contract::{
    CandidatesOutput, CatalogAlbumInput, CatalogAlbumOutput, CatalogArtistInput,
    CatalogArtistOutput, CatalogHomeInput, CatalogHomeOutput, CatalogPlaylistInput,
    CatalogPlaylistOutput, EditionHints, LyricsInput, LyricsOutput, LyricsSearchInput,
    LyricsSearchOutput, ResolveOutput, SearchInput, SearchOutput, TrackCandidate,
};
use vehicoule_egress::HostAllowlist;

use super::*;
use crate::gateway::{BoxFuture, ProviderDescriptor};
use crate::model::{MediaKind, Universe};

const TEST_TIMEOUT: Duration = Duration::from_secs(3);

async fn wait_watch<T: Clone>(rx: &mut watch::Receiver<T>, pred: impl FnMut(&T) -> bool) -> T {
    tokio::time::timeout(TEST_TIMEOUT, rx.wait_for(pred))
        .await
        .expect("timed out waiting for watch condition")
        .expect("watch channel closed")
        .clone()
}

struct FakeBackend {
    events_tx: broadcast::Sender<BackendEvent>,
    playhead_tx: watch::Sender<PlayheadSnapshot>,
    loaded_urls: Mutex<Vec<String>>,
    loaded_local_files: Mutex<Vec<(PathBuf, Option<PathBuf>)>>,
    loaded_start_positions_ms: Mutex<Vec<u64>>,
    seeks: Mutex<Vec<u64>>,
    seek_requests: Mutex<Vec<(u64, u64, u64)>>,
    rejected_seek: Mutex<Option<(u64, u64)>>,
    load_count_tx: watch::Sender<usize>,
    fail_loads: AtomicUsize,
    fail_next_stop: AtomicBool,
    auto_confirm: AtomicBool,
    defer_seek: bool,
}

impl FakeBackend {
    fn new() -> Self {
        let (events_tx, _) = broadcast::channel(32);
        let (playhead_tx, _) = watch::channel(PlayheadSnapshot::default());
        let (load_count_tx, _) = watch::channel(0);
        Self {
            events_tx,
            playhead_tx,
            loaded_urls: Mutex::new(Vec::new()),
            loaded_local_files: Mutex::new(Vec::new()),
            loaded_start_positions_ms: Mutex::new(Vec::new()),
            seeks: Mutex::new(Vec::new()),
            seek_requests: Mutex::new(Vec::new()),
            rejected_seek: Mutex::new(None),
            load_count_tx,
            fail_loads: AtomicUsize::new(0),
            fail_next_stop: AtomicBool::new(false),
            auto_confirm: AtomicBool::new(true),
            defer_seek: false,
        }
    }

    fn set_auto_confirm_loads(&self, auto_confirm: bool) {
        self.auto_confirm.store(auto_confirm, Ordering::SeqCst);
    }

    fn confirm_current_load(&self, state: PlaybackState) {
        let load_id = self.playhead_tx.borrow().load_id;
        let _ = self.events_tx.send(BackendEvent::Loaded(load_id));
        self.playhead_tx
            .send_modify(|playhead| playhead.confirmed = true);
        let _ = self
            .events_tx
            .send(BackendEvent::StateChanged(load_id, state));
    }

    fn seeks(&self) -> Vec<u64> {
        self.seeks.lock().unwrap().clone()
    }

    fn last_seek_id(&self) -> u64 {
        self.seek_requests
            .lock()
            .unwrap()
            .last()
            .map_or(0, |&(_, seek_id, _)| seek_id)
    }

    fn reject_seek(&self, load_id: u64, seek_id: u64) {
        *self.rejected_seek.lock().unwrap() = Some((load_id, seek_id));
        self.events_tx
            .send(BackendEvent::SeekRejected {
                load_id,
                seek_id,
                error: CoreError::Playback("refused seek".into()),
            })
            .unwrap();
    }

    fn load_count_watch(&self) -> watch::Receiver<usize> {
        self.load_count_tx.subscribe()
    }

    fn emit_playhead(&self, position_ms: u64) {
        self.playhead_tx.send_modify(|current| {
            *current = PlayheadSnapshot {
                position_ms,
                buffered_ms: position_ms + 5_000,
                duration_ms: Some(180_000),
                is_playing: true,
                updated_at_ms: now_epoch_ms(),
                ..*current
            }
        });
    }

    fn emit_playhead_for_seek(&self, seek_id: u64, position_ms: u64) {
        self.playhead_tx.send_modify(|current| {
            *current = PlayheadSnapshot {
                seek_id,
                position_ms,
                buffered_ms: position_ms + 5_000,
                duration_ms: Some(180_000),
                is_playing: true,
                updated_at_ms: now_epoch_ms(),
                ..*current
            }
        });
    }

    fn emit_ended(&self) {
        self.playhead_tx.send_modify(|current| current.ended = true);
        let _ = self
            .events_tx
            .send(BackendEvent::Ended(self.playhead_tx.borrow().load_id));
    }

    fn emit_error(&self, msg: &str) {
        let _ = self.events_tx.send(BackendEvent::Error(
            self.playhead_tx.borrow().load_id,
            CoreError::Playback(msg.into()),
        ));
    }

    fn emit_core_error(&self, err: CoreError) {
        let _ = self
            .events_tx
            .send(BackendEvent::Error(self.playhead_tx.borrow().load_id, err));
    }
}

impl PlaybackBackend for FakeBackend {
    fn load(
        &self,
        load_id: u64,
        source: PlaybackSource,
        start_paused: bool,
        start_position_ms: u64,
    ) -> Result<(), CoreError> {
        self.loaded_start_positions_ms
            .lock()
            .unwrap()
            .push(start_position_ms);
        match source {
            PlaybackSource::RemoteStream { url, .. } => {
                self.loaded_urls.lock().unwrap().push(url);
            }
            PlaybackSource::LocalFile { path, allowed_root } => {
                self.loaded_local_files
                    .lock()
                    .unwrap()
                    .push((path, allowed_root));
            }
        }
        self.playhead_tx.send_replace(PlayheadSnapshot {
            load_id,
            position_ms: start_position_ms,
            ..PlayheadSnapshot::default()
        });
        self.load_count_tx.send_modify(|n| *n += 1);
        if self.fail_loads.load(Ordering::SeqCst) > 0 {
            self.fail_loads.fetch_sub(1, Ordering::SeqCst);
            let _ = self.events_tx.send(BackendEvent::Error(
                load_id,
                CoreError::Playback("HTTP 403".into()),
            ));
            return Ok(());
        }
        if !self.auto_confirm.load(Ordering::SeqCst) {
            return Ok(());
        }
        let _ = self.events_tx.send(BackendEvent::Loaded(load_id));
        self.playhead_tx
            .send_modify(|playhead| playhead.confirmed = true);
        let state = if start_paused {
            PlaybackState::Paused
        } else {
            PlaybackState::Playing
        };
        let _ = self
            .events_tx
            .send(BackendEvent::StateChanged(load_id, state));
        Ok(())
    }

    fn play(&self) -> Result<(), CoreError> {
        let _ = self.events_tx.send(BackendEvent::StateChanged(
            self.playhead_tx.borrow().load_id,
            PlaybackState::Playing,
        ));
        Ok(())
    }

    fn pause(&self) -> Result<(), CoreError> {
        let _ = self.events_tx.send(BackendEvent::StateChanged(
            self.playhead_tx.borrow().load_id,
            PlaybackState::Paused,
        ));
        Ok(())
    }

    fn stop(&self) -> Result<(), CoreError> {
        if self.fail_next_stop.swap(false, Ordering::SeqCst) {
            return Err(CoreError::Playback("stop failed".into()));
        }
        let _ = self.events_tx.send(BackendEvent::StateChanged(
            self.playhead_tx.borrow().load_id,
            PlaybackState::Idle,
        ));
        Ok(())
    }

    fn seek(&self, load_id: u64, seek_id: u64, position_ms: u64) -> Result<(), CoreError> {
        self.seeks.lock().unwrap().push(position_ms);
        self.seek_requests
            .lock()
            .unwrap()
            .push((load_id, seek_id, position_ms));
        if !self.defer_seek {
            self.emit_playhead_for_seek(seek_id, position_ms);
        }
        Ok(())
    }

    fn seek_was_rejected(&self, load_id: u64, seek_id: u64) -> bool {
        *self.rejected_seek.lock().unwrap() == Some((load_id, seek_id))
    }

    fn set_volume(&self, _volume: f32) -> Result<(), CoreError> {
        Ok(())
    }

    fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent> {
        self.events_tx.subscribe()
    }

    fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
        self.playhead_tx.subscribe()
    }
}

type ResolveGate = (watch::Sender<bool>, Arc<tokio::sync::Notify>);

struct MockGateway {
    egress: EgressClient,
    stream_origin: String,
    grant: Mutex<GrantToken>,
    resolve_calls: Mutex<Vec<String>>,
    last_resolve_cancel: Mutex<Option<CallCancel>>,
    candidate_calls: AtomicUsize,
    blocked_resolves: Mutex<HashMap<String, ResolveGate>>,
    custom_candidates: Mutex<Option<Vec<TrackCandidate>>>,
    custom_recovery_candidates: Mutex<Option<Vec<TrackCandidate>>>,
    custom_stream_urls: Mutex<HashMap<String, String>>,
}

impl MockGateway {
    fn new() -> Self {
        Self {
            egress: EgressClient::new(HostAllowlist::parse(&["example.com"]).unwrap()).unwrap(),
            stream_origin: "https://example.com".into(),
            grant: Mutex::new(GrantToken::new()),
            resolve_calls: Mutex::new(Vec::new()),
            last_resolve_cancel: Mutex::new(None),
            candidate_calls: AtomicUsize::new(0),
            blocked_resolves: Mutex::new(HashMap::new()),
            custom_candidates: Mutex::new(None),
            custom_recovery_candidates: Mutex::new(None),
            custom_stream_urls: Mutex::new(HashMap::new()),
        }
    }

    fn set_candidates(&self, candidates: Vec<TrackCandidate>) {
        *self.custom_candidates.lock().unwrap() = Some(candidates);
    }

    fn set_recovery_candidates(&self, candidates: Vec<TrackCandidate>) {
        *self.custom_recovery_candidates.lock().unwrap() = Some(candidates);
    }

    fn set_stream_url(&self, provider_id: &str, url: String) {
        self.custom_stream_urls
            .lock()
            .unwrap()
            .insert(provider_id.into(), url);
    }

    fn block_resolve(
        &self,
        provider_id: &str,
    ) -> (watch::Receiver<bool>, Arc<tokio::sync::Notify>) {
        let (started_tx, started_rx) = watch::channel(false);
        let release = Arc::new(tokio::sync::Notify::new());
        self.blocked_resolves
            .lock()
            .unwrap()
            .insert(provider_id.into(), (started_tx, release.clone()));
        (started_rx, release)
    }
}

impl ProviderGateway for MockGateway {
    fn active_providers(&self) -> Vec<ProviderDescriptor> {
        vec![ProviderDescriptor {
            id: "org.vehicoule.ytm".into(),
            name: "YTM".into(),
            version: "0.4.0".into(),
            universes: vec![Universe::Music],
            capabilities: vec![
                "catalog".into(),
                "candidates".into(),
                "resolve-stream".into(),
            ],
        }]
    }

    fn search<'a>(
        &'a self,
        _: &'a str,
        _: SearchInput,
        _: CallCancel,
    ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
        Box::pin(async { Err(CoreError::NoActiveProvider) })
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
        input: CandidatesInput,
        _: CallCancel,
    ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
        self.candidate_calls.fetch_add(1, Ordering::SeqCst);
        let custom = if input.verification_only {
            self.custom_recovery_candidates.lock().unwrap().clone()
        } else {
            self.custom_candidates.lock().unwrap().clone()
        };
        Box::pin(async move {
            let candidates = custom.unwrap_or_else(|| {
                vec![TrackCandidate {
                    provider_id: format!("matched-{}", input.title),
                    title: input.title,
                    artists: input.artists,
                    album: input.album,
                    duration_ms: input.duration_ms,
                    isrc: input.isrc,
                    artwork_url: None,
                    edition_hints: EditionHints::default(),
                }]
            });
            Ok(CandidatesOutput { candidates })
        })
    }

    fn resolve<'a>(
        &'a self,
        _: &'a str,
        input: ResolveInput,
        cancel: CallCancel,
    ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
        *self.last_resolve_cancel.lock().unwrap() = Some(cancel.clone());
        self.resolve_calls
            .lock()
            .unwrap()
            .push(input.provider_id.clone());
        let gate = self
            .blocked_resolves
            .lock()
            .unwrap()
            .get(&input.provider_id)
            .map(|(tx, notify)| (tx.clone(), notify.clone()));
        let override_url = self
            .custom_stream_urls
            .lock()
            .unwrap()
            .get(&input.provider_id)
            .cloned();
        Box::pin(async move {
            if let Some((started_tx, release)) = gate {
                let _ = started_tx.send(true);
                tokio::select! {
                    _ = cancel.cancelled() => {
                        return Err(CoreError::Egress(EgressError::Cancelled));
                    }
                    _ = release.notified() => {}
                }
            }
            let url = override_url
                .unwrap_or_else(|| format!("{}/{}.opus", self.stream_origin, input.provider_id));
            let is_wav = url.ends_with(".wav");
            Ok(ResolveOutput {
                provider_id: input.provider_id.clone(),
                streams: vec![Stream {
                    url,
                    mime: if is_wav { "audio/wav" } else { "audio/webm" }.into(),
                    codec: Some(if is_wav { "pcm" } else { "opus" }.into()),
                    bitrate: Some(160_000),
                    expires_at: Some((now_epoch_ms() / 1_000 + 3_600) as u64),
                    content_length: Some(1_000_000),
                    itag: None,
                    is_progressive: Some(true),
                }],
                client_used: None,
            })
        })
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
        Some((self.egress.clone(), self.grant.lock().unwrap().clone()))
    }
}

pub(super) fn make_track(
    store: &LibraryStore,
    title: &str,
    playback_id: Option<&str>,
) -> MediaItem {
    let item = MediaItem {
        id: MediaId::new(),
        universe: Universe::Music,
        kind: MediaKind::Track,
        title: title.into(),
        subtitle: None,
        artists: vec!["Daft Punk".into()],
        album: Some("Discovery".into()),
        album_id: None,
        track_number: None,
        disc_number: None,
        duration_ms: Some(180_000),
        isrc: None,
        artwork_url: None,
        artwork_plugin_id: None,
        explicit: false,
        liked: false,
        liked_at_ms: None,
        created_at_ms: 1,
        updated_at_ms: 1,
    };
    store.upsert_media_item(&item).unwrap();
    if let Some(pid) = playback_id {
        store
            .attach_provider_ref(&ProviderRef {
                media_id: item.id.clone(),
                plugin_id: "org.vehicoule.ytm".into(),
                role: RefRole::Playback,
                provider_item_id: pid.into(),
                pinned_by_user: false,
                extra_json: None,
                updated_at_ms: 1,
            })
            .unwrap();
    }
    item
}

#[test]
fn stream_url_cache_respects_expiry_margin() {
    let cache = StreamUrlCache::new();
    let now_ms = 1_700_000_000_000;
    let low = Stream {
        url: "https://example.com/low.opus".into(),
        mime: "audio/webm".into(),
        codec: Some("opus".into()),
        bitrate: Some(64_000),
        expires_at: Some(((now_ms + 30_000) / 1_000) as u64), // already inside margin
        content_length: None,
        itag: None,
        is_progressive: Some(true),
    };
    let high = Stream {
        url: "https://example.com/high.opus".into(),
        mime: "audio/webm".into(),
        codec: Some("opus".into()),
        bitrate: Some(160_000),
        expires_at: Some(((now_ms + 120_000) / 1_000) as u64),
        content_length: None,
        itag: None,
        is_progressive: Some(true),
    };
    // Expiry must follow the selected best stream (high), not the unused low-bitrate stream.
    cache.insert(
        "p1".into(),
        "id1".into(),
        vec![low, high],
        now_ms,
        GrantToken::new(),
    );
    let hit = cache
        .get_valid("p1", "id1", now_ms + 30_000)
        .expect("high-bitrate stream still outside 60s safety margin");
    assert_eq!(hit.url, "https://example.com/high.opus");
    // Inside 60s safety margin -> treated as expired and evicted.
    assert!(cache.get_valid("p1", "id1", now_ms + 70_000).is_none());
}

#[test]
fn stream_url_cache_invalidates_plugin_entries() {
    let cache = StreamUrlCache::new();
    let now_ms = 1_700_000_000_000;
    let stream = |url: &str| Stream {
        url: url.into(),
        mime: "audio/webm".into(),
        codec: None,
        bitrate: Some(128_000),
        expires_at: None,
        content_length: None,
        itag: None,
        is_progressive: None,
    };
    cache.insert(
        "p1".into(),
        "a".into(),
        vec![stream("https://example.com/a")],
        now_ms,
        GrantToken::new(),
    );
    cache.insert(
        "p2".into(),
        "b".into(),
        vec![stream("https://example.com/b")],
        now_ms,
        GrantToken::new(),
    );
    cache.invalidate_plugin("p1");
    assert!(!cache.contains_valid("p1", "a", now_ms));
    assert!(cache.contains_valid("p2", "b", now_ms));
}

#[tokio::test]
async fn coordinator_retries_once_on_stream_error_without_looping() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "One More Time", Some("vid-1"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    backend.fail_loads.store(5, Ordering::SeqCst);
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![t1], 0).await.unwrap();
    let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;

    // Initial resolve + exactly 1 refresh retry = 2 resolve calls (never an infinite loop).
    assert_eq!(gateway.resolve_calls.lock().unwrap().len(), 2);
    assert_eq!(snap.state, PlaybackState::Error);
    assert!(snap.last_error.is_some());
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn coordinator_zero_matching_fast_path_skips_candidates() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "Aerodynamic", Some("direct-vid"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![t1], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    assert_eq!(gateway.candidate_calls.load(Ordering::SeqCst), 0);
    assert_eq!(
        gateway.resolve_calls.lock().unwrap().as_slice(),
        &["direct-vid"]
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn coordinator_matcher_fallback_and_pinned_override() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t_fallback = make_track(&store, "Digital Love", None);
    let t_pinned = make_track(&store, "Harder Better", None);
    store
        .set_playback_override(&t_pinned.id, "org.vehicoule.ytm", "pinned-vid", 2)
        .unwrap();

    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord
        .set_queue(vec![t_fallback, t_pinned], 0)
        .await
        .unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item
                .as_ref()
                .is_some_and(|i| i.title == "Digital Love")
    })
    .await;
    assert_eq!(gateway.candidate_calls.load(Ordering::SeqCst), 1);
    assert_eq!(
        gateway.resolve_calls.lock().unwrap().as_slice(),
        &["matched-Digital Love"]
    );

    // Next track has user-pinned override -> resolves directly with 0 extra candidates calls.
    coord.next().await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item
                .as_ref()
                .is_some_and(|i| i.title == "Harder Better")
    })
    .await;
    assert_eq!(gateway.candidate_calls.load(Ordering::SeqCst), 1);
    assert_eq!(
        gateway
            .resolve_calls
            .lock()
            .unwrap()
            .last()
            .map(String::as_str),
        Some("pinned-vid")
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn coordinator_queue_ops_repeat_and_shuffle() {
    let store = LibraryStore::open_in_memory().unwrap();
    let tracks: Vec<MediaItem> = (0..6)
        .map(|i| make_track(&store, &format!("Track {i}"), Some(&format!("vid-{i}"))))
        .collect();
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut queue_rx = hub.subscribe_queue();
    let mut loads_rx = backend.load_count_watch();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub.clone(),
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );
    coord.set_queue(tracks.clone(), 0).await.unwrap();
    wait_watch(&mut loads_rx, |&n| n >= 1).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    // RepeatMode::One repeats current index on Ended.
    coord.set_repeat_mode(RepeatMode::One).await.unwrap();
    wait_watch(&mut player_rx, |s| s.repeat_mode == RepeatMode::One).await;
    let loads_before = *loads_rx.borrow();
    backend.emit_ended();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(hub.queue_snapshot().current_index, Some(0));

    // RepeatMode::All wraps around from last track to index 0.
    coord.set_repeat_mode(RepeatMode::All).await.unwrap();
    let loads_before = *loads_rx.borrow();
    coord.jump_to(5).await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    wait_watch(&mut queue_rx, |q| q.current_index == Some(5)).await;
    let loads_before = *loads_rx.borrow();
    coord.next().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    wait_watch(&mut queue_rx, |q| q.current_index == Some(0)).await;
    assert_eq!(hub.queue_snapshot().current_index, Some(0));

    // Shuffle visits all 6 tracks without repeating before wrapping.
    coord.toggle_shuffle().await.unwrap();
    wait_watch(&mut player_rx, |s| s.shuffle).await;
    let mut visited = vec![0usize];
    for _ in 0..5 {
        let loads_before = *loads_rx.borrow();
        coord.next().await.unwrap();
        wait_watch(&mut loads_rx, |&n| n > loads_before).await;
        visited.push(hub.queue_snapshot().current_index.unwrap());
    }
    let mut sorted = visited.clone();
    sorted.sort_unstable();
    sorted.dedup();
    assert_eq!(
        sorted.len(),
        6,
        "shuffle must visit every track once per cycle"
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn coordinator_decoupled_playhead_does_not_bump_structural_snapshots() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "Voyager", Some("vid-v"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![t1], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    let p_ver = hub.player_snapshot().version;
    let q_ver = hub.queue_snapshot().version;
    let h_ver = hub.home_snapshot().version;
    let l_ver = hub.library_snapshot().version;

    let mut playhead_rx = coord.playhead_watch();
    backend.emit_playhead(12_345);
    backend.emit_playhead(23_456);
    wait_watch(&mut playhead_rx, |ph| ph.position_ms == 23_456).await;
    tokio::task::yield_now().await;

    assert_eq!(coord.playhead_watch().borrow().position_ms, 23_456);
    assert_eq!(hub.player_snapshot().version, p_ver);
    assert_eq!(hub.queue_snapshot().version, q_ver);
    assert_eq!(hub.home_snapshot().version, h_ver);
    assert_eq!(hub.library_snapshot().version, l_ver);
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn coordinator_early_pre_resolve_and_rapid_skip_cancellation() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "T1", Some("vid-1"));
    let t2 = make_track(&store, "T2", Some("vid-2"));
    let t3 = make_track(&store, "T3", Some("vid-3"));
    let t4 = make_track(&store, "T4", Some("vid-4"));

    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut queue_rx = hub.subscribe_queue();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_millis(80),
            ..CoordinatorConfig::default()
        },
    );

    // Start on T1, rapidly skip past T2 to T3 before debounce fires.
    coord.set_queue(vec![t1, t2, t3, t4], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.title == "T1")
    })
    .await;
    coord.jump_to(2).await.unwrap();

    // Wait deterministically for T3's pre-resolve (T4) to finish; T2 was never resolved!
    wait_watch(&mut queue_rx, |q| {
        q.current_index == Some(2) && q.pre_resolved_next
    })
    .await;

    assert!(hub.queue_snapshot().pre_resolved_next);
    assert!(
        coord
            .stream_cache()
            .contains_valid("org.vehicoule.ytm", "vid-4", now_epoch_ms())
    );
    assert!(
        !gateway
            .resolve_calls
            .lock()
            .unwrap()
            .iter()
            .any(|id| id == "vid-2"),
        "rapid skip must cancel pending pre-resolve for skipped track T2"
    );

    // Advancing to T4 hits StreamUrlCache without an extra resolve call.
    let resolves_before = gateway.resolve_calls.lock().unwrap().len();
    backend.emit_ended();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.title == "T4")
    })
    .await;
    assert_eq!(gateway.resolve_calls.lock().unwrap().len(), resolves_before);
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn coordinator_persists_coalesced_progress_and_history_off_command_loop() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "Veridis Quo", Some("vid-vq"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let library = hub.subscribe_library();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![t1.clone()], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    // Multiple pauses save progress without duplicating play_history rows.
    backend.emit_playhead(15_000);
    coord.pause().await.unwrap();
    backend.emit_playhead(30_000);
    coord.pause().await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Paused).await;
    coord.flush_persistence().await;

    let prog = store.recent_progress(Universe::Music, 5).unwrap();
    assert_eq!(prog.len(), 1);
    assert_eq!(prog[0].1.position_ms, 30_000);
    assert!(store.recent_history(Universe::Music, 5).unwrap().is_empty());

    assert!(!library.has_changed().unwrap());
    // Ending the track records exactly one completed history entry.
    backend.emit_ended();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
    coord.flush_persistence().await;
    let hist = store.recent_history(Universe::Music, 5).unwrap();
    assert!(library.has_changed().unwrap());
    assert_eq!(library.borrow().recent_history[0].1.id, t1.id);
    assert_eq!(hist.len(), 1);
    assert!(hist[0].0.completed);
    assert_eq!(hist[0].1.id, t1.id);

    // Backend error after track ended is ignored or cleanly handled on stop.
    backend.emit_error("late noise");
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn shutdown_waits_for_the_last_confirmed_play() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Track A", Some("vid-final"));
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![track.clone()], 0).await.unwrap();
    wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    backend.emit_playhead(15_000);
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();

    assert_eq!(
        store.recent_progress(Universe::Music, 1).unwrap()[0]
            .1
            .position_ms,
        15_000
    );
    assert_eq!(
        store.recent_history(Universe::Music, 1).unwrap()[0]
            .0
            .media_id,
        track.id
    );
}

#[tokio::test]
async fn ended_event_from_the_previous_load_cannot_advance_current_playback() {
    let store = LibraryStore::open_in_memory().unwrap();
    let a = make_track(&store, "Track A", Some("vid-older"));
    let b = make_track(&store, "Track B", Some("vid-current"));
    let c = make_track(&store, "Track C", Some("vid-next"));
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![a, b.clone(), c], 0).await.unwrap();
    wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let earlier = backend.playhead_tx.borrow().load_id;
    coord.next().await.unwrap();
    wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|item| item.id == b.id)
    })
    .await;
    let current = backend.playhead_tx.borrow().load_id;
    backend
        .events_tx
        .send(BackendEvent::Ended(earlier))
        .unwrap();
    backend
        .events_tx
        .send(BackendEvent::StateChanged(current, PlaybackState::Paused))
        .unwrap();
    let snapshot = wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
    assert_eq!(snapshot.current_item.unwrap().id, b.id);
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn media_deletion_waits_for_the_writer_and_propagates_its_error() {
    let (persist_tx, mut writes) = mpsc::channel(1);
    let (loads, _loads_rx) = mpsc::channel(1);
    let (preloads, _preloads_rx) = mpsc::channel(1);
    let mut actor = CoordinatorActor::new(
        LibraryStore::open_in_memory().unwrap(),
        Arc::new(MockGateway::new()),
        Arc::new(FakeBackend::new()),
        SnapshotHub::new(),
        StreamUrlCache::new(),
        persist_tx,
        CoordinatorConfig::default(),
    );
    let (ack, mut result) = oneshot::channel();
    actor
        .handle_command(
            PlaybackCommand::PrepareMediaDeletion {
                media_id: MediaId::new(),
                ack,
            },
            &loads,
            &preloads,
        )
        .await;
    let Ok(super::coordinator::PersistOp::Fence(fence)) = writes.try_recv() else {
        panic!("deletion must fence the playback writer");
    };
    assert!(matches!(
        result.try_recv(),
        Err(oneshot::error::TryRecvError::Empty)
    ));
    fence
        .send(Err(CoreError::Storage("earlier write failed".into())))
        .unwrap();
    assert!(matches!(result.try_recv(), Ok(Err(CoreError::Storage(_)))));
}

#[tokio::test]
async fn stop_and_clear_queue_reject_in_flight_load_completions() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "Instant Crush", Some("vid-ic"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let (persist_tx, _persist_rx) = mpsc::channel(16);
    let (load_done_tx, mut load_done_rx) = mpsc::channel(16);
    let (pre_done_tx, _pre_done_rx) = mpsc::channel(8);

    let mut actor = CoordinatorActor::new(
        store,
        gateway,
        backend.clone(),
        hub.clone(),
        StreamUrlCache::new(),
        persist_tx,
        CoordinatorConfig::default(),
    );

    // Case 1: resolution finishes and queues `LoadCompletion` right before `Stop`.
    actor
        .handle_command(
            PlaybackCommand::SetQueue {
                items: vec![t1.clone()],
                start_index: 0,
            },
            &load_done_tx,
            &pre_done_tx,
        )
        .await;
    let done_before_stop = tokio::time::timeout(TEST_TIMEOUT, load_done_rx.recv())
        .await
        .expect("resolve completed")
        .expect("load_done open");
    assert!(done_before_stop.result.is_ok());

    actor
        .handle_command(PlaybackCommand::Stop, &load_done_tx, &pre_done_tx)
        .await;
    actor.handle_load_completion(done_before_stop);

    assert!(
        backend.loaded_urls.lock().unwrap().is_empty(),
        "stale completion after Stop must never call backend.load()"
    );
    assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);

    // Case 2: resolution finishes and queues `LoadCompletion` right before `ClearQueue`.
    actor
        .handle_command(
            PlaybackCommand::SetQueue {
                items: vec![t1],
                start_index: 0,
            },
            &load_done_tx,
            &pre_done_tx,
        )
        .await;
    let done_before_clear = tokio::time::timeout(TEST_TIMEOUT, load_done_rx.recv())
        .await
        .expect("resolve completed")
        .expect("load_done open");
    assert!(done_before_clear.result.is_ok());

    actor
        .handle_command(PlaybackCommand::ClearQueue, &load_done_tx, &pre_done_tx)
        .await;
    actor.handle_load_completion(done_before_clear);

    assert!(
        backend.loaded_urls.lock().unwrap().is_empty(),
        "stale completion after ClearQueue must never call backend.load()"
    );
    assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);
    assert!(hub.queue_snapshot().entries.is_empty());
}

struct EmptyGateway;

impl ProviderGateway for EmptyGateway {
    fn active_providers(&self) -> Vec<ProviderDescriptor> {
        Vec::new()
    }
    fn search<'a>(
        &'a self,
        _: &'a str,
        _: SearchInput,
        _: CallCancel,
    ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
        Box::pin(async { Err(CoreError::NoActiveProvider) })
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

struct TempDirGuard(PathBuf);

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[tokio::test]
async fn saved_download_cancels_during_resolution_without_starting_a_transfer() {
    use sha2::{Digest, Sha256};

    let root =
        TempDirGuard(std::env::temp_dir().join(format!("vehicoule-resolve-{}", Uuid::new_v4())));
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Blocked", Some("blocked"));
    let manager = crate::DownloadManager::new(store.clone(), &root.0).unwrap();
    let gateway = MockGateway::new();
    let mut digest = Sha256::new();
    for field in [track.id.as_str(), "org.vehicoule.ytm", "blocked"] {
        digest.update((field.len() as u64).to_le_bytes());
        digest.update(field.as_bytes());
    }
    let id = hex::encode(digest.finalize());
    enum Exit {
        ById,
        ByMedia,
        Drop,
        Revoke,
    }

    // Reuse the same destination to ensure every exit releases the reservation.
    for exit in [Exit::ById, Exit::ByMedia, Exit::Drop, Exit::Revoke] {
        let (mut started, release) = gateway.block_resolve("blocked");
        let mut request = Box::pin(manager.download_saved_track(track.id.clone(), &gateway));
        tokio::select! {
            result = &mut request => panic!("unexpected early result {result:?}"),
            _ = wait_watch(&mut started, |seen| *seen) => {}
        }
        let token = gateway.last_resolve_cancel.lock().unwrap().clone().unwrap();
        assert!(!manager.cancel_downloads_for_media(&MediaId::new()));
        assert!(!token.is_cancelled());
        assert!(matches!(
            manager.delete_media_item(&track.id),
            Err(CoreError::InvalidInput(_))
        ));
        assert!(matches!(
            tokio::time::timeout(
                TEST_TIMEOUT,
                manager.download_saved_track(track.id.clone(), &gateway)
            )
            .await
            .unwrap(),
            Err(CoreError::InvalidInput(_))
        ));
        match exit {
            Exit::ById | Exit::ByMedia => {
                if matches!(exit, Exit::ById) {
                    assert!(manager.cancel(&id));
                    release.notify_one();
                } else {
                    assert!(manager.cancel_downloads_for_media(&track.id));
                }
                assert!(token.is_cancelled());
                assert!(matches!(
                    tokio::time::timeout(TEST_TIMEOUT, request).await.unwrap(),
                    Err(CoreError::DownloadCancelled)
                ));
            }
            Exit::Drop => drop(request),
            Exit::Revoke => {
                gateway.grant.lock().unwrap().retire();
                assert!(matches!(
                    tokio::time::timeout(TEST_TIMEOUT, request).await.unwrap(),
                    Err(CoreError::Revoked)
                ));
            }
        }
        assert!(token.is_cancelled());
        assert!(!manager.cancel(&id));
        assert!(store.get_download(&id).unwrap().is_none());
        assert_eq!(std::fs::read_dir(&root.0).unwrap().count(), 0);
    }
}

#[tokio::test]
async fn downloaded_track_plays_offline_without_active_providers() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    use crate::downloads::DownloadManager;
    use crate::model::DownloadStatus;

    let root = TempDirGuard(
        std::env::temp_dir().join(format!("vehicoule-offline-play-{}", Uuid::new_v4())),
    );
    let downloads_dir = root.0.join("downloads");

    std::fs::create_dir_all(&root.0).unwrap();
    let database = root.0.join("library.sqlite");
    let store = LibraryStore::open(&database).unwrap();
    let track = make_track(&store, "Offline Opus", Some("vid-offline"));
    let mgr = DownloadManager::new(store.clone(), &downloads_dir).unwrap();

    let payload = b"OFFLINE-PLAYABLE-AUDIO-PAYLOAD".to_vec();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let body = payload.clone();
    tokio::spawn(async move {
        if let Ok((mut sock, _)) = listener.accept().await {
            let mut req_buf = [0u8; 1024];
            let _ = sock.read(&mut req_buf).await;
            let resp = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n", body.len());
            let _ = sock.write_all(resp.as_bytes()).await;
            let _ = sock.write_all(&body).await;
            let _ = sock.shutdown().await;
        }
    });

    let mut gateway = MockGateway::new();
    gateway.egress =
        EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
    gateway.stream_origin = format!("http://{addr}");
    let record = mgr
        .download_saved_track(track.id.clone(), &gateway)
        .await
        .expect("download completes");
    assert_eq!(record.status, DownloadStatus::Completed);
    assert_eq!(*gateway.resolve_calls.lock().unwrap(), ["vid-offline"]);
    // The one-shot server is gone. Retrying must leave the completed artifact playable.
    let again = mgr
        .download_saved_track(track.id.clone(), &gateway)
        .await
        .unwrap();
    assert_eq!(again, record);
    drop(mgr);
    drop(store);
    let store = LibraryStore::open(&database).unwrap();

    // Zero active remote providers: PlaybackCoordinator must play the completed download.
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        Arc::new(EmptyGateway),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig {
            allowed_local_roots: vec![downloads_dir.clone()],
            ..CoordinatorConfig::default()
        },
    );

    coord.set_queue(vec![track], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    let loaded = backend.loaded_local_files.lock().unwrap().clone();
    assert_eq!(loaded.len(), 1);
    assert_eq!(
        loaded[0].0,
        std::fs::canonicalize(&record.local_path).unwrap()
    );
    assert_eq!(loaded[0].1.as_deref(), Some(downloads_dir.as_path()));
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn completed_download_outside_authorized_roots_is_rejected() {
    use crate::model::{DownloadRecord, DownloadStatus};

    let root = TempDirGuard(
        std::env::temp_dir().join(format!("vehicoule-offline-escape-{}", Uuid::new_v4())),
    );
    let downloads_dir = root.0.join("downloads");
    let outside_dir = root.0.join("outside");
    std::fs::create_dir_all(&downloads_dir).unwrap();
    std::fs::create_dir_all(&outside_dir).unwrap();

    let store = LibraryStore::open_in_memory().unwrap();
    let rogue_track = make_track(&store, "Rogue Path", None);
    let outside_file = outside_dir.join("escape.opus");
    std::fs::write(&outside_file, b"rogue").unwrap();
    store
        .upsert_download(&DownloadRecord {
            id: "dl-rogue".into(),
            media_id: rogue_track.id.clone(),
            plugin_id: "org.vehicoule.ytm".into(),
            provider_item_id: "vid-rogue".into(),
            source_url: "https://example.invalid/escape.opus".into(),
            local_path: outside_file.to_string_lossy().to_string(),
            total_bytes: Some(5),
            downloaded_bytes: 5,
            etag: None,
            last_modified: None,
            sha256: None,
            status: DownloadStatus::Completed,
            error_code: None,
            updated_at_ms: 9_999,
        })
        .unwrap();

    // Both a mismatched root and empty `allowed_local_roots` must fail closed.
    for roots in [vec![downloads_dir], Vec::new()] {
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();
        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            Arc::new(EmptyGateway),
            backend.clone(),
            hub,
            CoordinatorConfig {
                allowed_local_roots: roots,
                ..CoordinatorConfig::default()
            },
        );
        coord.set_queue(vec![rogue_track.clone()], 0).await.unwrap();
        let err_snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
        assert!(matches!(err_snap.last_error, Some(CoreError::Playback(_))));
        assert!(backend.loaded_local_files.lock().unwrap().is_empty());
        coord.shutdown().await.unwrap();
    }
}

#[tokio::test]
async fn invalidate_plugin_rejects_in_flight_load_and_stale_pre_resolve() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "Track One", Some("vid-1"));
    let t2 = make_track(&store, "Track Two", Some("vid-2"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let (persist_tx, _persist_rx) = mpsc::channel(16);
    let (load_done_tx, mut load_done_rx) = mpsc::channel(16);
    let (pre_done_tx, _pre_done_rx) = mpsc::channel(8);

    let mut actor = CoordinatorActor::new(
        store,
        gateway,
        backend.clone(),
        hub.clone(),
        StreamUrlCache::new(),
        persist_tx,
        CoordinatorConfig::default(),
    );

    // Start loading T1 from `org.vehicoule.ytm` (`active_remote` is still None while loading).
    actor
        .handle_command(
            PlaybackCommand::SetQueue {
                items: vec![t1, t2.clone()],
                start_index: 0,
            },
            &load_done_tx,
            &pre_done_tx,
        )
        .await;
    let in_flight_done = tokio::time::timeout(TEST_TIMEOUT, load_done_rx.recv())
        .await
        .expect("resolve completed")
        .expect("load_done open");
    let stale_pre_gen = actor.pre_resolve_generation();

    // Invalidate `org.vehicoule.ytm` before the in-flight completion is delivered.
    let (ack_tx, ack_rx) = oneshot::channel();
    actor
        .handle_command(
            PlaybackCommand::InvalidatePlugin {
                plugin_id: "org.vehicoule.ytm".into(),
                ack: ack_tx,
            },
            &load_done_tx,
            &pre_done_tx,
        )
        .await;
    ack_rx.await.unwrap();

    // Delivering the in-flight completion must be rejected and never call backend.load().
    actor.handle_load_completion(in_flight_done);
    assert!(backend.loaded_urls.lock().unwrap().is_empty());
    assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);

    // Delivering a stale pre-resolve completion from before invalidation must be ignored.
    actor.handle_pre_resolve_completion(PreResolveCompletion {
        generation: stale_pre_gen,
        media_id: t2.id,
        source: PreResolvedSource::Local,
    });
    assert!(!hub.queue_snapshot().pre_resolved_next);
}

#[tokio::test]
async fn late_backend_error_after_stop_does_not_restart_playback() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "Around The World", Some("vid-atw"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );
    coord.set_queue(vec![t1], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(gateway.resolve_calls.lock().unwrap().len(), 1);

    coord.stop().await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;

    // A late backend error after Stop must never trigger the auto-retry branch.
    backend.emit_error("late disconnect");
    tokio::time::timeout(TEST_TIMEOUT, async {
        while !backend.events_tx.is_empty() {
            tokio::task::yield_now().await;
        }
    })
    .await
    .unwrap();
    coord.set_volume(0.8).await.unwrap();
    assert_eq!(
        wait_watch(&mut player_rx, |s| (s.volume - 0.8).abs() < 1e-6)
            .await
            .state,
        PlaybackState::Idle
    );
    assert_eq!(
        gateway.resolve_calls.lock().unwrap().len(),
        1,
        "late error after Stop must not re-resolve or restart playback"
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn late_backend_ended_after_stop_does_not_restart_playback() {
    let store = LibraryStore::open_in_memory().unwrap();
    let t1 = make_track(&store, "Track One", Some("vid-end-1"));
    let t2 = make_track(&store, "Track Two", Some("vid-end-2"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );
    coord.set_queue(vec![t1, t2], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    coord.set_repeat_mode(RepeatMode::One).await.unwrap();
    wait_watch(&mut player_rx, |s| s.repeat_mode == RepeatMode::One).await;

    coord.stop().await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
    let resolves_before = gateway.resolve_calls.lock().unwrap().len();
    let loads_before = backend.loaded_urls.lock().unwrap().len();

    // Queued pre-stop StateChanged + Ended events arriving after Stop must neither flip
    // state back to Playing nor repeat/advance playback.
    let _ = backend.events_tx.send(BackendEvent::StateChanged(
        backend.playhead_tx.borrow().load_id,
        PlaybackState::Playing,
    ));
    backend.emit_ended();
    // Flush actor loop with a state-change barrier so queued events are fully processed.
    coord.set_volume(0.8).await.unwrap();
    wait_watch(&mut player_rx, |s| (s.volume - 0.8).abs() < 1e-6).await;

    assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);
    assert_eq!(
        gateway.resolve_calls.lock().unwrap().len(),
        resolves_before,
        "late Ended after Stop must not trigger resolution"
    );
    assert_eq!(
        backend.loaded_urls.lock().unwrap().len(),
        loads_before,
        "late Ended after Stop must not load audio"
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn toggling_twice_during_resolution_updates_the_action_without_reloading() {
    let store = LibraryStore::open_in_memory().unwrap();
    let item = make_track(&store, "A", Some("a"));
    let gateway = Arc::new(MockGateway::new());
    let (mut resolving, release) = gateway.block_resolve("a");
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![item], 0).await.unwrap();
    wait_watch(&mut resolving, |started| *started).await;
    let loading = wait_watch(&mut player, |s| s.state == PlaybackState::Loading).await;
    assert!(loading.toggle_will_pause);
    for expected in [false, true] {
        coord.toggle_play_pause().await.unwrap();
        let updated = wait_watch(&mut player, |s| s.toggle_will_pause == expected).await;
        assert_eq!(updated.state, PlaybackState::Loading);
        assert_eq!(updated.load_id, loading.load_id);
    }
    release.notify_one();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert!(playing.toggle_will_pause);
    assert_eq!(playing.load_id, loading.load_id);
    assert_eq!(*backend.load_count_tx.borrow(), 1);
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn seek_checkpoint_bridges_dispatch_until_confirmation() {
    for reported in [None, Some(29_800)] {
        let store = LibraryStore::open_in_memory().unwrap();
        let item = make_track(&store, "A", Some("a"));
        let backend = Arc::new(FakeBackend {
            defer_seek: true,
            ..FakeBackend::new()
        });
        let hub = SnapshotHub::new();
        let mut player = hub.subscribe_player();
        let mut updates = hub.subscribe_paused_playhead();
        let coord = PlaybackCoordinator::spawn(
            store,
            Arc::new(MockGateway::new()),
            backend.clone(),
            hub.clone(),
            CoordinatorConfig::default(),
        );
        coord.set_queue(vec![item.clone()], 0).await.unwrap();
        let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
        backend.emit_playhead(1000);
        backend
            .events_tx
            .send(BackendEvent::StateChanged(
                playing.load_id.unwrap(),
                PlaybackState::Buffering,
            ))
            .unwrap();
        let buffering = wait_watch(&mut player, |s| s.state == PlaybackState::Buffering).await;
        assert!(buffering.seekable);
        assert!(
            coord
                .seek_for_selection(item.id, playing.load_id, 30_000)
                .await
                .unwrap()
        );
        if let Some(position) = reported {
            let before = *updates.borrow_and_update();
            let seek_id = backend.last_seek_id();
            backend.playhead_tx.send_modify(|sample| {
                sample.seek_id = seek_id;
                sample.position_ms = position;
                sample.is_playing = false;
            });
            wait_watch(&mut updates, |v| *v > before).await;
        }
        coord.suspend().await.unwrap();
        assert_eq!(
            hub.player_snapshot().resume_position_ms,
            Some(reported.unwrap_or(30_000))
        );
        tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
            .await
            .unwrap()
            .unwrap();
    }
}

#[tokio::test]
async fn seek_checkpoint_survives_automatic_retry_and_manual_resume() {
    let store = LibraryStore::open_in_memory().unwrap();
    let item = make_track(&store, "A", Some("a"));
    let backend = Arc::new(FakeBackend {
        defer_seek: true,
        ..FakeBackend::new()
    });
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![item.clone()], 0).await.unwrap();
    let mut playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    for (from, target, manual) in [(1_000, 30_000, false), (31_000, 5_000, true)] {
        backend.emit_playhead(from);
        let load = playing.load_id;
        assert!(
            coord
                .seek_for_selection(item.id.clone(), load, target)
                .await
                .unwrap()
        );
        backend.emit_error("stream expired before seek report");
        // Only the first error retries automatically.
        if manual {
            let error = wait_watch(&mut player, |s| s.state == PlaybackState::Error).await;
            assert_eq!(error.resume_position_ms, Some(target));
            coord.play().await.unwrap();
        }
        playing = wait_watch(&mut player, |s| {
            s.state == PlaybackState::Playing && s.load_id != load
        })
        .await;
        assert_eq!(
            backend.loaded_start_positions_ms.lock().unwrap().last(),
            Some(&target)
        );
    }
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn toggle_pauses_a_confirmed_buffering_track_without_reloading() {
    let store = LibraryStore::open_in_memory().unwrap();
    let item = make_track(&store, "A", Some("a"));
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![item], 0).await.unwrap();
    let first = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    backend
        .events_tx
        .send(BackendEvent::StateChanged(
            first.load_id.unwrap(),
            PlaybackState::Buffering,
        ))
        .unwrap();
    let buffering = wait_watch(&mut player, |s| s.state == PlaybackState::Buffering).await;
    assert!(buffering.toggle_will_pause);
    coord.toggle_play_pause().await.unwrap();
    let paused = wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
    assert!(!paused.toggle_will_pause);
    assert_eq!(paused.load_id, first.load_id);
    assert_eq!(*backend.load_count_tx.borrow(), 1);
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn failed_stop_pauses_the_old_source_and_defers_loading_until_retry() {
    let store = LibraryStore::open_in_memory().unwrap();
    let a = make_track(&store, "A", Some("a"));
    let b = make_track(&store, "B", Some("b"));
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![a, b.clone()], 0).await.unwrap();
    let first = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let mut events = backend.subscribe_events();
    backend.fail_next_stop.store(true, Ordering::SeqCst);
    coord.remove_at(0).await.unwrap();
    let failure = wait_watch(&mut player, |s| s.state == PlaybackState::Error).await;
    assert_eq!(failure.current_item.unwrap().id, b.id);
    assert!(matches!(failure.last_error, Some(CoreError::Playback(_))));
    assert!(matches!(
        events.try_recv(),
        Ok(BackendEvent::StateChanged(id, PlaybackState::Paused)) if Some(id) == first.load_id
    ));
    assert_eq!(*backend.load_count_tx.borrow(), 1);
    coord.play().await.unwrap();
    let retry = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(retry.current_item.unwrap().id, b.id);
    assert_eq!(*backend.load_count_tx.borrow(), 2);
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn skip_silences_the_old_track_before_resolution_and_honors_pause() {
    let store = LibraryStore::open_in_memory().unwrap();
    let a = make_track(&store, "A", Some("a"));
    let b = make_track(&store, "B", Some("b"));
    let gateway = Arc::new(MockGateway::new());
    let (mut resolving, release) = gateway.block_resolve("b");
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );
    coord
        .set_queue(vec![a.clone(), b.clone()], 0)
        .await
        .unwrap();
    let first = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let first_id = first.load_id.unwrap();
    backend.emit_playhead(42_000);
    let mut events = backend.subscribe_events();
    coord.next().await.unwrap();
    wait_watch(&mut resolving, |started| *started).await;
    assert!(matches!(
        events.try_recv(),
        Ok(BackendEvent::StateChanged(id, PlaybackState::Idle)) if id == first_id
    ));
    backend
        .events_tx
        .send(BackendEvent::Ended(first_id))
        .unwrap();
    coord.toggle_play_pause().await.unwrap();
    tokio::time::timeout(TEST_TIMEOUT, coord.wait_until_ready())
        .await
        .unwrap()
        .unwrap();
    release.notify_one();
    let second = wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
    assert_eq!(second.current_item.unwrap().id, b.id);
    assert_ne!(second.load_id, first.load_id);
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
    let history = store.recent_history(Universe::Music, 2).unwrap();
    assert_eq!(history.len(), 1);
    assert_eq!(history[0].0.media_id, a.id);
    assert_eq!(history[0].0.played_ms, 42_000);
}

#[tokio::test]
async fn stalled_switch_then_stop_attributes_progress_and_history_only_to_loaded_track() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track_a = make_track(&store, "Track A", Some("vid-stalled-a"));
    let track_b = make_track(&store, "Track B", Some("vid-stalled-b"));

    let gateway = Arc::new(MockGateway::new());
    let (mut b_started_rx, _b_release) = gateway.block_resolve("vid-stalled-b");
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord
        .set_queue(vec![track_a.clone(), track_b.clone()], 0)
        .await
        .unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
    })
    .await;

    // Track A advances to 42 s, then we switch to track B whose resolution is blocked.
    backend.emit_playhead(42_000);
    coord.next().await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Loading
            && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
    })
    .await;
    wait_watch(&mut b_started_rx, |&started| started).await;

    // Playhead still reflects A's 42 s when Stop arrives before B confirms load.
    assert_eq!(coord.playhead_watch().borrow().position_ms, 42_000);
    coord.stop().await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
    coord.flush_persistence().await;

    let progress = store.recent_progress(Universe::Music, 10).unwrap();
    assert_eq!(
        progress.len(),
        1,
        "only confirmed track A may have progress"
    );
    assert_eq!(progress[0].0.id, track_a.id);
    assert_eq!(progress[0].1.position_ms, 42_000);
    assert!(!progress[0].1.completed);
    assert!(
        progress.iter().all(|(item, _)| item.id != track_b.id),
        "unloaded track B must have zero progress rows"
    );

    let history = store.recent_history(Universe::Music, 10).unwrap();
    assert_eq!(history.len(), 1, "only confirmed track A may have history");
    assert_eq!(history[0].0.media_id, track_a.id);
    assert_eq!(history[0].0.played_ms, 42_000);
    assert!(!history[0].0.completed);
    assert!(
        history
            .iter()
            .all(|(entry, _)| entry.media_id != track_b.id),
        "unloaded track B must have zero history rows"
    );

    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn rapid_skips_before_confirmation_skip_stalled_track_progress_and_history() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track_a = make_track(&store, "Track A", Some("vid-skip-a"));
    let track_b = make_track(&store, "Track B", Some("vid-skip-b"));
    let track_c = make_track(&store, "Track C", Some("vid-skip-c"));

    let gateway = Arc::new(MockGateway::new());
    let (mut b_started_rx, _b_release) = gateway.block_resolve("vid-skip-b");
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord
        .set_queue(vec![track_a.clone(), track_b.clone(), track_c.clone()], 0)
        .await
        .unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
    })
    .await;

    // Play A to 15 s -> skip to stalled B -> immediately skip to C.
    backend.emit_playhead(15_000);
    coord.next().await.unwrap();
    wait_watch(&mut b_started_rx, |&started| started).await;
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Loading
            && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
    })
    .await;

    coord.next().await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track_c.id)
    })
    .await;

    // Play C to 20 s -> Stop.
    backend.emit_playhead(20_000);
    coord.stop().await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
    coord.flush_persistence().await;

    let progress = store.recent_progress(Universe::Music, 10).unwrap();
    assert_eq!(progress.len(), 2, "only A and C may have progress rows");
    let prog_a = progress
        .iter()
        .find(|(item, _)| item.id == track_a.id)
        .expect("track A progress present");
    let prog_c = progress
        .iter()
        .find(|(item, _)| item.id == track_c.id)
        .expect("track C progress present");
    assert_eq!(prog_a.1.position_ms, 15_000);
    assert_eq!(prog_c.1.position_ms, 20_000);
    assert!(
        progress.iter().all(|(item, _)| item.id != track_b.id),
        "skipped unloaded track B must have zero progress rows"
    );

    let history = store.recent_history(Universe::Music, 10).unwrap();
    assert_eq!(history.len(), 2, "only A and C may have history rows");
    let hist_a: Vec<_> = history
        .iter()
        .filter(|(e, _)| e.media_id == track_a.id)
        .collect();
    let hist_b: Vec<_> = history
        .iter()
        .filter(|(e, _)| e.media_id == track_b.id)
        .collect();
    let hist_c: Vec<_> = history
        .iter()
        .filter(|(e, _)| e.media_id == track_c.id)
        .collect();
    assert_eq!(hist_a.len(), 1);
    assert_eq!(hist_a[0].0.played_ms, 15_000);
    assert!(hist_b.is_empty(), "track B must have zero history rows");
    assert_eq!(hist_c.len(), 1);
    assert_eq!(hist_c[0].0.played_ms, 20_000);

    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn ended_track_marks_completed_without_attributing_elapsed_position_to_unloaded_next() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track_a = make_track(&store, "Track A", Some("vid-eof-a"));
    let track_b = make_track(&store, "Track B", Some("vid-eof-b"));

    let gateway = Arc::new(MockGateway::new());
    let (mut b_started_rx, b_release) = gateway.block_resolve("vid-eof-b");
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord
        .set_queue(vec![track_a.clone(), track_b.clone()], 0)
        .await
        .unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
    })
    .await;

    // Track A plays to completion and auto-advances to track B (which is blocked resolving).
    backend.emit_playhead(180_000);
    backend.emit_ended();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Loading
            && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
    })
    .await;
    wait_watch(&mut b_started_rx, |&started| started).await;

    // While B is still resolving and playhead still holds A's 180 s, neither Pause nor a
    // duplicate Ended event may attribute A's position to B.
    coord.pause().await.unwrap();
    backend.emit_ended();
    coord.flush_persistence().await;

    let progress_before_b = store.recent_progress(Universe::Music, 10).unwrap();
    assert_eq!(progress_before_b.len(), 1);
    assert_eq!(progress_before_b[0].0.id, track_a.id);
    assert_eq!(progress_before_b[0].1.position_ms, 180_000);
    assert!(progress_before_b[0].1.completed);
    assert!(
        progress_before_b
            .iter()
            .all(|(item, _)| item.id != track_b.id),
        "track B must not inherit A's elapsed position before B confirms load"
    );

    let history_before_b = store.recent_history(Universe::Music, 10).unwrap();
    assert_eq!(history_before_b.len(), 1);
    assert_eq!(history_before_b[0].0.media_id, track_a.id);
    assert_eq!(history_before_b[0].0.played_ms, 180_000);
    assert!(history_before_b[0].0.completed);

    // The pause requested while B was resolving must carry through to its new load.
    backend.emit_playhead(0);
    b_release.notify_waiters();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Paused
            && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
    })
    .await;

    backend.emit_playhead(5_000);
    coord.stop().await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Idle).await;
    coord.flush_persistence().await;

    let progress_after_b = store.recent_progress(Universe::Music, 10).unwrap();
    assert_eq!(progress_after_b.len(), 2);
    let prog_a = progress_after_b
        .iter()
        .find(|(item, _)| item.id == track_a.id)
        .expect("track A progress present");
    let prog_b = progress_after_b
        .iter()
        .find(|(item, _)| item.id == track_b.id)
        .expect("track B progress present");
    assert_eq!(prog_a.1.position_ms, 180_000);
    assert!(prog_a.1.completed);
    assert_eq!(prog_b.1.position_ms, 5_000);
    assert!(!prog_b.1.completed);

    let history_after_b = store.recent_history(Universe::Music, 10).unwrap();
    assert_eq!(history_after_b.len(), 2);
    let hist_b = history_after_b
        .iter()
        .find(|(e, _)| e.media_id == track_b.id)
        .expect("track B history present");
    assert_eq!(hist_b.0.played_ms, 5_000);
    assert!(!hist_b.0.completed);

    coord.shutdown().await.unwrap();
}

fn verification_required_candidate(provider_id: &str, item: &MediaItem) -> TrackCandidate {
    let mut hints = EditionHints::default();
    hints.labels.push("requires_audio_verification".into());
    TrackCandidate {
        provider_id: provider_id.into(),
        title: item.title.clone(),
        artists: item.artists.clone(),
        album: item.album.clone(),
        duration_ms: item.duration_ms,
        isrc: item.isrc.clone(),
        artwork_url: None,
        edition_hints: hints,
    }
}

fn safe_candidate(provider_id: &str, item: &MediaItem) -> TrackCandidate {
    TrackCandidate {
        provider_id: provider_id.into(),
        title: item.title.clone(),
        artists: item.artists.clone(),
        album: item.album.clone(),
        duration_ms: item.duration_ms,
        isrc: item.isrc.clone(),
        artwork_url: None,
        edition_hints: EditionHints::default(),
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn matcher_needs_audio_verification_matched_plays_and_attaches_ref() {
    let store = LibraryStore::open_in_memory().unwrap();
    let hub = SnapshotHub::new();
    let backend = Arc::new(FakeBackend::new());
    let gateway = Arc::new(MockGateway::new());

    let track = make_track(&store, "Midnight City", None);
    gateway.set_candidates(vec![verification_required_candidate("verif-ok", &track)]);

    let seen_ids = Arc::new(Mutex::new(Vec::new()));
    let seen_clone = Arc::clone(&seen_ids);
    let cfg = CoordinatorConfig {
        audio_verifier: Some(AudioVerifier::new(move |_item, cand| {
            seen_clone.lock().unwrap().push(cand.provider_id.clone());
            Box::pin(async { AudioVerificationOutcome::Matched })
        })),
        ..CoordinatorConfig::default()
    };

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        cfg,
    );
    let mut player_rx = hub.subscribe_player();
    coord.set_queue(vec![track.clone()], 0).await.unwrap();

    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    coord.flush_persistence().await;

    assert_eq!(*seen_ids.lock().unwrap(), vec!["verif-ok".to_string()]);
    assert_eq!(*gateway.resolve_calls.lock().unwrap(), vec!["verif-ok"]);
    assert_eq!(*backend.load_count_watch().borrow(), 1);
    let refs = store.refs_for_media(&track.id).unwrap();
    assert!(
        refs.iter()
            .any(|r| r.role == RefRole::Playback && r.provider_item_id == "verif-ok")
    );

    coord.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn matcher_needs_audio_verification_rejected_uses_safe_fallback_only() {
    let store = LibraryStore::open_in_memory().unwrap();
    let hub = SnapshotHub::new();
    let backend = Arc::new(FakeBackend::new());
    let gateway = Arc::new(MockGateway::new());

    let track = make_track(&store, "Genesis", None);
    // Top candidate requires verification (higher score via ISRC), second is a safe auto-accept fallback.
    let mut risky = verification_required_candidate("risky-vid", &track);
    risky.isrc = Some("FRZ010700010".into());
    let mut item_with_isrc = track.clone();
    item_with_isrc.isrc = Some("FRZ010700010".into());
    store.upsert_media_item(&item_with_isrc).unwrap();
    let mut fallback = safe_candidate("safe-fallback", &item_with_isrc);
    fallback.isrc = None;
    gateway.set_candidates(vec![risky, fallback]);

    let cfg = CoordinatorConfig {
        audio_verifier: Some(AudioVerifier::new(|_, _| {
            Box::pin(async { AudioVerificationOutcome::Rejected })
        })),
        ..CoordinatorConfig::default()
    };

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        cfg,
    );
    let mut player_rx = hub.subscribe_player();
    coord
        .set_queue(vec![item_with_isrc.clone()], 0)
        .await
        .unwrap();

    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    coord.flush_persistence().await;

    assert_eq!(
        *gateway.resolve_calls.lock().unwrap(),
        vec!["safe-fallback"]
    );
    assert_eq!(*backend.load_count_watch().borrow(), 1);
    let refs = store.refs_for_media(&item_with_isrc.id).unwrap();
    assert!(
        refs.iter()
            .any(|r| r.role == RefRole::Playback && r.provider_item_id == "safe-fallback")
    );

    coord.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn matcher_needs_audio_verification_rejected_without_fallback_returns_no_match() {
    let store = LibraryStore::open_in_memory().unwrap();
    let hub = SnapshotHub::new();
    let backend = Arc::new(FakeBackend::new());
    let gateway = Arc::new(MockGateway::new());

    let track = make_track(&store, "Strobe", None);
    gateway.set_candidates(vec![verification_required_candidate("risky-only", &track)]);

    let cfg = CoordinatorConfig {
        audio_verifier: Some(AudioVerifier::new(|_, _| {
            Box::pin(async { AudioVerificationOutcome::Rejected })
        })),
        ..CoordinatorConfig::default()
    };

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        cfg,
    );
    let mut player_rx = hub.subscribe_player();
    coord.set_queue(vec![track.clone()], 0).await.unwrap();

    let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    assert!(matches!(snap.last_error, Some(CoreError::NoMatch)));
    coord.flush_persistence().await;

    assert!(gateway.resolve_calls.lock().unwrap().is_empty());
    assert_eq!(*backend.load_count_watch().borrow(), 0);
    assert!(store.refs_for_media(&track.id).unwrap().is_empty());

    coord.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn matcher_needs_audio_verification_unavailable_surfaces_needs_review_and_never_plays() {
    for explicit_verifier in [false, true] {
        let store = LibraryStore::open_in_memory().unwrap();
        let hub = SnapshotHub::new();
        let backend = Arc::new(FakeBackend::new());
        let gateway = Arc::new(MockGateway::new());

        let track = make_track(&store, "Intro", None);
        gateway.set_candidates(vec![verification_required_candidate("unverified", &track)]);

        let cfg = CoordinatorConfig {
            audio_verifier: explicit_verifier.then(|| {
                AudioVerifier::new(|_, _| Box::pin(async { AudioVerificationOutcome::Unavailable }))
            }),
            ..CoordinatorConfig::default()
        };

        let coord = PlaybackCoordinator::spawn(
            store.clone(),
            gateway.clone(),
            backend.clone(),
            hub.clone(),
            cfg,
        );
        let mut player_rx = hub.subscribe_player();
        coord.set_queue(vec![track.clone()], 0).await.unwrap();

        let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
        assert!(
            matches!(snap.last_error, Some(CoreError::MatchNeedsReview)),
            "explicit_verifier={explicit_verifier}: expected MatchNeedsReview, got {:?}",
            snap.last_error
        );
        coord.flush_persistence().await;

        assert!(gateway.resolve_calls.lock().unwrap().is_empty());
        assert_eq!(*backend.load_count_watch().borrow(), 0);
        assert!(store.refs_for_media(&track.id).unwrap().is_empty());

        coord.shutdown().await.unwrap();
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn matcher_direct_needs_review_surfaces_match_needs_review_without_playback() {
    let store = LibraryStore::open_in_memory().unwrap();
    let hub = SnapshotHub::new();
    let backend = Arc::new(FakeBackend::new());
    let gateway = Arc::new(MockGateway::new());

    let mut track = make_track(&store, "Midnight City", None);
    track.duration_ms = Some(243_000);
    store.upsert_media_item(&track).unwrap();
    // Ambiguous score in [0.56, 0.78): partial title + artist match, missing duration/album.
    let mut review_cand = safe_candidate("ambiguous-vid", &track);
    review_cand.title = "Midnight City Extended Cut".into();
    review_cand.duration_ms = Some(218_000);
    review_cand.album = None;
    let outcome = rank_candidates(
        &MatchTarget {
            title: track.title.clone(),
            artists: track.artists.clone(),
            album: track.album.clone(),
            duration_ms: track.duration_ms,
            isrc: track.isrc.clone(),
            explicit: Some(track.explicit),
        },
        std::slice::from_ref(&review_cand),
        None,
    );
    assert!(
        matches!(outcome.decision, MatchDecision::NeedsReview { .. }),
        "fixture must produce NeedsReview, got {:?}",
        outcome.decision
    );
    gateway.set_candidates(vec![review_cand]);

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    let mut player_rx = hub.subscribe_player();
    coord.set_queue(vec![track.clone()], 0).await.unwrap();

    let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    assert!(matches!(snap.last_error, Some(CoreError::MatchNeedsReview)));
    coord.flush_persistence().await;

    assert!(gateway.resolve_calls.lock().unwrap().is_empty());
    assert_eq!(*backend.load_count_watch().borrow(), 0);
    assert!(store.refs_for_media(&track.id).unwrap().is_empty());

    coord.shutdown().await.unwrap();
}

use crate::fingerprint::tests::synth_music_wav_slice as synth_test_wav;

async fn spawn_wav_route_server(
    routes: HashMap<String, Vec<u8>>,
) -> (String, Arc<Mutex<HashMap<String, usize>>>) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let routes = Arc::new(routes);
    let hits = Arc::new(Mutex::new(HashMap::new()));
    let hits_bg = Arc::clone(&hits);
    tokio::spawn(async move {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else {
                break;
            };
            let routes = Arc::clone(&routes);
            let hits = Arc::clone(&hits_bg);
            tokio::spawn(async move {
                let mut req_buf = [0u8; 2048];
                let n = sock.read(&mut req_buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&req_buf[..n]);
                let path = req
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("/");
                *hits.lock().unwrap().entry(path.to_string()).or_insert(0) += 1;
                if let Some(body) = routes.get(path) {
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nContent-Length: {}\r\n\r\n",
                        body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                    let _ = sock.write_all(body).await;
                } else {
                    let _ = sock
                        .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n")
                        .await;
                }
                let _ = sock.shutdown().await;
            });
        }
    });
    (format!("http://{addr}"), hits)
}

fn spawn_acoustic_coordinator(
    store: &LibraryStore,
    gateway: Arc<MockGateway>,
) -> (
    PlaybackCoordinator,
    Arc<FakeBackend>,
    watch::Receiver<crate::PlayerSnapshot>,
) {
    use super::verify::{WavAudioExcerptDecoder, build_acoustic_audio_verifier};
    use crate::fingerprint::FingerprintConfig;

    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let player_rx = hub.subscribe_player();
    let verifier = build_acoustic_audio_verifier(
        Arc::new(WavAudioExcerptDecoder),
        FingerprintConfig::default(),
    );
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig {
            audio_verifier: Some(verifier),
            ..CoordinatorConfig::default()
        },
    );
    (coord, backend, player_rx)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn acoustic_verifier_matches_preview_caches_stream_and_plays_without_duplicate_resolve() {
    let routes = HashMap::from([
        ("/preview.wav".into(), synth_test_wav(77, 16.0, 3.0, 6.0)),
        ("/good.wav".into(), synth_test_wav(77, 16.0, 0.0, 16.0)),
    ]);
    let (origin, _) = spawn_wav_route_server(routes).await;

    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Contact", None);
    store
        .attach_provider_ref(&ProviderRef {
            media_id: track.id.clone(),
            plugin_id: "org.vehicoule.ytm".into(),
            role: RefRole::Catalog,
            provider_item_id: "cat-contact".into(),
            pinned_by_user: false,
            extra_json: Some(format!(r#"{{"previewUrl":"{origin}/preview.wav"}}"#)),
            updated_at_ms: 1,
        })
        .unwrap();

    let mut gateway = MockGateway::new();
    gateway.egress =
        EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
    gateway.set_candidates(vec![verification_required_candidate("verif-good", &track)]);
    gateway.set_stream_url("verif-good", format!("{origin}/good.wav"));
    let gateway = Arc::new(gateway);

    let (coord, _backend, mut player_rx) = spawn_acoustic_coordinator(&store, gateway.clone());
    coord.set_queue(vec![track.clone()], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    coord.flush_persistence().await;

    // StreamUrlCache must satisfy playback after verification with a single resolve call.
    assert_eq!(
        *gateway.resolve_calls.lock().unwrap(),
        vec!["verif-good".to_string()]
    );
    let refs = store.refs_for_media(&track.id).unwrap();
    assert!(
        refs.iter()
            .any(|r| r.role == RefRole::Playback && r.provider_item_id == "verif-good")
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn acoustic_verifier_web_recovery_rejects_wrong_upload_and_accepts_verified_match() {
    let routes = HashMap::from([
        ("/preview.wav".into(), synth_test_wav(333, 16.0, 2.0, 6.0)),
        ("/wrong.wav".into(), synth_test_wav(999, 16.0, 0.0, 16.0)),
        ("/right.wav".into(), synth_test_wav(333, 16.0, 0.0, 16.0)),
    ]);
    let (origin, hits) = spawn_wav_route_server(routes).await;

    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Motherboard", None);
    store
        .attach_provider_ref(&ProviderRef {
            media_id: track.id.clone(),
            plugin_id: "org.vehicoule.ytm".into(),
            role: RefRole::Catalog,
            provider_item_id: "cat-mb".into(),
            pinned_by_user: false,
            extra_json: Some(format!(r#"{{"preview_url":"{origin}/preview.wav"}}"#)),
            updated_at_ms: 1,
        })
        .unwrap();

    let mut gateway = MockGateway::new();
    gateway.egress =
        EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
    // Standard pass yields NoMatch; verification_only web recovery yields [wrong, right].
    gateway.set_candidates(Vec::new());
    gateway.set_recovery_candidates(vec![
        verification_required_candidate("web-wrong", &track),
        verification_required_candidate("web-right", &track),
    ]);
    gateway.set_stream_url("web-wrong", format!("{origin}/wrong.wav"));
    gateway.set_stream_url("web-right", format!("{origin}/right.wav"));
    let gateway = Arc::new(gateway);

    let (coord, backend, mut player_rx) = spawn_acoustic_coordinator(&store, gateway);
    coord.set_queue(vec![track.clone()], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    coord.flush_persistence().await;

    assert_eq!(
        *backend.loaded_urls.lock().unwrap(),
        vec![format!("{origin}/right.wav")]
    );
    // Reference preview must be fetched and fingerprinted once across both recovery candidates.
    assert_eq!(hits.lock().unwrap().get("/preview.wav").copied(), Some(1));
    let refs = store.refs_for_media(&track.id).unwrap();
    assert!(
        refs.iter()
            .any(|r| r.role == RefRole::Playback && r.provider_item_id == "web-right")
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn acoustic_verifier_surfaces_needs_review_without_resolving_when_no_reference_exists() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "No Preview Track", None);
    let gateway = Arc::new(MockGateway::new());
    gateway.set_candidates(vec![verification_required_candidate(
        "web-unverified",
        &track,
    )]);

    let (coord, backend, mut player_rx) = spawn_acoustic_coordinator(&store, gateway.clone());
    coord.set_queue(vec![track], 0).await.unwrap();
    let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    assert!(matches!(snap.last_error, Some(CoreError::MatchNeedsReview)));
    assert!(gateway.resolve_calls.lock().unwrap().is_empty());
    assert_eq!(*backend.load_count_watch().borrow(), 0);
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn play_and_toggle_play_pause_recover_after_error_and_preserve_position() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Recovery Track", Some("vid-recover"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut loads_rx = backend.load_count_watch();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    // First load + auto-retry both fail -> PlaybackState::Error with loaded_track = None.
    backend.fail_loads.store(2, Ordering::SeqCst);
    coord.set_queue(vec![track.clone()], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    assert_eq!(*loads_rx.borrow(), 2);

    // Pressing Play must reload the track instead of calling backend.play() on a stopped player.
    coord.play().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n >= 3).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    // Simulate mid-track failure on a non-retryable error at 47_500 ms -> Error.
    backend.emit_playhead(47_500);
    backend.emit_core_error(CoreError::Egress(EgressError::PolicyDenied(
        "denied".into(),
    )));
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    assert_eq!(
        *loads_rx.borrow(),
        3,
        "non-retryable PolicyDenied must not auto-retry"
    );

    // Pressing TogglePlayPause after Error must reload and resume at 47_500 ms.
    coord.toggle_play_pause().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n >= 4).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *backend
            .loaded_start_positions_ms
            .lock()
            .unwrap()
            .last()
            .unwrap(),
        47_500
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn auto_retry_preserves_mid_track_position_and_skips_revoked_errors() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "MidTrack Retry", Some("vid-mid"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut loads_rx = backend.load_count_watch();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord.set_queue(vec![track], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(*backend.loaded_start_positions_ms.lock().unwrap(), vec![0]);

    // Advance playhead to 83_000 ms, then emit a retryable mid-track playback error.
    backend.emit_playhead(83_000);
    backend.emit_error("HTTP 403 expired stream URL");
    wait_watch(&mut loads_rx, |&n| n >= 2).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![0, 83_000],
        "automatic mid-track retry must resume at reached position"
    );

    // Now test Revoked on a fresh track: must NOT retry at all.
    let resolves_before = gateway.resolve_calls.lock().unwrap().len();
    let track2 = make_track(&store, "Revoked Track", Some("vid-rev"));
    coord.set_queue(vec![track2], 0).await.unwrap();
    wait_watch(&mut loads_rx, |&n| n >= 3).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        gateway.resolve_calls.lock().unwrap().len(),
        resolves_before + 1
    );

    backend.emit_core_error(CoreError::Revoked);
    let snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    assert!(matches!(snap.last_error, Some(CoreError::Revoked)));
    assert_eq!(
        gateway.resolve_calls.lock().unwrap().len(),
        resolves_before + 1,
        "Revoked error must never trigger a futile stream retry"
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn periodic_progress_persistence_checkpoints_during_playback_without_duplicating_history() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Long Podcast", Some("vid-pod"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            progress_persist_interval: Duration::from_millis(25),
            ..CoordinatorConfig::default()
        },
    );

    coord.set_queue(vec![track.clone()], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    backend.emit_playhead(25_000);
    tokio::time::timeout(TEST_TIMEOUT, async {
        loop {
            coord.flush_persistence().await;
            let prog = store.recent_progress(Universe::Music, 5).unwrap();
            if prog
                .iter()
                .any(|(m, p)| m.id == track.id && p.position_ms == 25_000)
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(15)).await;
        }
    })
    .await
    .expect("timed out waiting for periodic progress checkpoint");

    // Periodic bookmark must NOT insert premature play_history rows.
    assert!(store.recent_history(Universe::Music, 5).unwrap().is_empty());

    // Advance playhead and confirm a second periodic checkpoint overwrites position.
    backend.emit_playhead(60_000);
    tokio::time::timeout(TEST_TIMEOUT, async {
        loop {
            coord.flush_persistence().await;
            let prog = store.recent_progress(Universe::Music, 5).unwrap();
            if prog
                .iter()
                .any(|(m, p)| m.id == track.id && p.position_ms == 60_000)
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(15)).await;
        }
    })
    .await
    .expect("timed out waiting for updated periodic progress checkpoint");

    assert!(store.recent_history(Universe::Music, 5).unwrap().is_empty());

    // Shutdown flushes exactly one play_history row.
    coord.shutdown().await.unwrap();
    let hist = store.recent_history(Universe::Music, 5).unwrap();
    assert_eq!(hist.len(), 1);
    assert_eq!(hist[0].0.played_ms, 60_000);
}

#[tokio::test]
async fn coordinator_shuffle_preserves_order_on_mutations_and_supports_entry_ids() {
    let store = LibraryStore::open_in_memory().unwrap();
    let tracks: Vec<MediaItem> = (0..6)
        .map(|i| make_track(&store, &format!("Track {i}"), Some(&format!("vid-{i}"))))
        .collect();
    let urgent = make_track(&store, "Play Next Urgent", Some("vid-urgent"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut queue_rx = hub.subscribe_queue();
    let mut loads_rx = backend.load_count_watch();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend,
        hub.clone(),
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );
    coord.set_queue(tracks, 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;

    coord.toggle_shuffle().await.unwrap();
    wait_watch(&mut player_rx, |s| s.shuffle).await;
    let shuffled = hub.queue_snapshot();
    assert_eq!(shuffled.current_index, Some(0));
    assert_eq!(
        shuffled.current_entry_id,
        Some(shuffled.entries[0].entry_id)
    );
    let tail_ids: Vec<u64> = shuffled.entries[1..].iter().map(|e| e.entry_id).collect();

    // Enqueue Next in shuffle mode inserts at slot 1 without reshuffling tail_ids.
    coord.enqueue_next(urgent.clone()).await.unwrap();
    let after_enqueue = wait_watch(&mut queue_rx, |q| q.entries.len() == 7).await;
    assert_eq!(after_enqueue.entries[1].media_id, urgent.id);
    assert_eq!(
        after_enqueue.entries[2..]
            .iter()
            .map(|e| e.entry_id)
            .collect::<Vec<_>>(),
        tail_ids
    );

    // Calling Next plays the enqueued-next track immediately!
    let loads_before = *loads_rx.borrow();
    coord.next().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    let playing_urgent = wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == urgent.id)
    })
    .await;
    assert_eq!(playing_urgent.current_item.unwrap().id, urgent.id);

    // Jump by stable entry_id jumps to the exact target even after queue mutations.
    let target_entry_id = tail_ids[2];
    let target_media_id = after_enqueue
        .entries
        .iter()
        .find(|e| e.entry_id == target_entry_id)
        .unwrap()
        .media_id
        .clone();
    let loads_before = *loads_rx.borrow();
    coord.jump_to_entry(target_entry_id).await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    let jumped = wait_watch(&mut queue_rx, |q| {
        q.current_entry_id == Some(target_entry_id)
    })
    .await;
    assert_eq!(
        jumped.entries[jumped.current_index.unwrap()].media_id,
        target_media_id
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn multi_provider_fallback_iterates_eligible_providers_deterministically() {
    struct MultiProviderGateway {
        egress: EgressClient,
        grant: GrantToken,
        first_mode: Mutex<&'static str>,
        calls: Mutex<Vec<String>>,
    }

    impl ProviderGateway for MultiProviderGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            vec![
                ProviderDescriptor {
                    id: "org.vehicoule.alpha".into(),
                    name: "Alpha".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["candidates".into(), "resolve-stream".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.beta".into(),
                    name: "Beta".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["candidates".into(), "resolve-stream".into()],
                },
            ]
        }

        fn search<'a>(
            &'a self,
            _: &'a str,
            _: SearchInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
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
            plugin_id: &'a str,
            input: CandidatesInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
            self.calls.lock().unwrap().push(plugin_id.to_string());
            let mode = *self.first_mode.lock().unwrap();
            let pid = plugin_id.to_string();
            Box::pin(async move {
                if pid == "org.vehicoule.alpha" {
                    return match mode {
                        "no_match" => Ok(CandidatesOutput {
                            candidates: Vec::new(),
                        }),
                        "timeout" => Err(CoreError::Egress(EgressError::UpstreamTimeout(
                            "alpha timed out".into(),
                        ))),
                        _ => Ok(CandidatesOutput {
                            candidates: Vec::new(),
                        }),
                    };
                }
                Ok(CandidatesOutput {
                    candidates: vec![TrackCandidate {
                        provider_id: format!("beta-{}", input.title),
                        title: input.title,
                        artists: input.artists,
                        album: input.album,
                        duration_ms: input.duration_ms,
                        isrc: input.isrc,
                        artwork_url: None,
                        edition_hints: EditionHints::default(),
                    }],
                })
            })
        }
        fn resolve<'a>(
            &'a self,
            plugin_id: &'a str,
            input: ResolveInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
            let pid = plugin_id.to_string();
            Box::pin(async move {
                Ok(ResolveOutput {
                    provider_id: input.provider_id.clone(),
                    streams: vec![Stream {
                        url: format!("https://example.com/{pid}/{}.opus", input.provider_id),
                        mime: "audio/webm".into(),
                        codec: Some("opus".into()),
                        bitrate: Some(160_000),
                        expires_at: Some((now_epoch_ms() / 1_000 + 3_600) as u64),
                        content_length: Some(1_000_000),
                        itag: None,
                        is_progressive: Some(true),
                    }],
                    client_used: None,
                })
            })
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
            Some((self.egress.clone(), self.grant.clone()))
        }
    }

    let store = LibraryStore::open_in_memory().unwrap();
    let gw = Arc::new(MultiProviderGateway {
        egress: EgressClient::new(HostAllowlist::parse(&["example.com"]).unwrap()).unwrap(),
        grant: GrantToken::new(),
        first_mode: Mutex::new("no_match"),
        calls: Mutex::new(Vec::new()),
    });
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gw.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    // 1. Alpha returns NoMatch -> falls back cleanly to Beta.
    let track1 = make_track(&store, "FallbackOne", None);
    coord.set_queue(vec![track1], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *gw.calls.lock().unwrap(),
        vec!["org.vehicoule.alpha", "org.vehicoule.beta"]
    );
    assert!(backend.loaded_urls.lock().unwrap()[0].contains("org.vehicoule.beta"));

    // 2. Alpha fails transiently with UpstreamTimeout -> falls back cleanly to Beta.
    *gw.first_mode.lock().unwrap() = "timeout";
    gw.calls.lock().unwrap().clear();
    let track2 = make_track(&store, "FallbackTwo", None);
    coord.set_queue(vec![track2.clone()], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track2.id)
    })
    .await;
    assert_eq!(
        *gw.calls.lock().unwrap(),
        vec!["org.vehicoule.alpha", "org.vehicoule.beta"]
    );
    assert!(backend.loaded_urls.lock().unwrap()[1].contains("org.vehicoule.beta"));

    coord.shutdown().await.unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn ingest_catalog_track_with_preview_drives_end_to_end_acoustic_verification() {
    use crate::catalog::CatalogService;
    use vehicoule_contract::CatalogTrack;

    let preview = synth_test_wav(0xCAFE_1111, 14.0, 2.0, 8.0);
    let candidate_audio = synth_test_wav(0xCAFE_1111, 14.0, 0.0, 12.0);
    let (origin, _) = spawn_wav_route_server(HashMap::from([
        ("/preview.wav".into(), preview),
        ("/cand.wav".into(), candidate_audio),
    ]))
    .await;

    let store = LibraryStore::open_in_memory().unwrap();
    let mut gateway = MockGateway::new();
    gateway.egress =
        EgressClient::new_for_loopback_tests(HostAllowlist::parse(&["example.com"]).unwrap());
    let catalog = CatalogService::new(store.clone(), Arc::new(MockGateway::new()));
    let track = catalog
        .ingest_catalog_track_with_preview(
            "org.vehicoule.ytm",
            false,
            &CatalogTrack {
                provider_id: "cat-preview-1".into(),
                title: "Preview Driven Track".into(),
                artists: vec!["Daft Punk".into()],
                album: Some("Discovery".into()),
                album_id: None,
                track_number: Some(1),
                disc_number: Some(1),
                duration_ms: Some(14_000),
                isrc: None,
                artwork_url: None,
                edition_hints: None,
            },
            None,
            Some(&format!("{origin}/preview.wav")),
            1_000,
        )
        .unwrap();

    gateway.set_candidates(vec![verification_required_candidate(
        "cand-verified",
        &track,
    )]);
    gateway.set_stream_url("cand-verified", format!("{origin}/cand.wav"));
    let gateway = Arc::new(gateway);

    let (coord, backend, mut player_rx) = spawn_acoustic_coordinator(&store, gateway);
    coord.set_queue(vec![track], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *backend.loaded_urls.lock().unwrap(),
        vec![format!("{origin}/cand.wav")]
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn coordinator_preserves_start_position_on_unconfirmed_zero_playhead_and_recovers_from_command_errors()
 {
    use std::sync::atomic::AtomicBool;

    struct HardeningBackend {
        events_tx: broadcast::Sender<BackendEvent>,
        playhead_tx: watch::Sender<PlayheadSnapshot>,
        loaded_start_positions_ms: Mutex<Vec<u64>>,
        load_count_tx: watch::Sender<usize>,
        next_load_unconfirmed_zero_error: AtomicBool,
        next_load_hold_unconfirmed: AtomicBool,
        fail_next_seek: AtomicBool,
        fail_next_pause: AtomicBool,
    }

    impl HardeningBackend {
        fn new() -> Self {
            let (events_tx, _) = broadcast::channel(32);
            let (playhead_tx, _) = watch::channel(PlayheadSnapshot::default());
            let (load_count_tx, _) = watch::channel(0);
            Self {
                events_tx,
                playhead_tx,
                loaded_start_positions_ms: Mutex::new(Vec::new()),
                load_count_tx,
                next_load_unconfirmed_zero_error: AtomicBool::new(false),
                next_load_hold_unconfirmed: AtomicBool::new(false),
                fail_next_seek: AtomicBool::new(false),
                fail_next_pause: AtomicBool::new(false),
            }
        }

        fn emit_playhead(&self, position_ms: u64) {
            self.playhead_tx.send_modify(|cur| {
                cur.position_ms = position_ms;
                cur.duration_ms = Some(180_000);
                cur.is_playing = true;
                cur.updated_at_ms = now_epoch_ms();
            });
        }

        fn emit_error(&self, msg: &str) {
            let _ = self.events_tx.send(BackendEvent::Error(
                self.playhead_tx.borrow().load_id,
                CoreError::Playback(msg.into()),
            ));
        }

        fn emit_core_error(&self, err: CoreError) {
            let _ = self
                .events_tx
                .send(BackendEvent::Error(self.playhead_tx.borrow().load_id, err));
        }
    }

    impl PlaybackBackend for HardeningBackend {
        fn load(
            &self,
            load_id: u64,
            _source: PlaybackSource,
            start_paused: bool,
            start_position_ms: u64,
        ) -> Result<(), CoreError> {
            self.loaded_start_positions_ms
                .lock()
                .unwrap()
                .push(start_position_ms);
            self.load_count_tx.send_modify(|n| *n += 1);

            if self
                .next_load_unconfirmed_zero_error
                .swap(false, Ordering::SeqCst)
            {
                // Simulate a backend whose playhead reports 0 before confirmation and then errors.
                self.playhead_tx.send_replace(PlayheadSnapshot {
                    load_id,
                    position_ms: 0,
                    confirmed: false,
                    ..PlayheadSnapshot::default()
                });
                let _ = self.events_tx.send(BackendEvent::Error(
                    load_id,
                    CoreError::Playback("HTTP 410 before ready".into()),
                ));
                return Ok(());
            }

            if self
                .next_load_hold_unconfirmed
                .swap(false, Ordering::SeqCst)
            {
                self.playhead_tx.send_replace(PlayheadSnapshot {
                    load_id,
                    position_ms: 0,
                    confirmed: false,
                    ..PlayheadSnapshot::default()
                });
                return Ok(());
            }

            self.playhead_tx.send_replace(PlayheadSnapshot {
                load_id,
                position_ms: start_position_ms,
                confirmed: true,
                is_playing: !start_paused,
                duration_ms: Some(180_000),
                ..PlayheadSnapshot::default()
            });
            let _ = self.events_tx.send(BackendEvent::Loaded(load_id));
            let state = if start_paused {
                PlaybackState::Paused
            } else {
                PlaybackState::Playing
            };
            let _ = self
                .events_tx
                .send(BackendEvent::StateChanged(load_id, state));
            Ok(())
        }

        fn play(&self) -> Result<(), CoreError> {
            let _ = self.events_tx.send(BackendEvent::StateChanged(
                self.playhead_tx.borrow().load_id,
                PlaybackState::Playing,
            ));
            Ok(())
        }

        fn pause(&self) -> Result<(), CoreError> {
            if self.fail_next_pause.swap(false, Ordering::SeqCst) {
                return Err(CoreError::Playback("pause ipc failed".into()));
            }
            let _ = self.events_tx.send(BackendEvent::StateChanged(
                self.playhead_tx.borrow().load_id,
                PlaybackState::Paused,
            ));
            Ok(())
        }

        fn stop(&self) -> Result<(), CoreError> {
            Ok(())
        }

        fn seek(&self, _load_id: u64, seek_id: u64, position_ms: u64) -> Result<(), CoreError> {
            if self.fail_next_seek.swap(false, Ordering::SeqCst) {
                return Err(CoreError::Playback("seek ipc failed".into()));
            }
            self.playhead_tx.send_modify(|current| {
                current.seek_id = seek_id;
                current.position_ms = position_ms;
                current.buffered_ms = position_ms + 5_000;
                current.duration_ms = Some(180_000);
                current.is_playing = true;
                current.updated_at_ms = now_epoch_ms();
            });
            Ok(())
        }

        fn set_volume(&self, _volume: f32) -> Result<(), CoreError> {
            Ok(())
        }

        fn subscribe_events(&self) -> broadcast::Receiver<BackendEvent> {
            self.events_tx.subscribe()
        }

        fn playhead_watch(&self) -> watch::Receiver<PlayheadSnapshot> {
            self.playhead_tx.subscribe()
        }
    }

    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Hardening Song", Some("vid-hard"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(HardeningBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut loads_rx = backend.load_count_tx.subscribe();

    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    // 1. Play to 42_000 ms, then trigger a transient error whose automatic retry fails BEFORE
    // confirmation with an unconfirmed playhead at 0 ms.
    coord.set_queue(vec![track.clone()], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    backend.emit_playhead(42_000);
    backend
        .next_load_unconfirmed_zero_error
        .store(true, Ordering::SeqCst);
    backend.emit_error("HTTP 403 expired");
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;

    // Manual recovery via TogglePlayPause must STILL resume at 42_000 ms (from start_position_ms).
    let loads_before = *loads_rx.borrow();
    coord.toggle_play_pause().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![0, 42_000, 42_000]
    );

    // 2. Synchronous seek() error must flush progress to SQLite, clear loaded_track, enter Error,
    // and let TogglePlayPause recover cleanly at the reached 55_000 ms position.
    backend.emit_playhead(55_000);
    backend.fail_next_seek.store(true, Ordering::SeqCst);
    coord.seek(70_000).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    coord.flush_persistence().await;
    let prog = store.recent_progress(Universe::Music, 5).unwrap();
    assert!(
        prog.iter()
            .any(|(m, p)| m.id == track.id && p.position_ms == 55_000),
        "expected progress 55_000 flushed on sync backend error, got {prog:?}"
    );

    // 3. During recovery, hold load unconfirmed and fail pause() via TogglePlayPause: must enter
    // Error while still preserving 55_000 ms, and next TogglePlayPause must recover cleanly!
    backend
        .next_load_hold_unconfirmed
        .store(true, Ordering::SeqCst);
    let loads_before = *loads_rx.borrow();
    coord.toggle_play_pause().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    backend.fail_next_pause.store(true, Ordering::SeqCst);
    coord.toggle_play_pause().await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;

    let loads_before = *loads_rx.borrow();
    coord.toggle_play_pause().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![0, 42_000, 42_000, 55_000, 55_000]
    );

    // 4. Confirmed seek to 0 followed by error must NOT revert to an earlier start_position_ms.
    coord.seek(0).await.unwrap();
    backend.emit_core_error(CoreError::Revoked);
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    let loads_before = *loads_rx.borrow();
    coord.play().await.unwrap();
    wait_watch(&mut loads_rx, |&n| n > loads_before).await;
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![0, 42_000, 42_000, 55_000, 55_000, 0]
    );

    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn resolver_sorts_unsorted_providers_deterministically_and_honors_pinned_playback_ref() {
    struct UnsortedProvidersGateway {
        egress: EgressClient,
        grant: GrantToken,
        candidate_calls: Mutex<Vec<String>>,
        resolve_calls: Mutex<Vec<(String, String)>>,
    }

    impl ProviderGateway for UnsortedProvidersGateway {
        fn active_providers(&self) -> Vec<ProviderDescriptor> {
            // Deliberately unsorted (`zebra` before `alpha`) to verify resolver sorts by `plugin_id`.
            vec![
                ProviderDescriptor {
                    id: "org.vehicoule.zebra".into(),
                    name: "Zebra".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["candidates".into(), "resolve-stream".into()],
                },
                ProviderDescriptor {
                    id: "org.vehicoule.alpha".into(),
                    name: "Alpha".into(),
                    version: "1.0.0".into(),
                    universes: vec![Universe::Music],
                    capabilities: vec!["candidates".into(), "resolve-stream".into()],
                },
            ]
        }

        fn search<'a>(
            &'a self,
            _: &'a str,
            _: SearchInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
            Box::pin(async { Err(CoreError::NoActiveProvider) })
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
            plugin_id: &'a str,
            input: CandidatesInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
            self.candidate_calls
                .lock()
                .unwrap()
                .push(plugin_id.to_string());
            let pid = plugin_id.to_string();
            Box::pin(async move {
                Ok(CandidatesOutput {
                    candidates: vec![TrackCandidate {
                        provider_id: format!("{pid}-{}", input.title),
                        title: input.title,
                        artists: input.artists,
                        album: input.album,
                        duration_ms: input.duration_ms,
                        isrc: input.isrc,
                        artwork_url: None,
                        edition_hints: EditionHints::default(),
                    }],
                })
            })
        }
        fn resolve<'a>(
            &'a self,
            plugin_id: &'a str,
            input: ResolveInput,
            _: CallCancel,
        ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
            self.resolve_calls
                .lock()
                .unwrap()
                .push((plugin_id.to_string(), input.provider_id.clone()));
            let pid = plugin_id.to_string();
            Box::pin(async move {
                Ok(ResolveOutput {
                    provider_id: input.provider_id.clone(),
                    streams: vec![Stream {
                        url: format!("https://example.com/{pid}/{}.opus", input.provider_id),
                        mime: "audio/webm".into(),
                        codec: Some("opus".into()),
                        bitrate: Some(160_000),
                        expires_at: Some((now_epoch_ms() / 1_000 + 3_600) as u64),
                        content_length: Some(1_000_000),
                        itag: None,
                        is_progressive: Some(true),
                    }],
                    client_used: None,
                })
            })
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
            Some((self.egress.clone(), self.grant.clone()))
        }
    }

    let store = LibraryStore::open_in_memory().unwrap();
    let t_unpinned = make_track(&store, "SortedMatch", None);
    let t_pinned = make_track(&store, "PinnedZebra", None);
    store
        .set_playback_override(&t_pinned.id, "org.vehicoule.zebra", "zebra-pinned-id", 10)
        .unwrap();

    let gw = Arc::new(UnsortedProvidersGateway {
        egress: EgressClient::new(HostAllowlist::parse(&["example.com"]).unwrap()).unwrap(),
        grant: GrantToken::new(),
        candidate_calls: Mutex::new(Vec::new()),
        resolve_calls: Mutex::new(Vec::new()),
    });
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        gw.clone(),
        backend,
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    // Unpinned item must try `org.vehicoule.alpha` first despite gateway returning `zebra` first.
    coord
        .set_queue(vec![t_unpinned, t_pinned], 0)
        .await
        .unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item
                .as_ref()
                .is_some_and(|i| i.title == "SortedMatch")
    })
    .await;
    assert_eq!(
        *gw.candidate_calls.lock().unwrap(),
        vec!["org.vehicoule.alpha"]
    );

    // Pinned item on `zebra` resolves directly in Step 3 with zero `candidates` calls.
    coord.next().await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item
                .as_ref()
                .is_some_and(|i| i.title == "PinnedZebra")
    })
    .await;
    assert_eq!(
        *gw.candidate_calls.lock().unwrap(),
        vec!["org.vehicoule.alpha"]
    );
    assert_eq!(
        gw.resolve_calls.lock().unwrap().last().cloned(),
        Some(("org.vehicoule.zebra".into(), "zebra-pinned-id".into()))
    );

    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn previous_during_in_flight_load_ignores_stale_playhead_and_navigates_back() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track_a = make_track(&store, "Track A", Some("vid-prev-a"));
    let track_b = make_track(&store, "Track B", Some("vid-prev-b"));

    let gateway = Arc::new(MockGateway::new());
    let (mut b_started_rx, _b_release) = gateway.block_resolve("vid-prev-b");
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord
        .set_queue(vec![track_a.clone(), track_b.clone()], 0)
        .await
        .unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
    })
    .await;

    // Track A is past the 3s restart threshold; advance to Track B whose resolution stalls.
    backend.emit_playhead(45_000);
    coord.next().await.unwrap();
    wait_watch(&mut b_started_rx, |&started| started).await;
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Loading
            && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
    })
    .await;

    // Pressing Previous while B is still loading must NOT misread A's stale 45s playhead as B's
    // position; it must navigate back to A.
    coord.previous().await.unwrap();
    let back = wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
    })
    .await;
    assert_eq!(back.current_item.as_ref().map(|i| &i.id), Some(&track_a.id));

    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn revoked_grant_on_active_remote_and_identity_mismatch_fail_without_retry() {
    // 1. Revoking the active remote stream's grant before a backend Ended event must transition
    //    to PlaybackState::Error(CoreError::Revoked) instead of advancing to the next track.
    {
        let store = LibraryStore::open_in_memory().unwrap();
        let track_a = make_track(&store, "Track A", Some("vid-rev-a"));
        let track_b = make_track(&store, "Track B", Some("vid-rev-b"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );
        coord
            .set_queue(vec![track_a.clone(), track_b], 0)
            .await
            .unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
        assert_eq!(gateway.resolve_calls.lock().unwrap().len(), 1);

        gateway.grant.lock().unwrap().retire();
        backend.emit_ended();
        let err_snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
        assert!(
            matches!(err_snap.last_error, Some(CoreError::Revoked)),
            "expected CoreError::Revoked, got {:?}",
            err_snap.last_error
        );
        assert_eq!(
            err_snap.current_item.as_ref().map(|i| &i.id),
            Some(&track_a.id),
            "revoked stream must not advance queue to next track"
        );
        assert_eq!(
            gateway.resolve_calls.lock().unwrap().len(),
            1,
            "revoked stream must not auto-retry resolution"
        );
        coord.shutdown().await.unwrap();
    }

    // 2. EgressError::IdentityMismatch reported by the backend must be terminal (no auto-retry).
    {
        let store = LibraryStore::open_in_memory().unwrap();
        let track_a = make_track(&store, "Track ID", Some("vid-id-mismatch"));
        let gateway = Arc::new(MockGateway::new());
        let backend = Arc::new(FakeBackend::new());
        let hub = SnapshotHub::new();
        let mut player_rx = hub.subscribe_player();

        let coord = PlaybackCoordinator::spawn(
            store,
            gateway.clone(),
            backend.clone(),
            hub,
            CoordinatorConfig {
                pre_resolve_debounce: Duration::from_secs(60),
                ..CoordinatorConfig::default()
            },
        );
        coord.set_queue(vec![track_a], 0).await.unwrap();
        wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
        assert_eq!(gateway.resolve_calls.lock().unwrap().len(), 1);

        backend.emit_core_error(CoreError::Egress(EgressError::IdentityMismatch));
        let err_snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
        assert!(
            matches!(
                err_snap.last_error,
                Some(CoreError::Egress(EgressError::IdentityMismatch))
            ),
            "expected EgressError::IdentityMismatch, got {:?}",
            err_snap.last_error
        );
        assert_eq!(
            gateway.resolve_calls.lock().unwrap().len(),
            1,
            "IdentityMismatch must not auto-retry"
        );
        coord.shutdown().await.unwrap();
    }
}

#[tokio::test]
async fn acoustic_verifier_propagates_egress_revoked_without_swallowing() {
    struct RevokingDecoder;
    impl AudioExcerptDecoder for RevokingDecoder {
        fn decode_8khz_mono(
            &self,
            _source: PlaybackSource,
            _max_duration: Duration,
            _cancel: CallCancel,
        ) -> BoxFuture<'static, Result<crate::DecodedAudioExcerpt, CoreError>> {
            Box::pin(async { Err(CoreError::Egress(EgressError::Revoked)) })
        }
    }

    let store = LibraryStore::open_in_memory().unwrap();
    let track = crate::CatalogService::new(store.clone(), Arc::new(EmptyGateway))
        .ingest_catalog_track_with_preview(
            "org.vehicoule.ytm",
            false,
            &vehicoule_contract::CatalogTrack {
                provider_id: "cat-rev-1".into(),
                title: "Revoked Preview".into(),
                artists: vec!["Artist".into()],
                album: None,
                album_id: None,
                track_number: None,
                disc_number: None,
                duration_ms: Some(180_000),
                isrc: None,
                artwork_url: None,
                edition_hints: None,
            },
            None,
            Some("https://example.com/preview.opus"),
            1_000,
        )
        .unwrap();

    let gateway = MockGateway::new();
    gateway.set_candidates(vec![verification_required_candidate("cand-rev-1", &track)]);
    let gateway = Arc::new(gateway);
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let verifier = build_acoustic_audio_verifier(
        Arc::new(RevokingDecoder),
        crate::FingerprintConfig::default(),
    );
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend,
        hub,
        CoordinatorConfig {
            audio_verifier: Some(verifier),
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord.set_queue(vec![track], 0).await.unwrap();
    let err_snap = wait_watch(&mut player_rx, |s| s.state == PlaybackState::Error).await;
    assert!(
        matches!(
            err_snap.last_error,
            Some(CoreError::Egress(EgressError::Revoked))
        ),
        "EgressError::Revoked from acoustic decoder must abort resolution, not degrade to Unavailable (got {:?})",
        err_snap.last_error
    );
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn previous_before_confirmation_navigates_even_with_start_position_above_threshold() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track_a = make_track(&store, "Track A", Some("vid-prev-a"));
    let track_b = make_track(&store, "Track B", Some("vid-prev-b"));

    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let mut load_count_rx = backend.load_count_watch();
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::from_secs(60),
            ..CoordinatorConfig::default()
        },
    );

    coord
        .set_queue(vec![track_a.clone(), track_b.clone()], 1)
        .await
        .unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track_b.id)
    })
    .await;

    // Advance track B past the 3 s threshold, then trigger an automatic retry that remains
    // unconfirmed while carrying `start_position_ms = 45_000`.
    backend.emit_playhead(45_000);
    backend.set_auto_confirm_loads(false);
    backend.emit_error("transient stream drop");
    wait_watch(&mut load_count_rx, |&n| n >= 2).await;
    assert_eq!(backend.playhead_watch().borrow().position_ms, 45_000);
    assert!(!backend.playhead_watch().borrow().confirmed);

    // Pressing Previous before the retried load confirms must step back to track A rather than
    // issuing a seek(0) that libmpv drops prior to MPV_EVENT_FILE_LOADED.
    coord.previous().await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.current_item.as_ref().is_some_and(|i| i.id == track_a.id)
    })
    .await;
    assert_eq!(backend.seeks(), Vec::<u64>::new());
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn previous_reloads_first_track_at_zero_before_retry_confirms() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "First Track", Some("vid-prev-first"));
    let backend = Arc::new(FakeBackend::new());
    let mut load_count_rx = backend.load_count_watch();
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );

    coord.set_queue(vec![track], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    backend.emit_playhead(45_000);
    backend.set_auto_confirm_loads(false);
    backend.emit_error("transient stream drop");
    wait_watch(&mut load_count_rx, |&n| n == 2).await;
    assert_eq!(backend.playhead_watch().borrow().position_ms, 45_000);
    assert!(!backend.playhead_watch().borrow().confirmed);

    coord.previous().await.unwrap();
    wait_watch(&mut load_count_rx, |&n| n == 3).await;
    assert_eq!(backend.playhead_watch().borrow().position_ms, 0);
    assert!(backend.seeks().is_empty());
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn previous_reloads_first_track_at_zero_while_retry_is_resolving() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "First Track", Some("vid-prev-first"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let mut load_count_rx = backend.load_count_watch();
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );

    coord.set_queue(vec![track], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    let (mut retry_started, _release) = gateway.block_resolve("vid-prev-first");
    backend.emit_playhead(45_000);
    backend.emit_error("transient stream drop");
    wait_watch(&mut retry_started, |&started| started).await;
    // Let subsequent resolves run while the retry still holds the gate it captured.
    gateway
        .blocked_resolves
        .lock()
        .unwrap()
        .remove("vid-prev-first");
    assert_eq!(*load_count_rx.borrow(), 1);

    coord.previous().await.unwrap();
    wait_watch(&mut load_count_rx, |&n| n == 2).await;
    assert_eq!(backend.playhead_watch().borrow().position_ms, 0);
    assert!(backend.seeks().is_empty());
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn playback_session_restores_duplicate_entries_and_reversible_shuffle() {
    let store = LibraryStore::open_in_memory().unwrap();
    let repeated = make_track(&store, "Repeated", Some("vid-session-repeat"));
    let other = make_track(&store, "Other", Some("vid-session-other"));
    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut queue = hub.subscribe_queue();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord
        .set_queue(vec![repeated.clone(), other, repeated], 2)
        .await
        .unwrap();
    wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let original = wait_watch(&mut queue, |q| q.current_index == Some(2)).await;
    assert_ne!(original.entries[0].entry_id, original.entries[2].entry_id);
    coord.toggle_shuffle().await.unwrap();
    coord.set_repeat_mode(RepeatMode::One).await.unwrap();
    wait_watch(&mut player, |s| {
        s.shuffle && s.repeat_mode == RepeatMode::One
    })
    .await;
    let shuffled = wait_watch(&mut queue, |q| q.current_index == Some(0)).await;
    backend.emit_playhead(45_000);
    coord.shutdown().await.unwrap();

    let backend = Arc::new(FakeBackend::new());
    let mut loads = backend.load_count_watch();
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut queue = hub.subscribe_queue();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway,
        backend.clone(),
        hub.clone(),
        CoordinatorConfig {
            progress_persist_interval: Duration::ZERO,
            ..CoordinatorConfig::default()
        },
    );
    let paused = wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
    assert!(paused.shuffle);
    assert_eq!(paused.repeat_mode, RepeatMode::One);
    assert_eq!(paused.load_id, None);
    assert_eq!(
        hub.scope_playhead(*backend.playhead_watch().borrow())
            .position_ms,
        45_000
    );
    let restored = wait_watch(&mut queue, |q| q.entries.len() == 3).await;
    assert_eq!(restored.entries, shuffled.entries);
    assert_eq!(restored.current_entry_id, original.current_entry_id);
    assert_eq!(*loads.borrow(), 0);

    coord.toggle_shuffle().await.unwrap();
    let unshuffled = wait_watch(&mut queue, |q| q.current_index == Some(2)).await;
    assert_eq!(unshuffled.entries, original.entries);
    assert_eq!(unshuffled.current_entry_id, original.current_entry_id);
    coord.previous().await.unwrap();
    let restarted = wait_watch(&mut player, |s| s.resume_position_ms == Some(0)).await;
    assert_eq!(restarted.state, PlaybackState::Paused);
    assert_eq!(
        hub.queue_snapshot().current_entry_id,
        original.current_entry_id
    );
    assert_eq!(*loads.borrow(), 0);

    coord.seek(12_000).await.unwrap();
    coord.toggle_play_pause().await.unwrap();
    wait_watch(&mut loads, |&count| count == 1).await;
    assert_eq!(backend.playhead_watch().borrow().position_ms, 12_000);

    wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    coord.pause().await.unwrap();
    wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
    // This is the backend's asynchronous playhead update, with periodic checkpoints disabled.
    backend.emit_playhead(14_000);
    tokio::time::timeout(TEST_TIMEOUT, async {
        loop {
            if store
                .load_playback_session()
                .unwrap()
                .is_some_and(|session| session.position_ms == 14_000)
            {
                break;
            }
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("the paused backend playhead must reach SQLite before shutdown");
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn playback_session_discards_a_deleted_selection_and_keeps_the_remaining_queue() {
    let store = LibraryStore::open_in_memory().unwrap();
    let deleted = make_track(&store, "Deleted", Some("vid-session-deleted"));
    let survivor = make_track(&store, "Remaining", Some("vid-session-remaining"));
    let gateway = Arc::new(MockGateway::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let backend = Arc::new(FakeBackend::new());
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord
        .set_queue(vec![deleted.clone(), survivor.clone()], 0)
        .await
        .unwrap();
    wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    backend.emit_playhead(45_000);
    coord.shutdown().await.unwrap();
    assert!(store.delete_media_item(&deleted.id).unwrap());

    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut queue = hub.subscribe_queue();
    let backend = Arc::new(FakeBackend::new());
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    let restored = wait_watch(&mut queue, |q| q.entries.len() == 1).await;
    assert_eq!(restored.entries[0].media_id, survivor.id);
    assert_eq!(restored.current_entry_id, None);
    assert_eq!(hub.player_snapshot().state, PlaybackState::Idle);
    assert_eq!(
        hub.scope_playhead(*backend.playhead_watch().borrow())
            .position_ms,
        0
    );

    coord.play().await.unwrap();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(playing.current_item.unwrap().id, survivor.id);
    assert_eq!(backend.playhead_watch().borrow().position_ms, 0);
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn plugin_replacement_clears_pre_resolve_after_revoked_cache_entry_was_pruned() {
    let store = LibraryStore::open_in_memory().unwrap();
    let current = make_track(&store, "Current Track", Some("vid-current-live"));
    let next = make_track(&store, "Next Track", Some("vid-next-revoked"));
    let gateway = Arc::new(MockGateway::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut queue_rx = hub.subscribe_queue();
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway.clone(),
        Arc::new(FakeBackend::new()),
        hub.clone(),
        CoordinatorConfig {
            pre_resolve_debounce: Duration::ZERO,
            ..CoordinatorConfig::default()
        },
    );

    coord.set_queue(vec![current], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| s.state == PlaybackState::Playing).await;
    let next_grant = GrantToken::new();
    *gateway.grant.lock().unwrap() = next_grant.clone();
    coord.enqueue_next(next).await.unwrap();
    wait_watch(&mut queue_rx, |q| q.pre_resolved_next).await;

    next_grant.retire();
    let plugin_id = "org.vehicoule.ytm";
    assert!(
        !coord
            .stream_cache()
            .contains_valid(plugin_id, "vid-next-revoked", now_epoch_ms())
    );
    assert!(hub.queue_snapshot().pre_resolved_next);
    coord
        .invalidate_revoked_plugin(plugin_id.into())
        .await
        .unwrap();
    assert!(!hub.queue_snapshot().pre_resolved_next);
    assert_eq!(hub.player_snapshot().state, PlaybackState::Playing);
    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn invalidate_revoked_plugin_preserves_live_replacement_grant_and_cache() {
    let store = LibraryStore::open_in_memory().unwrap();
    let track = make_track(&store, "Replacement Track", Some("vid-live-repl"));
    let next = make_track(&store, "Next Track", Some("vid-live-next"));

    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player_rx = hub.subscribe_player();
    let mut queue_rx = hub.subscribe_queue();

    let coord = PlaybackCoordinator::spawn(
        store,
        gateway.clone(),
        backend,
        hub,
        CoordinatorConfig {
            pre_resolve_debounce: Duration::ZERO,
            ..CoordinatorConfig::default()
        },
    );

    // Load the current and upcoming tracks using the live replacement grant.
    coord.set_queue(vec![track.clone(), next], 0).await.unwrap();
    wait_watch(&mut player_rx, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|i| i.id == track.id)
    })
    .await;
    wait_watch(&mut queue_rx, |q| q.pre_resolved_next).await;

    // Seed an additional cache entry, then retire its grant as on plugin replacement.
    let revoked_grant = GrantToken::new();
    let now_ms = now_epoch_ms();
    coord.stream_cache().insert(
        "org.vehicoule.ytm".into(),
        "vid-stale-revoked".into(),
        vec![vehicoule_contract::Stream {
            url: "https://example.com/revoked.opus".into(),
            mime: "audio/webm".into(),
            codec: Some("opus".into()),
            bitrate: Some(128_000),
            expires_at: Some(((now_ms / 1_000) + 3_600) as u64),
            content_length: Some(1024),
            itag: None,
            is_progressive: Some(true),
        }],
        now_ms,
        revoked_grant.clone(),
    );
    assert!(
        coord
            .stream_cache()
            .contains_valid("org.vehicoule.ytm", "vid-stale-revoked", now_ms)
    );
    revoked_grant.retire();

    // Post-replacement cleanup must evict the revoked cache entry while preserving the
    // already-playing live grant and its valid cache entry.
    coord
        .invalidate_revoked_plugin("org.vehicoule.ytm".to_string())
        .await
        .unwrap();
    assert!(
        !coord
            .stream_cache()
            .invalidate_revoked_plugin("org.vehicoule.ytm"),
        "revoked cache entry must be evicted"
    );
    assert!(
        coord
            .stream_cache()
            .contains_valid("org.vehicoule.ytm", "vid-live-repl", now_ms),
        "live replacement cache entry must be preserved"
    );
    assert!(
        queue_rx.borrow().pre_resolved_next,
        "live replacement pre-resolve must survive revoked cache eviction"
    );
    let snap = player_rx.borrow().clone();
    assert_eq!(
        snap.state,
        PlaybackState::Playing,
        "live replacement playback must not be stopped by post-replacement cleanup"
    );

    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn guarded_commands_recheck_loading_intent_and_selection_when_dequeued() {
    let store = LibraryStore::open_in_memory().unwrap();
    let a = make_track(&store, "Track A", Some("ra"));
    let b = make_track(&store, "Track B", Some("rb"));
    let c = make_track(&store, "Track C", Some("rc"));
    let gateway = Arc::new(MockGateway::new());
    let (mut resolving, release) = gateway.block_resolve("ra");
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord.wait_until_ready().await.unwrap();

    assert!(
        coord
            .set_queue_for_selection(vec![a.clone()], 0, None, None)
            .await
            .unwrap()
    );
    wait_watch(&mut resolving, |started| *started).await;
    let loading = wait_watch(&mut player, |s| s.state == PlaybackState::Loading).await;
    let load1 = loading.load_id.expect("loading gen");
    assert!(loading.toggle_will_pause);

    // Two concurrent pause toggles for the same loading state: only one may apply, never flipping back.
    let (first, second) = tokio::join!(
        coord.toggle_play_pause_for_selection(a.id.clone(), Some(load1), true),
        coord.toggle_play_pause_for_selection(a.id.clone(), Some(load1), true),
    );
    assert_ne!(first.unwrap(), second.unwrap());
    let paused_intent = wait_watch(&mut player, |s| !s.toggle_will_pause).await;
    assert_eq!(paused_intent.state, PlaybackState::Loading);
    assert_eq!(paused_intent.load_id, Some(load1));

    // Valid resume intent while still loading flips toggle_will_pause back to true.
    assert!(
        coord
            .toggle_play_pause_for_selection(a.id.clone(), Some(load1), false)
            .await
            .unwrap()
    );
    release.notify_one();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(playing.load_id, Some(load1));

    // RepeatMode::One reloads the same track with a new load_id on Ended(load1).
    coord.set_repeat_mode(RepeatMode::One).await.unwrap();
    wait_watch(&mut player, |s| s.repeat_mode == RepeatMode::One).await;
    backend.emit_ended();
    let reloaded = wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing && s.load_id.is_some_and(|id| id != load1)
    })
    .await;
    let load2 = reloaded.load_id.expect("reloaded gen");
    assert_eq!(reloaded.current_item.as_ref().unwrap().id, a.id);

    // Stale toggle and queue replacement captured before RepeatOne reload must be rejected.
    assert!(
        !coord
            .toggle_play_pause_for_selection(a.id.clone(), Some(load1), true)
            .await
            .unwrap()
    );
    assert!(
        !coord
            .set_queue_for_selection(vec![b.clone()], 0, Some(a.id.clone()), Some(load1))
            .await
            .unwrap()
    );
    assert_eq!(player.borrow().state, PlaybackState::Playing);
    assert_eq!(player.borrow().load_id, Some(load2));

    // Two concurrent queue replacements targeting (A, load2): only one wins; the loser cannot clobber it.
    let (replace_b, replace_c) = tokio::join!(
        coord.set_queue_for_selection(vec![b.clone()], 0, Some(a.id.clone()), Some(load2)),
        coord.set_queue_for_selection(vec![c.clone()], 0, Some(a.id.clone()), Some(load2)),
    );
    let (won_b, won_c) = (replace_b.unwrap(), replace_c.unwrap());
    assert_ne!(won_b, won_c);
    // A pause sent from the previous screen cannot apply to the winning load.
    assert!(
        !coord
            .toggle_play_pause_for_selection(a.id.clone(), Some(load2), true)
            .await
            .unwrap()
    );
    let expected_winner = if won_b { b.id } else { c.id };
    let final_snap = wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing
            && s.current_item
                .as_ref()
                .is_some_and(|item| item.id == expected_winner)
    })
    .await;
    assert_eq!(final_snap.current_item.unwrap().id, expected_winner);

    coord.shutdown().await.unwrap();
}

#[tokio::test(flavor = "current_thread")]
async fn previous_at_the_end_of_a_short_track_still_navigates() {
    let store = LibraryStore::open_in_memory().unwrap();
    let previous = make_track(&store, "A", Some("a"));
    let mut short = make_track(&store, "B", Some("b"));
    short.duration_ms = Some(2_000);
    let next = make_track(&store, "C", Some("c"));
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord
        .set_queue(vec![previous.clone(), short, next], 1)
        .await
        .unwrap();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    backend.playhead_tx.send_modify(|sample| {
        sample.position_ms = 2_000;
        sample.duration_ms = Some(2_000);
    });
    tokio::task::unconstrained(async {
        backend.emit_ended();
        coord.previous().await.unwrap();
    })
    .await;
    let switched = wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing && s.load_id != playing.load_id
    })
    .await;
    assert_eq!(switched.current_item.as_ref().unwrap().id, previous.id);
    assert_eq!(*backend.load_count_tx.borrow(), 2);
    assert!(backend.seeks().is_empty());
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test(flavor = "current_thread")]
async fn terminal_sample_rejects_seeks_before_the_actor_processes_eof() {
    let store = LibraryStore::open_in_memory().unwrap();
    let first = make_track(&store, "A", Some("a"));
    let next = make_track(&store, "B", Some("b"));
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub,
        CoordinatorConfig::default(),
    );
    coord
        .set_queue(vec![first.clone(), next.clone()], 0)
        .await
        .unwrap();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let load = playing.load_id.unwrap();
    backend.emit_playhead(180_000);

    // On this single-thread runtime the actor cannot poll again until we yield at the ACK.
    // Disable cooperative yields so both the commands and EOF are ready for its biased select.
    let accepted = tokio::time::timeout(
        TEST_TIMEOUT,
        tokio::task::unconstrained(async {
            backend.emit_ended();
            coord.seek_for_load(load, 1_000).await.unwrap();
            coord.seek(2_000).await.unwrap();
            coord.previous().await.unwrap();
            coord
                .seek_for_selection(first.id.clone(), Some(load), 3_000)
                .await
                .unwrap()
        }),
    )
    .await
    .unwrap();
    assert!(!accepted, "a known EOF must reject selection-scoped seeks");
    assert!(backend.seeks().is_empty());

    let advanced = wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing && s.load_id != Some(load)
    })
    .await;
    assert_eq!(advanced.current_item.as_ref().unwrap().id, next.id);
    assert_eq!(*backend.load_count_tx.borrow(), 2);
    coord.flush_persistence().await;
    let history = store.recent_history(Universe::Music, 5).unwrap();
    assert_eq!(history.len(), 1);
    assert_eq!(history[0].1.id, first.id);
    assert!(history[0].0.completed);
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn seek_for_selection_rejects_pending_unconfirmed_stale_and_idle_states() {
    let store = LibraryStore::open_in_memory().unwrap();
    let a = make_track(&store, "Track A", Some("ra"));
    let b = make_track(&store, "Track B", Some("rb"));

    let gateway = Arc::new(MockGateway::new());
    let (mut resolving, release) = gateway.block_resolve("ra");
    let backend = Arc::new(FakeBackend::new());
    backend.set_auto_confirm_loads(false);
    let mut loads = backend.load_count_watch();
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut paused_playhead = hub.subscribe_paused_playhead();
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    coord.wait_until_ready().await.unwrap();

    // Empty idle queue rejects both None and Some load IDs.
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), None, 1_000)
            .await
            .unwrap()
    );
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(1), 1_000)
            .await
            .unwrap()
    );
    assert!(backend.seeks().is_empty());

    // Pending resolution must reject both matching load_id and None.
    assert!(
        coord
            .set_queue_for_selection(vec![a.clone(), b.clone()], 0, None, None)
            .await
            .unwrap()
    );
    wait_watch(&mut resolving, |started| *started).await;
    let loading = wait_watch(&mut player, |s| s.state == PlaybackState::Loading).await;
    assert!(!loading.seekable);
    let load1 = loading.load_id.expect("loading gen");
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(load1), 5_000)
            .await
            .unwrap()
    );
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), None, 5_000)
            .await
            .unwrap()
    );
    assert!(backend.seeks().is_empty());

    // Resolved and passed to backend, but still unconfirmed: must still reject.
    release.notify_one();
    wait_watch(&mut loads, |&count| count == 1).await;
    coord.seek(4_000).await.unwrap();
    coord.seek_for_load(load1, 5_000).await.unwrap();
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(load1), 6_000)
            .await
            .unwrap()
    );
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), None, 6_000)
            .await
            .unwrap()
    );
    assert!(backend.seeks().is_empty());

    // Once confirmed, matching (media_id, Some(load1)) is accepted, while mismatches/None reject.
    backend.confirm_current_load(PlaybackState::Playing);
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert!(playing.seekable);
    assert_eq!(playing.load_id, Some(load1));
    assert!(
        !coord
            .seek_for_selection(b.id.clone(), Some(load1), 7_000)
            .await
            .unwrap()
    );
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(load1 + 1), 7_000)
            .await
            .unwrap()
    );
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), None, 7_000)
            .await
            .unwrap()
    );
    assert!(
        coord
            .seek_for_selection(a.id.clone(), Some(load1), 15_000)
            .await
            .unwrap()
    );
    assert_eq!(backend.seeks(), vec![15_000]);

    // RepeatMode::One reloads the same track with a new load_id; stale load1 seek must reject.
    backend.set_auto_confirm_loads(true);
    coord.set_repeat_mode(RepeatMode::One).await.unwrap();
    wait_watch(&mut player, |s| s.repeat_mode == RepeatMode::One).await;
    backend.emit_ended();
    let reloaded = wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing && s.load_id.is_some_and(|id| id != load1)
    })
    .await;
    let load2 = reloaded.load_id.expect("reloaded gen");
    assert_eq!(reloaded.current_item.as_ref().unwrap().id, a.id);
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(load1), 20_000)
            .await
            .unwrap()
    );
    assert!(
        coord
            .seek_for_selection(a.id.clone(), Some(load2), 25_000)
            .await
            .unwrap()
    );
    assert_eq!(backend.seeks(), vec![15_000, 25_000]);

    // Racing track replacement against a seek for the old selection: if replacement executes
    // first, the seek is rejected; either way, a seek for (A, load2) after replacement rejects.
    let (replaced, raced_seek) = tokio::join!(
        coord.set_queue_for_selection(vec![b.clone()], 0, Some(a.id.clone()), Some(load2)),
        coord.seek_for_selection(a.id.clone(), Some(load2), 30_000),
    );
    assert!(replaced.unwrap());
    let switched = wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing
            && s.current_item.as_ref().is_some_and(|item| item.id == b.id)
    })
    .await;
    let load3 = switched.load_id.expect("track B load");
    assert_ne!(load3, load2);
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(load2), 31_000)
            .await
            .unwrap()
    );
    let expected_seeks = if raced_seek.unwrap() {
        vec![15_000, 25_000, 30_000]
    } else {
        vec![15_000, 25_000]
    };
    assert_eq!(backend.seeks(), expected_seeks);

    // Stopped/Idle selection with no load is not suspended Paused/Error and must reject None.
    let paused_before_stop = *paused_playhead.borrow_and_update();
    coord.stop().await.unwrap();
    wait_watch(&mut player, |s| s.state == PlaybackState::Idle).await;
    assert!(
        !coord
            .seek_for_selection(b.id.clone(), None, 10_000)
            .await
            .unwrap()
    );
    assert!(!hub.player_snapshot().seekable);
    assert_eq!(hub.player_snapshot().resume_position_ms, None);
    assert_eq!(*paused_playhead.borrow(), paused_before_stop);
    assert_eq!(backend.seeks(), expected_seeks);

    coord.shutdown().await.unwrap();
}

#[tokio::test]
async fn seek_for_selection_updates_suspended_paused_and_error_resume_position_and_wakes_playhead()
{
    let store = LibraryStore::open_in_memory().unwrap();
    let a = make_track(&store, "Track A", Some("ra"));
    let b = make_track(&store, "Track B", Some("rb"));

    let gateway = Arc::new(MockGateway::new());
    let backend = Arc::new(FakeBackend::new());
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut paused_playhead = hub.subscribe_paused_playhead();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        gateway.clone(),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig {
            progress_persist_interval: Duration::ZERO,
            ..CoordinatorConfig::default()
        },
    );
    coord.wait_until_ready().await.unwrap();

    coord.set_queue(vec![a.clone()], 0).await.unwrap();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let load1 = playing.load_id.expect("initial load");
    backend.emit_playhead(45_000);
    coord.suspend().await.unwrap();

    let suspended = hub.player_snapshot();
    assert_eq!(suspended.state, PlaybackState::Paused);
    assert_eq!(suspended.load_id, None);
    assert_eq!(suspended.resume_position_ms, Some(45_000));

    // Stale load_id and wrong media_id must reject without updating position or waking playhead.
    let paused_version = *paused_playhead.borrow_and_update();
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(load1), 10_000)
            .await
            .unwrap()
    );
    assert!(
        !coord
            .seek_for_selection(b.id.clone(), None, 10_000)
            .await
            .unwrap()
    );
    assert_eq!(hub.player_snapshot().resume_position_ms, Some(45_000));
    assert_eq!(*paused_playhead.borrow(), paused_version);

    // Suspended Paused seek with expected_load_id=None updates resume_position_ms and wakes playhead.
    assert!(
        coord
            .seek_for_selection(a.id.clone(), None, 12_000)
            .await
            .unwrap()
    );
    let woke = wait_watch(&mut paused_playhead, |&version| version > paused_version).await;
    assert!(woke > paused_version);
    assert_eq!(hub.player_snapshot().resume_position_ms, Some(12_000));
    assert_eq!(
        hub.scope_playhead(*backend.playhead_watch().borrow())
            .position_ms,
        12_000
    );
    assert!(backend.seeks().is_empty());

    // Shutdown and reopen to verify the updated suspended position is persisted and restored.
    coord.shutdown().await.unwrap();

    let backend = Arc::new(FakeBackend::new());
    let mut loads = backend.load_count_watch();
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut paused_playhead = hub.subscribe_paused_playhead();
    let coord = PlaybackCoordinator::spawn(
        store,
        gateway,
        backend.clone(),
        hub.clone(),
        CoordinatorConfig {
            progress_persist_interval: Duration::ZERO,
            ..CoordinatorConfig::default()
        },
    );
    let restored = wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
    assert_eq!(restored.load_id, None);
    assert_eq!(restored.resume_position_ms, Some(12_000));
    assert_eq!(
        hub.scope_playhead(*backend.playhead_watch().borrow())
            .position_ms,
        12_000
    );

    // Seek on restored selection, then resume and verify load starts from the new position.
    let paused_version = *paused_playhead.borrow_and_update();
    assert!(
        coord
            .seek_for_selection(a.id.clone(), None, 18_000)
            .await
            .unwrap()
    );
    wait_watch(&mut paused_playhead, |&version| version > paused_version).await;
    assert_eq!(hub.player_snapshot().resume_position_ms, Some(18_000));
    assert_eq!(*loads.borrow(), 0);

    assert!(
        coord
            .toggle_play_pause_for_selection(a.id.clone(), None, false)
            .await
            .unwrap()
    );
    wait_watch(&mut loads, |&count| count == 1).await;
    let resumed = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let load_after_resume = resumed.load_id.expect("resumed load");
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![18_000]
    );

    // Enter suspended Error state with no load; None seeks must update resume_position_ms and wake.
    backend.emit_core_error(CoreError::Revoked);
    let errored = wait_watch(&mut player, |s| s.state == PlaybackState::Error).await;
    assert_eq!(errored.load_id, None);
    let paused_version = *paused_playhead.borrow_and_update();
    assert!(
        !coord
            .seek_for_selection(a.id.clone(), Some(load_after_resume), 5_000)
            .await
            .unwrap()
    );
    assert!(
        coord
            .seek_for_selection(a.id.clone(), None, 22_000)
            .await
            .unwrap()
    );
    wait_watch(&mut paused_playhead, |&version| version > paused_version).await;
    assert_eq!(hub.player_snapshot().state, PlaybackState::Error);
    assert_eq!(hub.player_snapshot().resume_position_ms, Some(22_000));
    assert_eq!(
        hub.scope_playhead(*backend.playhead_watch().borrow())
            .position_ms,
        22_000
    );

    // Resuming from Error starts at the seeked position.
    assert!(
        coord
            .toggle_play_pause_for_selection(a.id.clone(), None, false)
            .await
            .unwrap()
    );
    wait_watch(&mut loads, |&count| count == 2).await;
    wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![18_000, 22_000]
    );

    coord.shutdown().await.unwrap();
}

async fn playing_with_deferred_seek() -> (
    PlaybackCoordinator,
    Arc<FakeBackend>,
    SnapshotHub,
    MediaItem,
) {
    let store = LibraryStore::open_in_memory().unwrap();
    let item = make_track(&store, "A", Some("a"));
    let backend = Arc::new(FakeBackend {
        defer_seek: true,
        ..FakeBackend::new()
    });
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![item.clone()], 0).await.unwrap();
    wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    (coord, backend, hub, item)
}

#[tokio::test]
async fn rejection_reconciles_only_the_matching_seek_and_preserves_playback() {
    let store = LibraryStore::open_in_memory().unwrap();
    let item = make_track(&store, "A", Some("a"));
    let backend = Arc::new(FakeBackend {
        defer_seek: true,
        ..FakeBackend::new()
    });
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut paused = hub.subscribe_paused_playhead();
    let coord = PlaybackCoordinator::spawn(
        store.clone(),
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![item.clone()], 0).await.unwrap();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    let load = playing.load_id.unwrap();
    backend.emit_playhead(1_500);
    assert!(
        coord
            .seek_for_selection(item.id.clone(), Some(load), 30_000)
            .await
            .unwrap()
    );
    let first = backend.last_seek_id();
    assert!(
        coord
            .seek_for_selection(item.id.clone(), Some(load), 60_000)
            .await
            .unwrap()
    );
    let second = backend.last_seek_id();

    backend.reject_seek(load, first);
    backend.reject_seek(load + 1, second);
    coord.pause().await.unwrap();
    let same = wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;
    assert_eq!(same.load_id, Some(load));
    assert!(same.seekable && same.last_error.is_none());
    coord.flush_persistence().await;
    assert_eq!(
        store.load_playback_session().unwrap().unwrap().position_ms,
        60_000
    );

    let before = *paused.borrow_and_update();
    backend.reject_seek(load, second);
    wait_watch(&mut paused, |&version| version > before).await;
    coord.flush_persistence().await;
    assert_eq!(
        store.load_playback_session().unwrap().unwrap().position_ms,
        1_500
    );
    assert_eq!(
        store.recent_progress(Universe::Music, 1).unwrap()[0]
            .1
            .position_ms,
        1_500
    );
    assert_eq!(backend.playhead_tx.borrow().seek_id, 0);
    assert!(
        coord
            .toggle_play_pause_for_selection(item.id, Some(load), false)
            .await
            .unwrap()
    );
    let resumed = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert_eq!(resumed.load_id, Some(load));
    assert_eq!(*backend.load_count_tx.borrow(), 1);
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test(flavor = "current_thread")]
async fn suspend_overtaking_a_rejection_uses_the_observed_position() {
    let (coord, backend, hub, item) = playing_with_deferred_seek().await;
    let load = hub.player_snapshot().load_id.unwrap();
    backend.emit_playhead(2_000);
    assert!(
        coord
            .seek_for_selection(item.id, Some(load), 30_000)
            .await
            .unwrap()
    );
    tokio::time::timeout(
        TEST_TIMEOUT,
        tokio::task::unconstrained(async {
            backend.reject_seek(load, backend.last_seek_id());
            coord.suspend().await.unwrap();
        }),
    )
    .await
    .unwrap();
    assert_eq!(hub.player_snapshot().resume_position_ms, Some(2_000));
    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn stale_report_before_suspend_preserves_seek_target() {
    let (coord, backend, hub, item) = playing_with_deferred_seek().await;
    let playing = hub.player_snapshot();

    backend.emit_playhead(1_000);
    assert!(
        coord
            .seek_for_selection(item.id.clone(), playing.load_id, 30_000)
            .await
            .unwrap()
    );
    // A 250 ms tick that started before the seek reports the old position first.
    backend.emit_playhead(1_000);
    coord.suspend().await.unwrap();
    assert_eq!(
        hub.player_snapshot().resume_position_ms,
        Some(30_000),
        "accepted seek target 30_000 must not be replaced by an in-flight pre-seek report"
    );

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn stale_report_before_retry_preserves_seek_target() {
    let (coord, backend, hub, item) = playing_with_deferred_seek().await;
    let playing = hub.player_snapshot();
    let mut player = hub.subscribe_player();

    backend.emit_playhead(1_000);
    assert!(
        coord
            .seek_for_selection(item.id.clone(), playing.load_id, 30_000)
            .await
            .unwrap()
    );
    // The stale tick lands before the seek is rendered, then the stream errors.
    backend.emit_playhead(1_000);
    backend.emit_error("stream expired before seek report");
    wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing && s.load_id != playing.load_id
    })
    .await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![0, 30_000],
        "automatic retry must resume at the accepted seek target, not the stale pre-seek report"
    );

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn previous_restart_checkpoints_zero_before_suspend() {
    let (coord, backend, hub, _) = playing_with_deferred_seek().await;

    backend.emit_playhead(45_000);
    coord.previous().await.unwrap();
    coord.suspend().await.unwrap();
    assert_eq!(backend.seeks(), vec![0]);
    assert_eq!(
        hub.player_snapshot().resume_position_ms,
        Some(0),
        "Previous restart target 0 must be checkpointed"
    );

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn unknown_zero_duration_does_not_clamp_seek_target() {
    let (coord, backend, hub, item) = playing_with_deferred_seek().await;
    let playing = hub.player_snapshot();

    backend.emit_playhead(1_000);
    backend.playhead_tx.send_modify(|p| p.duration_ms = Some(0));
    assert!(
        coord
            .seek_for_selection(item.id.clone(), playing.load_id, 30_000)
            .await
            .unwrap()
    );
    coord.suspend().await.unwrap();
    assert_eq!(
        hub.player_snapshot().resume_position_ms,
        Some(30_000),
        "a Some(0) duration report must not clamp the accepted seek target to 0"
    );

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn loaded_event_while_loading_preserves_toggle_intent_and_stale_guard() {
    assert_seek_requires_ready_state(true).await;
}

#[tokio::test]
async fn a_confirmed_sample_can_establish_readiness_without_a_loaded_event() {
    assert_seek_requires_ready_state(false).await;
}

async fn assert_seek_requires_ready_state(loaded_event: bool) {
    let store = LibraryStore::open_in_memory().unwrap();
    let item = make_track(&store, "A", Some("a"));
    let backend = Arc::new(FakeBackend::new());
    backend.set_auto_confirm_loads(false);
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let mut loads = backend.load_count_watch();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    coord.set_queue(vec![item.clone()], 0).await.unwrap();
    let loading = wait_watch(&mut player, |s| s.state == PlaybackState::Loading).await;
    wait_watch(&mut loads, |&n| n == 1).await;
    let load = loading.load_id.expect("load id");
    assert!(loading.toggle_will_pause);

    // Confirming the load before StateChanged(Playing) must NOT publish a bogus
    // toggle_will_pause=false snapshot while state is still Loading.
    if loaded_event {
        backend.events_tx.send(BackendEvent::Loaded(load)).unwrap();
    } else {
        backend.playhead_tx.send_modify(|p| p.confirmed = true);
    }
    // Fence the confirmation on the event FIFO. A command can overtake backend events.
    backend
        .events_tx
        .send(BackendEvent::StateChanged(load, PlaybackState::Loading))
        .unwrap();
    let after_loaded = wait_watch(&mut player, |s| s.version > loading.version).await;
    assert_eq!(after_loaded.state, PlaybackState::Loading);
    assert_eq!(after_loaded.load_id, Some(load));
    assert!(!after_loaded.seekable);
    assert!(
        !coord
            .seek_for_selection(item.id.clone(), Some(load), 1_000)
            .await
            .unwrap()
    );
    assert!(backend.seeks().is_empty());
    assert!(
        after_loaded.toggle_will_pause,
        "Loaded while still Loading must keep toggle_will_pause=true when intent is play"
    );

    backend
        .events_tx
        .send(BackendEvent::StateChanged(load, PlaybackState::Playing))
        .unwrap();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;
    assert!(playing.seekable);
    assert!(
        coord
            .seek_for_selection(item.id.clone(), Some(load), 2_000)
            .await
            .unwrap()
    );
    assert_eq!(backend.seeks(), vec![2_000]);
    // The stale guard must remain intact: a stale expected_will_pause=false is still rejected.
    assert!(
        !coord
            .toggle_play_pause_for_selection(item.id.clone(), Some(load), false)
            .await
            .unwrap()
    );
    // Matching expected_will_pause=true succeeds and pauses the track.
    assert!(
        coord
            .toggle_play_pause_for_selection(item.id.clone(), Some(load), true)
            .await
            .unwrap()
    );
    wait_watch(&mut player, |s| s.state == PlaybackState::Paused).await;

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn repeated_seeks_keep_latest_target_across_earlier_seek_confirmations() {
    let (coord, backend, hub, item) = playing_with_deferred_seek().await;
    let playing = hub.player_snapshot();
    let mut player = hub.subscribe_player();

    backend.emit_playhead(1_000);
    assert!(
        coord
            .seek_for_selection(item.id.clone(), playing.load_id, 30_000)
            .await
            .unwrap()
    );
    let seek1 = backend.last_seek_id();
    assert!(
        coord
            .seek_for_selection(item.id.clone(), playing.load_id, 60_000)
            .await
            .unwrap()
    );
    let seek2 = backend.last_seek_id();
    assert!(seek2 > seek1);

    // Seek #1 confirms after seek #2 was accepted: must not overwrite seek #2's target.
    backend.emit_playhead_for_seek(seek1, 30_500);
    backend.emit_error("stream expired before second seek rendered");
    let retried = wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing && s.load_id != playing.load_id
    })
    .await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![0, 60_000],
        "earlier seek confirmation must not clobber a newer pending seek target"
    );

    // Once seek #3 confirms, subsequent reports are trusted again.
    backend.emit_playhead(60_000);
    assert!(
        coord
            .seek_for_selection(item.id.clone(), retried.load_id, 90_000)
            .await
            .unwrap()
    );
    let seek3 = backend.last_seek_id();
    backend.emit_playhead_for_seek(seek3, 91_200);
    coord.suspend().await.unwrap();
    assert_eq!(hub.player_snapshot().resume_position_ms, Some(91_200));

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn state_only_playhead_update_before_error_preserves_seek_target() {
    let (coord, backend, hub, item) = playing_with_deferred_seek().await;
    let playing = hub.player_snapshot();
    let mut player = hub.subscribe_player();

    backend.emit_playhead(2_000);
    assert!(
        coord
            .seek_for_selection(item.id.clone(), playing.load_id, 42_000)
            .await
            .unwrap()
    );
    // Simulate mpv emitting buffering / end-file state-only updates before BackendEvent::Error.
    backend.playhead_tx.send_modify(|sample| {
        sample.is_playing = false;
        sample.updated_at_ms = now_epoch_ms();
    });
    backend.emit_error("mpv end-file error before seek completed");
    wait_watch(&mut player, |s| {
        s.state == PlaybackState::Playing && s.load_id != playing.load_id
    })
    .await;
    assert_eq!(
        *backend.loaded_start_positions_ms.lock().unwrap(),
        vec![0, 42_000]
    );

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn previous_restarts_using_unconfirmed_seek_target_above_threshold() {
    let store = LibraryStore::open_in_memory().unwrap();
    let a = make_track(&store, "A", Some("a"));
    let b = make_track(&store, "B", Some("b"));
    let backend = Arc::new(FakeBackend {
        defer_seek: true,
        ..FakeBackend::new()
    });
    let hub = SnapshotHub::new();
    let mut player = hub.subscribe_player();
    let coord = PlaybackCoordinator::spawn(
        store,
        Arc::new(MockGateway::new()),
        backend.clone(),
        hub.clone(),
        CoordinatorConfig::default(),
    );
    coord
        .set_queue(vec![a.clone(), b.clone()], 1)
        .await
        .unwrap();
    let playing = wait_watch(&mut player, |s| s.state == PlaybackState::Playing).await;

    backend.emit_playhead(500);
    assert!(
        coord
            .seek_for_selection(b.id.clone(), playing.load_id, 45_000)
            .await
            .unwrap()
    );
    // Before the seek confirms, Previous sees checkpoint_sample (45_000 > 3_000) and restarts B at 0.
    coord.previous().await.unwrap();
    coord.suspend().await.unwrap();
    assert_eq!(
        hub.player_snapshot().current_item.as_ref().map(|i| &i.id),
        Some(&b.id)
    );
    assert_eq!(backend.seeks(), vec![45_000, 0]);
    assert_eq!(hub.player_snapshot().resume_position_ms, Some(0));

    tokio::time::timeout(TEST_TIMEOUT, coord.shutdown())
        .await
        .unwrap()
        .unwrap();
}
