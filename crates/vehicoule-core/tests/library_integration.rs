//! L9 cross-slice integration test for [`LibraryStore`] and [`DownloadManager`].
//!
//! Exercises a real file-backed SQLite library (WAL + FTS5) seeded with 1,000+ Music tracks and
//! on-disk fixtures: uneven multi-page ordering, stable `MediaId` identity of one focal track
//! across likes, history, and playlist duplicates, folder stop, database reopen, and verified
//! offline removal with retained local and offline copies. Zero network calls or timing gates.

use std::cmp::Reverse;
use std::fmt::Debug;
use std::path::{Path, PathBuf};
use std::sync::{Arc, mpsc};
use std::time::Duration;

use uuid::Uuid;
use vehicoule_contract as c;
use vehicoule_core::db::{ListeningEntry, MusicOverview};
use vehicoule_core::{
    BoxFuture, CallCancel, CoreError, DownloadManager, DownloadRecord, DownloadStatus,
    LibraryStore, LocalFolder, MediaId, MediaItem, MediaKind, MusicPlaylist, OfflineAction,
    OfflineActionOutcome, OfflineEntry, PlaylistAction, PlaylistEdit, ProviderDescriptor,
    ProviderGateway, Universe,
};
use vehicoule_egress::{EgressClient, GrantToken};

const BASE_TS: i64 = 1_700_000_000_000;
const FOLDER_TRACKS: usize = 900;
const INDIVIDUAL_TRACKS: usize = 120;
const TOTAL_TRACKS: usize = FOLDER_TRACKS + INDIVIDUAL_TRACKS; // 1,020
const LIKED_COUNT: usize = 240;
const OFFLINE_COUNT: usize = 115;
const SYNC_TIMEOUT: Duration = Duration::from_secs(10);

type TrackRef = (MediaId, PathBuf);
type OfflineRef = (String, MediaId, PathBuf, u64);
type HistoryRow = (MediaId, i64, i64, bool);

struct TestEnv(PathBuf);

impl TestEnv {
    fn new() -> Self {
        let name = format!("vehicoule-l9-{}-{}", std::process::id(), Uuid::new_v4());
        let root = std::env::temp_dir().join(name);
        std::fs::create_dir_all(root.join("dl")).unwrap();
        std::fs::create_dir_all(root.join("imports")).unwrap();
        Self(root)
    }

    fn open(&self) -> (LibraryStore, DownloadManager, mpsc::Receiver<()>) {
        let store = LibraryStore::open(self.0.join("library.sqlite")).unwrap();
        let (tx, rx) = mpsc::channel();
        let mgr = DownloadManager::new(store.clone(), self.0.join("dl")).unwrap();
        let mgr = mgr.with_on_change(Arc::new(move || {
            let _ = tx.send(());
        }));
        (store, mgr, rx)
    }
}

impl Drop for TestEnv {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct NoNetworkGateway;

macro_rules! forbid_gateway_calls {
    ($($name:ident: $in:ident -> $out:ident),* $(,)?) => {
        $(fn $name<'a>(&'a self, _: &'a str, _: c::$in, _: CallCancel) -> BoxFuture<'a, Result<c::$out, CoreError>> {
            unreachable!(concat!("unexpected provider call: ", stringify!($name)))
        })*
    };
}

impl ProviderGateway for NoNetworkGateway {
    fn active_providers(&self) -> Vec<ProviderDescriptor> {
        Vec::new()
    }
    forbid_gateway_calls!(
        search: SearchInput -> SearchOutput,
        catalog_home: CatalogHomeInput -> CatalogHomeOutput,
        catalog_album: CatalogAlbumInput -> CatalogAlbumOutput,
        catalog_artist: CatalogArtistInput -> CatalogArtistOutput,
        catalog_playlist: CatalogPlaylistInput -> CatalogPlaylistOutput,
        candidates: CandidatesInput -> CandidatesOutput,
        resolve: ResolveInput -> ResolveOutput,
        lyrics: LyricsInput -> LyricsOutput,
        lyrics_search: LyricsSearchInput -> LyricsSearchOutput,
    );
    fn egress_for(&self, _: &str) -> Option<(EgressClient, GrantToken)> {
        unreachable!("unexpected egress_for call")
    }
}

struct ExpectedState<'a> {
    liked: &'a [MediaItem],
    local_none: &'a [MediaItem],
    history: &'a [HistoryRow],
    playlist_id: &'a str,
    playlist_header: &'a MusicPlaylist,
    playlist_tracks: &'a [MediaItem],
    offline: &'a [OfflineEntry],
}

