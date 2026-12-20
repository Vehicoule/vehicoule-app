//! Standalone integration test measuring the L8 scaling path in
//! `DownloadManager::offline_page` with batched alias checks.
//!
//! Uses only public `vehicoule-core` APIs, deterministic on-disk fixtures (actual local import
//! files and verified offline copies) in an isolated temporary directory with RAII cleanup, and
//! a zero-network [`ProviderGateway`] stub.
//!
//! Functional invariants (counts, playability, reclaimable bytes including hardlink/symlink
//! alias protection, and no mutation) are always asserted. Wall-clock timings are printed as
//! observational evidence only and never gated.
//!
//! # Rerun commands
//!
//! Fast functional check (runs by default):
//! ```sh
//! nix develop --command cargo test -p vehicoule-core --test offline_page_scale
//! ```
//!
//! Full scale measurement (ignored by default because seeding 5,000+ real files and running the
//! full measurement is intentionally costly):
//! ```sh
//! nix develop --command cargo test -p vehicoule-core --test offline_page_scale -- --ignored --nocapture
//! ```
//!
//! Release-mode scale measurement:
//! ```sh
//! nix develop --command cargo test -p vehicoule-core --release --test offline_page_scale -- --ignored --nocapture
//! ```

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use uuid::Uuid;
use vehicoule_contract::{
    CandidatesInput, CandidatesOutput, CatalogAlbumInput, CatalogAlbumOutput, CatalogArtistInput,
    CatalogArtistOutput, CatalogHomeInput, CatalogHomeOutput, CatalogPlaylistInput,
    CatalogPlaylistOutput, LyricsInput, LyricsOutput, LyricsSearchInput, LyricsSearchOutput,
    ResolveInput, ResolveOutput, SearchInput, SearchOutput,
};
use vehicoule_core::{
    BoxFuture, CallCancel, CoreError, DownloadManager, DownloadRecord, DownloadStatus,
    LibraryStore, MediaId, MediaItem, MediaKind, OfflineEntry, ProviderDescriptor, ProviderGateway,
    ProviderRef, RefRole, Universe,
};
use vehicoule_egress::{EgressClient, GrantToken};

const BASE_TIMESTAMP_MS: i64 = 1_700_000_000_000;
const PAGE_LIMIT: u32 = 40;

struct TempDirGuard {
    path: PathBuf,
}

impl TempDirGuard {
    fn new(prefix: &str) -> Self {
        let path = std::env::temp_dir().join(format!(
            "{prefix}-{}-{}",
            std::process::id(),
            Uuid::new_v4()
        ));
        std::fs::create_dir_all(&path).expect("create isolated test tempdir");
        Self { path }
    }

    fn path(&self) -> &Path {
        &self.path
    }
}

impl Drop for TempDirGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

/// Zero-network [`ProviderGateway`] stub. Records any unexpected provider/network call so tests
/// can assert that `offline_page` performs strictly local work.
struct NoNetworkGateway {
    unexpected_calls: AtomicUsize,
}

impl NoNetworkGateway {
    fn new() -> Self {
        Self {
            unexpected_calls: AtomicUsize::new(0),
        }
    }

    fn unexpected_calls(&self) -> usize {
        self.unexpected_calls.load(Ordering::SeqCst)
    }

    fn fail_network<T: Send + 'static>(
        &self,
        op: &'static str,
    ) -> BoxFuture<'_, Result<T, CoreError>> {
        self.unexpected_calls.fetch_add(1, Ordering::SeqCst);
        Box::pin(async move {
            Err(CoreError::InvalidInput(format!(
                "unexpected provider network call during offline_page scale test: {op}"
            )))
        })
    }
}

impl ProviderGateway for NoNetworkGateway {
    fn active_providers(&self) -> Vec<ProviderDescriptor> {
        Vec::new()
    }

    fn search<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: SearchInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<SearchOutput, CoreError>> {
        self.fail_network("search")
    }

    fn catalog_home<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: CatalogHomeInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogHomeOutput, CoreError>> {
        self.fail_network("catalog_home")
    }

    fn catalog_album<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: CatalogAlbumInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogAlbumOutput, CoreError>> {
        self.fail_network("catalog_album")
    }

