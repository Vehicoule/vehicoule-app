use vehicoule_desktop::{DesktopConfig, DesktopHost};

use super::*;

#[test]
fn desktop_host_reopens_its_library_and_plays_local_audio_with_libmpv() {
    let root = TempDirGuard::new("vehicoule-ffi-desktop");
    let data = root.path().join("data");
    let cache = root.path().join("cache");
    let downloads = data.join("downloads");
    std::fs::create_dir_all(&downloads).unwrap();
    let wav_path = downloads.join("track.wav");
    let pcm_bytes = 8_000u32 * 2 * 10;
    let mut wav = b"RIFF".to_vec();
    wav.extend_from_slice(&(36 + pcm_bytes).to_le_bytes());
    // PCM, mono, 8 kHz, 16 bits per sample.
    wav.extend_from_slice(
        b"WAVEfmt \x10\0\0\0\x01\0\x01\0\x40\x1f\0\0\x80\x3e\0\0\x02\0\x10\0data",
    );
    wav.extend_from_slice(&pcm_bytes.to_le_bytes());
    wav.resize(wav.len() + pcm_bytes as usize, 0);
    std::fs::write(&wav_path, wav).unwrap();

    let playlist = FfiCollection {
        id: "desktop-playlist".into(),
        universe: FfiUniverse::Music,
        kind: FfiCollectionKind::Playlist,
        title: "Desktop playlist".into(),
        description: None,
        artwork_url: None,
        created_at_ms: 2_000,
        updated_at_ms: 2_000,
    };
    let mut track = sample_ffi_item("desktop-track", "Local track");
    track.duration_ms = Some(10_000);
    {
        let store = LibraryStore::open(data.join("library.db")).unwrap();
        let canonical = std::fs::canonicalize(&wav_path).unwrap();
        let track = store
            .ingest_local_file_item(canonical.to_str().unwrap(), track.clone().into())
            .unwrap();
        store.set_liked(&track.id, true, 2_000).unwrap();
        store.upsert_collection(&playlist.clone().into()).unwrap();
        store
            .add_to_collection(&playlist.id, &track.id, 2_000)
            .unwrap();
    }

    let host = match VehicouleHost::open_persistent(
        data.clone(),
        cache.clone(),
        HostPlayer::Desktop(MpvConfig { audio_null: true }),
    ) {
        Ok(host) => host,
        Err(FfiError::Playback { detail })
            if detail.starts_with("failed to load libmpv:")
                && std::env::var_os("LIBMPV_LGPL_DIR").is_none_or(|path| path.is_empty())
                && !matches!(
                    std::env::var("VEHICOULE_REQUIRE_LIVE_LIBMPV").as_deref(),
                    Ok("1" | "true" | "TRUE")
                ) =>
        {
            return;
        }
        Err(error) => panic!("open desktop host: {error}"),
    };
    assert!(!data.join("library.sqlite").exists());
    assert!(host.platform_player.is_none());
    assert!(matches!(
        host.open_playback_stream("platform-token".into(), 0, None, 100),
        Err(FfiError::NotFound { .. })
    ));
    let library = host.refresh_library(FfiUniverse::Music).unwrap();
    let [liked] = library.liked_items.as_slice() else {
        panic!("expected exactly one liked track");
    };
    assert_eq!(liked.id, track.id);
    assert_eq!(
        library.collections.as_slice(),
        std::slice::from_ref(&playlist)
    );
    assert_eq!(
        host.collection_items(playlist.id).unwrap().as_slice(),
        std::slice::from_ref(liked),
    );

    let mut player = host.snapshots.subscribe_player();
    let mut playhead = host.playhead_rx.clone();
    host.playback_set_queue(vec![liked.id.clone()], 0).unwrap();
    let load_id = host.tokio.block_on(async {
        tokio::time::timeout(Duration::from_secs(3), async {
            player
                .wait_for(|snapshot| snapshot.state == vehicoule_core::PlaybackState::Playing)
                .await
                .unwrap();
            let sample = playhead
                .wait_for(|sample| sample.confirmed && sample.duration_ms == Some(10_000))
                .await
                .unwrap();
            sample.load_id
        })
        .await
        .expect("libmpv published playback and a confirmed playhead")
    });
    let playing = host.player_snapshot();
    assert_eq!(playing.state, FfiPlaybackState::Playing);
    assert!(playing.last_error.is_none());
    assert_eq!(host.playhead_snapshot().load_id, load_id);
    assert_eq!(host.playhead_snapshot().duration_ms, Some(10_000));

    host.playback_pause().unwrap();
    host.tokio.block_on(async {
        tokio::time::timeout(
            Duration::from_secs(3),
            player.wait_for(|snapshot| snapshot.state == vehicoule_core::PlaybackState::Paused),
        )
        .await
        .unwrap()
        .unwrap();
    });
    host.playback_seek(3_000).unwrap();
    let saved_position_ms = host.tokio.block_on(async {
        tokio::time::timeout(
            Duration::from_secs(3),
            playhead.wait_for(|sample| sample.load_id == load_id && sample.seek_id > 0),
        )
        .await
        .unwrap()
        .unwrap()
        .position_ms
    });
    assert!(
        saved_position_ms.abs_diff(3_000) <= 300,
        "expected confirmed seek near 3000 ms, got {saved_position_ms} ms"
    );
    let entry_id = host.queue_snapshot().current_entry_id;
    drop(host);

    // A native Rust shell can resume the same checkpoint and change repeat
    // mode without replacing the queue or opening the audio output.
    {
        let native = DesktopHost::open(DesktopConfig::new(&data, cache.join("artwork"))).unwrap();
        assert_eq!(native.queue_snapshot().current_entry_id, entry_id);
        let state = native.player_state();
        assert_eq!(state.snapshot.state, vehicoule_core::PlaybackState::Paused);
        assert!(state.current_liked);
        assert_eq!(state.playhead.position_ms, saved_position_ms);
        native
            .set_repeat_mode(vehicoule_core::RepeatMode::One)
            .unwrap();
    }
    let reopened = VehicouleHost::open_persistent(
        data,
        cache,
        HostPlayer::Desktop(MpvConfig { audio_null: true }),
    )
    .unwrap();
    assert_eq!(reopened.player_snapshot().repeat_mode, FfiRepeatMode::One);
    assert_eq!(reopened.player_snapshot().state, FfiPlaybackState::Paused);
    assert_eq!(
        reopened.player_snapshot().current_item.unwrap().id,
        track.id
    );
    assert_eq!(reopened.queue_snapshot().current_entry_id, entry_id);
    assert_eq!(reopened.playhead_snapshot().position_ms, saved_position_ms);
    assert!(!reopened.playhead_snapshot().is_playing);
    let mut player = reopened.snapshots.subscribe_player();
    let mut playhead = reopened.playhead_rx.clone();
    reopened.playback_play().unwrap();
    reopened.tokio.block_on(async {
        tokio::time::timeout(Duration::from_secs(3), async {
            player
                .wait_for(|snapshot| snapshot.state == vehicoule_core::PlaybackState::Playing)
                .await
                .unwrap();
            playhead
                .wait_for(|sample| {
                    sample.confirmed && sample.position_ms.abs_diff(saved_position_ms) <= 300
                })
                .await
                .unwrap();
        })
        .await
        .expect("libmpv must resume near the saved position");
    });
}