fn write_fixture(path: &Path, seed: usize, len: usize) -> String {
    std::fs::write(path, vec![(seed.wrapping_mul(37) & 0xFF) as u8; len]).unwrap();
    let canon = std::fs::canonicalize(path).unwrap();
    canon.to_string_lossy().into_owned()
}

fn build_track(idx: usize, ts: i64) -> MediaItem {
    let artist = format!("Artist {:02}", idx % 24);
    // Periodic case-variant pairs exercise deterministic tie-breaking across page boundaries.
    let title = match idx % 101 {
        0 => format!("shared motif {:04}", idx / 101),
        1 => format!("Shared Motif {:04}", idx / 101),
        _ => format!("Track {idx:04} — {artist}"),
    };
    MediaItem {
        id: MediaId::new(),
        universe: Universe::Music,
        kind: MediaKind::Track,
        title,
        subtitle: None,
        artists: vec![artist],
        album: Some(format!("Session {:02}", (idx % 40) + 1)),
        album_id: None,
        track_number: Some(((idx % 20) + 1) as u32),
        disc_number: Some(1),
        duration_ms: Some(180_000 + ((idx % 60) as u64) * 1_000),
        isrc: None,
        artwork_url: None,
        artwork_plugin_id: None,
        explicit: false,
        liked: false,
        liked_at_ms: None,
        created_at_ms: ts,
        updated_at_ms: ts,
    }
}

fn seed_local_library(store: &LibraryStore, imports: &Path) -> (LocalFolder, Vec<TrackRef>) {
    let (folder, new) = store
        .track_folder("content://tree/lib", "Library", BASE_TS)
        .unwrap();
    assert!(new);
    let fid = &folder.id;
    let scan = store.begin_folder_scan(fid).unwrap();
    let mut tracks = Vec::with_capacity(TOTAL_TRACKS);
    for idx in 0..TOTAL_TRACKS {
        let ts = BASE_TS + (idx as i64) * 10;
        let path = imports.join(format!("t{idx:04}.flac"));
        let canon = write_fixture(&path, idx, 64);
        let item = build_track(idx, ts);
        let saved = if idx < FOLDER_TRACKS {
            let (doc, stamp) = (format!("doc-{idx:04}"), format!("64:{ts}"));
            store.ingest_folder_audio(fid, &scan, &doc, &stamp, &canon, None, item)
        } else {
            store.ingest_audio_import(&canon, None, item)
        }
        .unwrap();
        tracks.push((saved.id, path));
    }
    assert!(
        store
            .finish_folder_scan(fid, &scan, false, false, BASE_TS + 10_000)
            .unwrap()
    );
    (folder, tracks)
}

fn seed_likes_and_history(store: &LibraryStore, tracks: &[TrackRef]) -> (usize, i64) {
    let like_base = BASE_TS + 50_000;
    for pos in 0..LIKED_COUNT {
        // 7 is coprime to 1,020 so pos = 0 likes focal (0) with unique indices; tie in fours.
        let id = &tracks[(pos * 7) % TOTAL_TRACKS].0;
        let ts = like_base + ((pos / 4) as i64) * 1_000;
        assert!(store.set_liked(id, true, ts).unwrap());
    }
    let (hist_base, other, focal_n) = (BASE_TS + 100_000, 114usize, 6usize);
    for n in 0..other {
        let id = &tracks[1 + (n * 7) % (TOTAL_TRACKS - 1)].0;
        let ts = hist_base + (n as i64) * 1_000;
        store.record_play_history(id, ts, 150_000, true).unwrap();
    }
    let (tied_ts, focal_id) = (hist_base + 500_000, &tracks[0].0);
    for p in 0..focal_n {
        let ts = tied_ts.min(hist_base + 400_000 + (p as i64) * 25_000);
        store
            .record_play_history(focal_id, ts, 190_000, true)
            .unwrap();
    }
    (other + focal_n, tied_ts)
}