    fn catalog_artist<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: CatalogArtistInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogArtistOutput, CoreError>> {
        self.fail_network("catalog_artist")
    }

    fn catalog_playlist<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: CatalogPlaylistInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CatalogPlaylistOutput, CoreError>> {
        self.fail_network("catalog_playlist")
    }

    fn candidates<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: CandidatesInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<CandidatesOutput, CoreError>> {
        self.fail_network("candidates")
    }

    fn resolve<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: ResolveInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<ResolveOutput, CoreError>> {
        self.fail_network("resolve")
    }

    fn lyrics<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: LyricsInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<LyricsOutput, CoreError>> {
        self.fail_network("lyrics")
    }

    fn lyrics_search<'a>(
        &'a self,
        _plugin_id: &'a str,
        _input: LyricsSearchInput,
        _cancel: CallCancel,
    ) -> BoxFuture<'a, Result<LyricsSearchOutput, CoreError>> {
        self.fail_network("lyrics_search")
    }

    fn egress_for(&self, _plugin_id: &str) -> Option<(EgressClient, GrantToken)> {
        self.unexpected_calls.fetch_add(1, Ordering::SeqCst);
        None
    }
}

#[derive(Debug, Clone)]
struct ExpectedCopy {
    download_id: String,
    media_id: MediaId,
    final_path: PathBuf,
    file_len: u64,
    playable: bool,
    aliased: bool,
}

#[derive(Debug, Clone, Copy)]
struct ScaleMeasurement {
    copy_count: usize,
    local_ref_count: usize,
    page_count: usize,
    unaliased_in_page: usize,
    setup_elapsed: Duration,
    cold_page_elapsed: Duration,
    warm_page_elapsed: Duration,
}

fn deterministic_media_item(
    id: &str,
    universe: Universe,
    kind: MediaKind,
    title: String,
    artist: String,
    album: Option<String>,
    timestamp_ms: i64,
) -> MediaItem {
    MediaItem {
        id: MediaId(id.to_owned()),
        universe,
        kind,
        title,
        subtitle: None,
        artists: vec![artist],
        album,
        album_id: None,
        track_number: None,
        disc_number: None,
        duration_ms: Some(210_000),
        isrc: None,
        artwork_url: None,
        artwork_plugin_id: None,
        explicit: false,
        liked: false,
        liked_at_ms: None,
        created_at_ms: timestamp_ms,
        updated_at_ms: timestamp_ms,
    }
}

fn deterministic_payload(seed: usize, len: usize) -> Vec<u8> {
    let mut bytes = vec![0u8; len];
    for (idx, byte) in bytes.iter_mut().enumerate() {
        *byte = ((seed.wrapping_mul(31).wrapping_add(idx)) & 0xFF) as u8;
    }
    bytes
}

fn canonical_path_string(path: &Path) -> String {
    std::fs::canonicalize(path)
        .expect("canonicalize created fixture file")
        .to_string_lossy()
        .into_owned()
}

fn snapshot_download_dir_files(dir: &Path) -> BTreeMap<String, u64> {
    let mut entries = BTreeMap::new();
    for entry in std::fs::read_dir(dir).expect("read downloads_dir") {
        let entry = entry.expect("dir entry");
        let meta = std::fs::symlink_metadata(entry.path()).expect("symlink_metadata");
        if meta.file_type().is_file() {
            entries.insert(entry.file_name().to_string_lossy().into_owned(), meta.len());
        }
    }
    entries
}