fn seed_playlist(store: &LibraryStore, tracks: &[TrackRef]) -> (String, Vec<MediaId>) {
    let run = |action, ts, fill: &dyn Fn(&mut PlaylistEdit)| {
        let mut edit = PlaylistEdit {
            action,
            id: None,
            version: None,
            title: None,
            track_id: None,
            position: None,
            target: None,
        };
        fill(&mut edit);
        let res = store.edit_music_playlist(edit, ts).unwrap();
        assert!(!res.stale && res.mutated);
        res.id
    };
    let ts = BASE_TS + 700_000;
    let pid = run(PlaylistAction::Create, ts, &|e| {
        e.title = Some("Night Transit".into())
    })
    .unwrap();
    let mut expected = Vec::with_capacity(130);
    // Duplicate focal occurrences at slots 0 and 105 span both 100- and 45-item page bounds.
    for slot in 0..130usize {
        let tid = if slot == 0 || slot == 105 {
            tracks[0].0.clone()
        } else {
            tracks[1 + (slot * 7) % (TOTAL_TRACKS - 1)].0.clone()
        };
        let ver = store
            .music_playlist_page(&pid, 0, 1)
            .unwrap()
            .unwrap()
            .playlist
            .version;
        run(PlaylistAction::Append, ts + 10 + slot as i64, &|e| {
            e.id = Some(pid.clone());
            e.version = Some(ver.clone());
            e.track_id = Some(tid.0.clone());
        });
        expected.push(tid);
    }
    (pid, expected)
}

fn seed_offline_copies(
    store: &LibraryStore,
    mgr: &DownloadManager,
    tracks: &[TrackRef],
) -> (OfflineRef, OfflineRef, Vec<OfflineRef>) {
    let base = BASE_TS + 900_000;
    let mut rows = Vec::with_capacity(OFFLINE_COUNT);
    for idx in 0..OFFLINE_COUNT {
        let media_id = tracks[if idx < 2 { idx } else { idx * 7 }].0.clone();
        let id = format!("l9-dl-{idx:03}");
        let (path, _) = mgr.paths_for(&id, &format!("dl-{idx:03}.m4a"));
        let len = 2_048 + (idx as u64) * 32;
        write_fixture(&path, idx + 50_000, len as usize);
        let updated_at_ms = base + ((idx / 2) as i64) * 1_000; // Pair timestamps for `d.id ASC`.
        let rec = DownloadRecord {
            id: id.clone(),
            media_id: media_id.clone(),
            plugin_id: "org.vehicoule.test".into(),
            provider_item_id: format!("prov-{idx:03}"),
            source_url: format!("https://example.invalid/{idx:03}"),
            local_path: path.to_string_lossy().into_owned(),
            total_bytes: Some(len),
            downloaded_bytes: len,
            etag: Some(format!("\"e-{idx:03}\"")),
            last_modified: None,
            sha256: None,
            status: DownloadStatus::Completed,
            error_code: None,
            updated_at_ms,
        };
        store.upsert_download(&rec).unwrap();
        rows.push((updated_at_ms, (id, media_id, path, len)));
    }
    let (focal, retained) = (rows[0].1.clone(), rows[1].1.clone());
    rows.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.0.cmp(&b.1.0)));
    (focal, retained, rows.into_iter().map(|(_, r)| r).collect())
}

fn collect_pages<T>(
    size: u32,
    mut fetch: impl FnMut(u32, u32) -> Result<Vec<T>, CoreError>,
) -> Vec<T> {
    let (mut out, mut offset) = (Vec::new(), 0u32);
    loop {
        let page = fetch(offset, size).unwrap();
        let done = page.len() < size as usize;
        out.extend(page);
        if done {
            return out;
        }
        offset = offset.checked_add(size).unwrap();
    }
}

fn assert_uneven<T: PartialEq + Debug>(
    a: u32,
    b: u32,
    mut fetch: impl FnMut(u32, u32) -> Result<Vec<T>, CoreError>,
) -> Vec<T> {
    let first = collect_pages(a, &mut fetch);
    assert_eq!(first, collect_pages(b, &mut fetch));
    first
}

fn liked_pages(store: &LibraryStore, size: u32) -> (MusicOverview, Vec<MediaItem>) {
    let mut ov = None;
    let items = collect_pages(size, |o, l| {
        let p = store.music_page(o, l)?;
        assert_eq!(p.overview.is_some(), o == 0);
        ov = ov.take().or(p.overview);
        Ok(p.tracks)
    });
    (ov.unwrap(), items)
}

fn playlist_pages(store: &LibraryStore, pid: &str, size: u32) -> (MusicPlaylist, Vec<MediaItem>) {
    let mut hdr = None;
    let items = collect_pages(size, |o, l| {
        let p = store.music_playlist_page(pid, o, l)?.unwrap();
        let first = hdr.get_or_insert_with(|| p.playlist.clone());
        assert_eq!(first, &p.playlist);
        Ok(p.tracks)
    });
    (hdr.unwrap(), items)
}

fn history_page(store: &LibraryStore, o: u32, l: u32) -> Result<Vec<HistoryRow>, CoreError> {
    let row = |e: ListeningEntry| {
        let (occ, ts) = (e.occurrence.unwrap(), e.started_at_ms.unwrap());
        (e.track.id, occ, ts, e.track.liked)
    };
    Ok(store.music_history(o, l)?.into_iter().map(row).collect())
}

fn assert_ordered<T, K: Ord>(items: &[T], key: impl Fn(&T) -> K, label: &str) {
    assert!(
        items.windows(2).all(|p| key(&p[0]) < key(&p[1])),
        "{label} out of order"
    );
}

fn liked_key(i: &MediaItem) -> (Reverse<Option<i64>>, Reverse<i64>, String) {
    let id = i.id.0.clone();
    (Reverse(i.liked_at_ms), Reverse(i.updated_at_ms), id)
}

fn title_key(i: &MediaItem) -> (String, String, String, String, String) {
    let (t, a, id) = (i.title.clone(), i.artists.join(" "), i.id.0.clone());
    (t.to_ascii_lowercase(), t, a.to_ascii_lowercase(), a, id)
}

fn assert_overview(ov: &MusicOverview) {
    assert_eq!(ov.saved_tracks, TOTAL_TRACKS as i64);
    assert_eq!(ov.liked_tracks, LIKED_COUNT as i64);
    assert!(ov.has_history);
}

fn assert_focal(store: &LibraryStore, focal: &TrackRef, pid: &str, fid: &str, active: bool) {
    let saved = store.get_media_item(&focal.0).unwrap().unwrap();
    assert_eq!(saved.id, focal.0);
    assert!(saved.liked && focal.1.is_file());
    assert!(store.heard_track(&focal.0).unwrap());
    assert!(store.music_playlist_member(pid, &focal.0).unwrap());
    let in_folder = store.local_track_member(Some(fid), &focal.0).unwrap();
    let in_none = store.local_track_member(None, &focal.0).unwrap();
    assert_eq!((in_folder, in_none), (active, !active));
}

fn assert_persisted(store: &LibraryStore, mgr: &DownloadManager, exp: &ExpectedState<'_>) {
    let (ov, liked) = liked_pages(store, 73);
    assert_overview(&ov);
    assert_eq!(liked, exp.liked);
    assert!(store.local_folders(0, 10).unwrap().is_empty());
    let local = collect_pages(67, |o, l| store.local_tracks(None, o, l));
    assert_eq!(local, exp.local_none);
    let hist = collect_pages(61, |o, l| history_page(store, o, l));
    assert_eq!(hist, exp.history);
    let (hdr, tracks) = playlist_pages(store, exp.playlist_id, 45);
    assert_eq!(&hdr, exp.playlist_header);
    assert_eq!(tracks, exp.playlist_tracks);
    let off = collect_pages(43, |o, l| mgr.offline_page(false, o, l, &NoNetworkGateway));
    assert_eq!(off, exp.offline);
}