/// Seeds a deterministic fixture with `copy_count` verified offline copies and `local_ref_count`
/// real on-disk local import files, runs `DownloadManager::offline_page(false, 0, PAGE_LIMIT, ..)`
/// twice, asserts counts/playability/reclaimable/alias-protection/no-mutation, and returns timing
/// observations.
fn run_scale_scenario(copy_count: usize, local_ref_count: usize) -> ScaleMeasurement {
    assert!(
        copy_count >= PAGE_LIMIT as usize,
        "copy_count ({copy_count}) must be at least PAGE_LIMIT ({PAGE_LIMIT})"
    );

    let setup_start = Instant::now();
    let dir = TempDirGuard::new("vehicoule-offline-page-scale");
    let db_path = dir.path().join("library.sqlite");
    let downloads_dir = dir.path().join("downloads");
    let imports_dir = downloads_dir.join("imports");
    let watched_root = dir.path().join("local_library");

    std::fs::create_dir_all(&imports_dir).expect("create downloads/imports");
    std::fs::create_dir_all(&watched_root).expect("create local_library");

    let store = LibraryStore::open(&db_path).expect("open LibraryStore");
    let mgr = DownloadManager::new(store.clone(), &downloads_dir).expect("create DownloadManager");
    let gateway = NoNetworkGateway::new();

    // Seed verified offline copies with strictly increasing timestamps so the newest PAGE_LIMIT
    // copies are indices `(copy_count - PAGE_LIMIT)..copy_count` in descending order.
    let non_playable_idx = copy_count - 2;
    let include_local_aliases = local_ref_count >= 2;
    let hardlink_alias_idx = if include_local_aliases {
        Some(copy_count - 3)
    } else {
        None
    };
    let symlink_alias_idx = if include_local_aliases {
        Some(copy_count - 4)
    } else {
        None
    };

    let mut expected_copies = Vec::with_capacity(copy_count);
    for idx in 0..copy_count {
        let is_video = idx == non_playable_idx;
        let (universe, kind) = if is_video {
            (Universe::Video, MediaKind::Movie)
        } else {
            (Universe::Music, MediaKind::Track)
        };
        let ts = BASE_TIMESTAMP_MS + (idx as i64) * 1_000;
        let media_id_str = format!("offline-media-{idx:04}");
        let download_id = format!("offline-dl-{idx:04}");
        let item = deterministic_media_item(
            &media_id_str,
            universe,
            kind,
            format!("Offline Copy {idx:04}"),
            format!("Offline Artist {:02}", idx % 17),
            if is_video {
                None
            } else {
                Some(format!("Offline Album {:02}", idx % 11))
            },
            ts,
        );
        store
            .upsert_media_item(&item)
            .expect("upsert offline media item");

        let file_name = if is_video {
            format!("copy-{idx:04}.mp4")
        } else {
            format!("copy-{idx:04}.m4a")
        };
        let (final_path, _part_path) = mgr.paths_for(&download_id, &file_name);
        let file_len = 4_096 + (idx as u64) * 64;
        std::fs::write(&final_path, deterministic_payload(idx, file_len as usize))
            .expect("write verified offline copy");

        let record = DownloadRecord {
            id: download_id.clone(),
            media_id: item.id.clone(),
            plugin_id: "org.vehicoule.test-provider".to_owned(),
            provider_item_id: format!("prov-item-{idx:04}"),
            source_url: format!("https://example.invalid/media/{idx:04}"),
            local_path: final_path.to_string_lossy().into_owned(),
            total_bytes: Some(file_len),
            downloaded_bytes: file_len,
            etag: Some(format!("\"etag-{idx:04}\"")),
            last_modified: None,
            sha256: None,
            status: DownloadStatus::Completed,
            error_code: None,
            updated_at_ms: ts,
        };
        store
            .upsert_download(&record)
            .expect("upsert completed download");

        let aliased = hardlink_alias_idx == Some(idx) || symlink_alias_idx == Some(idx);
        expected_copies.push(ExpectedCopy {
            download_id,
            media_id: item.id,
            final_path,
            file_len,
            playable: !is_video,
            aliased,
        });
    }

    // Seed realistic actual local import files:
    // - ~80% in nested watched-folder paths (`local_library/artist_XXX/album_YY/track_ZZZZZ.flac`)
    // - ~20% in private individual import copies (`downloads/imports/<64-hex>`)
    // - Plus 2 alias refs (1 hardlink + 1 symlink on Unix; 2 direct refs on non-Unix) when
    //   `local_ref_count >= 2`, keeping total `local_file` refs equal to `local_ref_count`.
    let regular_local_count = if include_local_aliases {
        local_ref_count - 2
    } else {
        local_ref_count
    };

    let mut sampled_local_files: Vec<(PathBuf, u64)> = Vec::new();
    for idx in 0..regular_local_count {
        let ts = BASE_TIMESTAMP_MS - 10_000_000 + (idx as i64) * 100;
        let is_private_import = idx % 5 == 0;
        let file_path = if is_private_import {
            imports_dir.join(format!("{idx:064x}"))
        } else {
            let folder = watched_root
                .join(format!("artist_{:03}", idx / 50))
                .join(format!("album_{:02}", (idx / 10) % 5));
            std::fs::create_dir_all(&folder).expect("create watched artist/album directory");
            folder.join(format!("track_{idx:05}.flac"))
        };
        let payload_len = 128 + (idx % 64);
        std::fs::write(&file_path, deterministic_payload(idx + 10_000, payload_len))
            .expect("write realistic local import file");
        if idx < 8 || idx + 8 >= regular_local_count {
            sampled_local_files.push((file_path.clone(), payload_len as u64));
        }

        let canonical_str = canonical_path_string(&file_path);
        let item = deterministic_media_item(
            &format!("local-import-{idx:05}"),
            Universe::Music,
            MediaKind::Track,
            format!("Local Import Track {idx:05}"),
            format!("Local Artist {:03}", idx / 50),
            Some(format!("Local Album {:02}", (idx / 10) % 5)),
            ts,
        );
        store
            .ingest_local_file_item(&canonical_str, item)
            .expect("ingest local import file");
    }

    if let (Some(hl_idx), Some(sym_idx)) = (hardlink_alias_idx, symlink_alias_idx) {
        let hl_target = &expected_copies[hl_idx].final_path;
        let sym_target = &expected_copies[sym_idx].final_path;

        #[cfg(unix)]
        let (hl_ref_path, sym_ref_path) = {
            let hl_path = imports_dir.join(format!("{:064x}", u64::MAX - 1));
            std::fs::hard_link(hl_target, &hl_path).expect("create hardlink alias in imports");
            let sym_path = watched_root.join("aliased-copy-symlink.m4a");
            std::os::unix::fs::symlink(sym_target, &sym_path)
                .expect("create symlink alias in local_library");
            (hl_path, sym_path)
        };

        #[cfg(not(unix))]
        let (hl_ref_path, sym_ref_path) = (hl_target.clone(), sym_target.clone());

        for (tag, ref_path) in [
            ("alias-hardlink-ref", &hl_ref_path),
            ("alias-symlink-ref", &sym_ref_path),
        ] {
            let ts = BASE_TIMESTAMP_MS - 500;
            let media_item = deterministic_media_item(
                tag,
                Universe::Music,
                MediaKind::Track,
                format!("Aliased Ref {tag}"),
                "Local Alias Artist".to_owned(),
                Some("Alias Album".to_owned()),
                ts,
            );
            store
                .upsert_media_item(&media_item)
                .expect("upsert alias media item");
            // Preserve raw symlink/hardlink path string so `is_candidate_file_aliased` exercises
            // symlink resolution and Unix `(dev, ino)` hardlink detection rather than trivial
            // string equality.
            store
                .attach_provider_ref(&ProviderRef {
                    media_id: media_item.id,
                    plugin_id: "local".to_owned(),
                    role: RefRole::LocalFile,
                    provider_item_id: ref_path.to_string_lossy().into_owned(),
                    pinned_by_user: true,
                    extra_json: None,
                    updated_at_ms: ts,
                })
                .expect("attach alias local_file provider_ref");
        }
    }

    let setup_elapsed = setup_start.elapsed();

    // Capture pre-call snapshots to verify strictly no mutation.
    let downloads_before = store
        .list_downloads(None)
        .expect("snapshot downloads before offline_page");
    let music_count_before = store
        .list_media_items(Universe::Music, None, copy_count + local_ref_count + 16)
        .expect("count music items before")
        .len();
    let video_count_before = store
        .list_media_items(Universe::Video, None, 16)
        .expect("count video items before")
        .len();
    let dir_files_before = snapshot_download_dir_files(&downloads_dir);

    assert_eq!(downloads_before.len(), copy_count);

    // Cold measurement of first PAGE_LIMIT (40) verified copies.
    let cold_start = Instant::now();
    let page_cold = mgr
        .offline_page(false, 0, PAGE_LIMIT, &gateway)
        .expect("offline_page cold call");
    let cold_page_elapsed = cold_start.elapsed();

    // Warm measurement of the same page (verifies idempotence & stable CAS versions).
    let warm_start = Instant::now();
    let page_warm = mgr
        .offline_page(false, 0, PAGE_LIMIT, &gateway)
        .expect("offline_page warm call");
    let warm_page_elapsed = warm_start.elapsed();

    // Functional assertions: deterministic idempotence across repeated calls.
    assert_eq!(
        page_cold, page_warm,
        "repeated offline_page call must return identical entries and CAS versions"
    );
    assert_eq!(page_cold.len(), PAGE_LIMIT as usize);

    // Functional assertions: exact ordering, counts, playable, reclaimable, and flags.
    let expected_first_page: Vec<&ExpectedCopy> = expected_copies
        .iter()
        .rev()
        .take(PAGE_LIMIT as usize)
        .collect();
    assert_eq!(expected_first_page.len(), page_cold.len());

    let mut playable_count = 0usize;
    let mut non_playable_count = 0usize;
    let mut aliased_count = 0usize;
    let mut unaliased_count = 0usize;
    let mut total_reclaimable = 0u64;
    let mut expected_total_reclaimable = 0u64;

    for (entry, expected) in page_cold.iter().zip(expected_first_page.iter()) {
        assert_entry_matches(entry, expected);
        if entry.playable {
            playable_count += 1;
        } else {
            non_playable_count += 1;
        }
        if expected.aliased {
            aliased_count += 1;
            assert_eq!(
                entry.reclaimable_bytes, 0,
                "aliased copy {} must report 0 reclaimable bytes",
                entry.id
            );
        } else {
            unaliased_count += 1;
            assert_eq!(
                entry.reclaimable_bytes, expected.file_len,
                "unaliased copy {} must report exact file size as reclaimable",
                entry.id
            );
            expected_total_reclaimable += expected.file_len;
        }
        total_reclaimable += entry.reclaimable_bytes;
    }

    assert_eq!(
        non_playable_count, 1,
        "expected exactly 1 non-playable Video copy in first 40"
    );
    assert_eq!(
        playable_count,
        PAGE_LIMIT as usize - 1,
        "expected 39 playable Music Track copies in first 40"
    );
    if include_local_aliases {
        assert_eq!(
            aliased_count, 2,
            "expected 2 aliased copies (hardlink + symlink) in first 40"
        );
        assert_eq!(unaliased_count, PAGE_LIMIT as usize - 2);
    } else {
        assert_eq!(aliased_count, 0);
        assert_eq!(unaliased_count, PAGE_LIMIT as usize);
    }
    assert_eq!(total_reclaimable, expected_total_reclaimable);

    // If copy_count > PAGE_LIMIT, verify that pagination across the remaining copies yields
    // exact total counts without overlap or loss.
    if copy_count > PAGE_LIMIT as usize {
        let mut seen_ids: Vec<String> = page_cold.iter().map(|e| e.id.clone()).collect();
        let mut offset = PAGE_LIMIT;
        while (offset as usize) < copy_count {
            let next_page = mgr
                .offline_page(false, offset, PAGE_LIMIT, &gateway)
                .expect("paginated offline_page");
            seen_ids.extend(next_page.into_iter().map(|e| e.id));
            offset += PAGE_LIMIT;
        }
        let expected_all_ids: Vec<String> = expected_copies
            .iter()
            .rev()
            .map(|c| c.download_id.clone())
            .collect();
        assert_eq!(
            seen_ids, expected_all_ids,
            "full pagination over offline copies must return all {copy_count} copies in exact order"
        );
    }

    // Functional assertions: strictly no mutation of DB state or filesystem, and no network calls.
    let downloads_after = store
        .list_downloads(None)
        .expect("snapshot downloads after offline_page");
    let music_count_after = store
        .list_media_items(Universe::Music, None, copy_count + local_ref_count + 16)
        .expect("count music items after")
        .len();
    let video_count_after = store
        .list_media_items(Universe::Video, None, 16)
        .expect("count video items after")
        .len();
    let dir_files_after = snapshot_download_dir_files(&downloads_dir);

    assert_eq!(
        downloads_after, downloads_before,
        "offline_page must not mutate downloads table"
    );
    assert_eq!(
        music_count_after, music_count_before,
        "offline_page must not mutate music media_items"
    );
    assert_eq!(
        video_count_after, video_count_before,
        "offline_page must not mutate video media_items"
    );
    assert_eq!(
        dir_files_after, dir_files_before,
        "offline_page must not create, delete, or resize files in downloads_dir"
    );
    for (local_path, expected_len) in &sampled_local_files {
        let meta = std::fs::symlink_metadata(local_path)
            .expect("sampled local import file must still exist");
        assert!(meta.file_type().is_file());
        assert_eq!(meta.len(), *expected_len);
    }
    assert_eq!(
        gateway.unexpected_calls(),
        0,
        "offline_page must not perform any provider network calls"
    );

    // Explicit drop order before TempDirGuard cleanup.
    drop(mgr);
    drop(store);
    drop(dir);

    ScaleMeasurement {
        copy_count,
        local_ref_count,
        page_count: page_cold.len(),
        unaliased_in_page: unaliased_count,
        setup_elapsed,
        cold_page_elapsed,
        warm_page_elapsed,
    }
}

fn assert_entry_matches(entry: &OfflineEntry, expected: &ExpectedCopy) {
    assert_eq!(entry.id, expected.download_id);
    assert_eq!(entry.item.id, expected.media_id);
    assert_eq!(entry.status, DownloadStatus::Completed);
    assert_eq!(entry.downloaded_bytes, expected.file_len);
    assert_eq!(entry.total_bytes, Some(expected.file_len));
    assert_eq!(entry.playable, expected.playable);
    assert!(!entry.can_cancel);
    assert!(!entry.can_retry);
    assert!(entry.can_remove);
    assert!(!entry.version.is_empty());
}

#[test]
fn offline_page_first_40_copies_functional_invariants_and_no_mutation() {
    // Fast deterministic check that exercises the exact same fixture builder, alias protections,
    // playability rules, and no-mutation assertions during regular `cargo test` runs.
    let m = run_scale_scenario(40, 120);
    eprintln!(
        "[offline_page_scale smoke] copies={} local_refs={} page={} unaliased={} \
         setup={:.1}ms cold_page={:.2}ms warm_page={:.2}ms",
        m.copy_count,
        m.local_ref_count,
        m.page_count,
        m.unaliased_in_page,
        m.setup_elapsed.as_secs_f64() * 1_000.0,
        m.cold_page_elapsed.as_secs_f64() * 1_000.0,
        m.warm_page_elapsed.as_secs_f64() * 1_000.0,
    );
}