#[test]
fn large_library_pagination_identity_folder_stop_reopen_and_offline_removal() {
    let env = TestEnv::new();
    let gw = &NoNetworkGateway;
    let (store, mgr, change_rx) = env.open();

    // 1. Seed 1,020 SQLite tracks (900 tracked folder + 120 individual), likes, repeated
    //    history, playlist duplicates, and 115 verified offline copies on disk.
    let (folder, tracks) = seed_local_library(&store, &env.0.join("imports"));
    let (focal, kept_track) = (&tracks[0], &tracks[1]);
    let (history_count, tied_ts) = seed_likes_and_history(&store, &tracks);
    let (pid, expected_pl_ids) = seed_playlist(&store, &tracks);
    let (focal_dl, kept_dl, expected_off) = seed_offline_copies(&store, &mgr, &tracks);

    // 2. Verify uneven multi-page ordering and focal identity across all surfaces.
    let (ov, liked) = liked_pages(&store, 100);
    assert_overview(&ov);
    assert_eq!(liked, liked_pages(&store, 73).1);
    assert_eq!(liked.len(), LIKED_COUNT);
    assert_ordered(&liked, liked_key, "likes");
    assert!(liked.iter().any(|t| t.id == focal.0));

    let history = assert_uneven(100, 61, |o, l| history_page(&store, o, l));
    assert_eq!(history.len(), history_count);
    assert_ordered(&history, |r| (Reverse(r.2), Reverse(r.1)), "history");
    assert_eq!((&history[0].0, history[0].2), (&focal.0, tied_ts));
    assert_eq!((&history[1].0, history[1].2), (&focal.0, tied_ts));
    assert!(history[0].1 > history[1].1);
    assert_eq!(history.iter().filter(|r| r.0 == focal.0 && r.3).count(), 6);

    let (pl_header, pl_tracks) = playlist_pages(&store, &pid, 100);
    let (pl_h45, pl_t45) = playlist_pages(&store, &pid, 45);
    assert_eq!((&pl_header, &pl_tracks), (&pl_h45, &pl_t45));
    assert_eq!(pl_header.count as usize, expected_pl_ids.len());
    assert_eq!(pl_header.cover_id.as_deref(), Some(focal.0.as_str()));
    let pl_ids: Vec<MediaId> = pl_tracks.iter().map(|t| t.id.clone()).collect();
    assert_eq!(pl_ids, expected_pl_ids);
    assert_eq!((&pl_ids[0], &pl_ids[105]), (&focal.0, &focal.0));

    let folder_tracks = assert_uneven(100, 77, |o, l| store.local_tracks(Some(&folder.id), o, l));
    assert_eq!(folder_tracks.len(), FOLDER_TRACKS);
    assert_ordered(&folder_tracks, title_key, "folder tracks");
    let ind_count = collect_pages(53, |o, l| store.local_tracks(None, o, l)).len();
    assert_eq!(ind_count, INDIVIDUAL_TRACKS);
    assert_focal(&store, focal, &pid, &folder.id, true);

    let offline = assert_uneven(100, 43, |o, l| mgr.offline_page(false, o, l, gw));
    assert_eq!(offline.len(), expected_off.len());
    for (e, (id, mid, _, len)) in offline.iter().zip(&expected_off) {
        assert_eq!((&e.id, &e.item.id, e.reclaimable_bytes), (id, mid, *len));
        assert!(e.playable && e.can_remove);
    }
    assert!(mgr.offline_member(&focal_dl.0, &focal.0).unwrap());
    assert!(mgr.offline_member(&kept_dl.0, &kept_track.0).unwrap());

    // 3. Stop folder tracking: files and library links survive under retained local tracks.
    assert!(store.stop_folder(&folder.id).unwrap());
    assert!(store.local_folder(&folder.id).unwrap().is_none());
    let retained_local = assert_uneven(100, 67, |o, l| store.local_tracks(None, o, l));
    assert_eq!(retained_local.len(), TOTAL_TRACKS);
    assert_ordered(&retained_local, title_key, "retained local tracks");
    assert_focal(&store, focal, &pid, &folder.id, false);
    assert!(change_rx.try_recv().is_err());

    // 4. Reopen SQLite + DownloadManager and assert full cross-slice persistence.
    drop((mgr, store));
    let (store, mgr, change_rx) = env.open();
    let mut expected = ExpectedState {
        liked: &liked,
        local_none: &retained_local,
        history: &history,
        playlist_id: &pid,
        playlist_header: &pl_header,
        playlist_tracks: &pl_tracks,
        offline: &offline,
    };
    assert_persisted(&store, &mgr, &expected);

    // 5. Remove focal's verified offline copy; confirm local file, focal identity, and
    //    retained sibling offline copy all remain intact.
    let ver = &offline.iter().find(|e| e.id == focal_dl.0).unwrap().version;
    let out = mgr
        .manage_download(&focal_dl.0, ver, OfflineAction::Remove, gw)
        .unwrap();
    assert!(matches!(out, OfflineActionOutcome::Applied));
    change_rx.recv_timeout(SYNC_TIMEOUT).unwrap();

    assert!(!focal_dl.2.exists() && focal.1.is_file());
    assert!(store.get_download(&focal_dl.0).unwrap().is_none());
    assert!(!mgr.offline_member(&focal_dl.0, &focal.0).unwrap());
    assert!(mgr.offline_member(&kept_dl.0, &kept_track.0).unwrap());

    let offline_after = assert_uneven(100, 43, |o, l| mgr.offline_page(false, o, l, gw));
    assert_eq!(offline_after.len(), OFFLINE_COUNT - 1);
    assert!(offline_after.iter().all(|e| e.id != focal_dl.0));
    let kept = offline_after.iter().find(|e| e.id == kept_dl.0).unwrap();
    assert_eq!(kept.item.id, kept_track.0);
    assert_eq!(kept.reclaimable_bytes, kept_dl.3);
    assert!(kept.playable && kept_dl.2.is_file());
    assert_focal(&store, focal, &pid, &folder.id, false);

    // 6. Final reopen confirms removal, retained copy, and focal identity persist on disk.
    drop((mgr, store));
    let (store, mgr, _final_rx) = env.open();
    expected.offline = &offline_after;
    assert_persisted(&store, &mgr, &expected);
    assert!(kept_dl.2.is_file());
    assert_focal(&store, focal, &pid, &folder.id, false);
}