#[test]
#[ignore = "Costly L8 scaling measurement (creates up to 5,000 real local files and measures full measurements). Run with: nix develop --command cargo test -p vehicoule-core --test offline_page_scale -- --ignored --nocapture"]
fn offline_page_scale_measurement() {
    let scenarios = [
        (40usize, 0usize),
        (40, 1_000),
        (100, 1_000),
        (100, 2_500),
        (100, 5_000),
    ];

    eprintln!(
        "\nL8 DownloadManager::offline_page(false, 0, {PAGE_LIMIT}) scaling measurement (no timing gates):"
    );
    eprintln!(
        "{:<8} {:<11} {:<6} {:<10} {:<12} {:<12} {:<12} {:<14} {:<12}",
        "copies",
        "local_refs",
        "page",
        "unaliased",
        "setup_ms",
        "cold_ms",
        "warm_ms",
        "warm_ms/item",
        "legacy_pairs"
    );

    for (copies, local_refs) in scenarios {
        let m = run_scale_scenario(copies, local_refs);
        let warm_ms = m.warm_page_elapsed.as_secs_f64() * 1_000.0;
        let cold_ms = m.cold_page_elapsed.as_secs_f64() * 1_000.0;
        let setup_ms = m.setup_elapsed.as_secs_f64() * 1_000.0;
        let per_item_ms = warm_ms / (m.page_count as f64);
        let legacy_pairs = m.unaliased_in_page * (m.copy_count + m.local_ref_count);

        eprintln!(
            "{:<8} {:<11} {:<6} {:<10} {:<12.1} {:<12.2} {:<12.2} {:<14.3} {:<12}",
            m.copy_count,
            m.local_ref_count,
            m.page_count,
            m.unaliased_in_page,
            setup_ms,
            cold_ms,
            warm_ms,
            per_item_ms,
            legacy_pairs
        );
    }
}
