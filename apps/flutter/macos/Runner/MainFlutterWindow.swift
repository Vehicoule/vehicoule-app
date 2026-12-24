import AVFoundation
import Cocoa
import CoreMedia
import FlutterMacOS
import ImageIO
import MediaPlayer

enum NowPlayingArtwork {
  static let maximumEncodedByteCount = 8 * 1024 * 1024
  static let maximumDimension = 512
  static let maximumSourcePixelCount = 64_000_000

  static func makeArtwork(from value: Any?) -> MPMediaItemArtwork? {
    guard let typedData = value as? FlutterStandardTypedData,
          typedData.type == .uInt8 else {
      return nil
    }
    return makeArtwork(from: typedData.data)
  }

  static func makeArtwork(from data: Data) -> MPMediaItemArtwork? {
    guard let image = image(from: data) else { return nil }
    return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
  }

  static func image(from data: Data) -> NSImage? {
    guard !data.isEmpty,
          data.count <= maximumEncodedByteCount,
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int,
          let height = properties[kCGImagePropertyPixelHeight] as? Int,
          width > 0,
          height > 0,
          width <= maximumSourcePixelCount / height else {
      return nil
    }

    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
      return nil
    }
    let size = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
    guard size.width > 0,
          size.height > 0,
          max(size.width, size.height) <= CGFloat(maximumDimension) else {
      return nil
    }
    return NSImage(cgImage: cgImage, size: size)
  }

  static func apply(_ artwork: MPMediaItemArtwork?, to info: inout [String: Any]) {
    if let artwork = artwork {
      info[MPMediaItemPropertyArtwork] = artwork
    } else {
      info.removeValue(forKey: MPMediaItemPropertyArtwork)
    }
  }
}

/// Runner window hosting the Flutter view controller and the native macOS audio
/// bridge (`org.vehicoule/blood_audio` and `org.vehicoule/blood_audio_events`).
class MainFlutterWindow: NSWindow {
  private var audioBridge: BloodAudioBridge?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    audioBridge = BloodAudioBridge(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  override func close() {
    audioBridge?.release()
    audioBridge = nil
    super.close()
  }
}

/// Real macOS audio bridge backed by `AVPlayer` (for local audio files and
/// streaming URLs) with a lock-guarded `AVAudioEngine` (`AVAudioSourceNode`)
/// 440 Hz PCM fallback for synthetic/fixture tracks, plus `MPNowPlayingInfoCenter`
/// metadata and `MPRemoteCommandCenter` transport handlers.
private final class BloodAudioBridge: NSObject, FlutterStreamHandler {
  static let methodChannelName = "org.vehicoule/blood_audio"
  static let eventChannelName = "org.vehicoule/blood_audio_events"
  static let sampleRate = 44100.0
  static let sineFrequency = 440.0
  static let sineAmplitude = 0.08

  private let methodChannel: FlutterMethodChannel
  private let eventChannel: FlutterEventChannel
  private let lock = NSLock()
  private var eventSink: FlutterEventSink?
  private var released = false

  // Real-time render-thread state (guarded by `lock`).
  private var engine: AVAudioEngine?
  private var sourceNode: AVAudioSourceNode?
  private var engineError: String?
  private var phase = 0.0
  private var framesWritten: Int64 = 0
  private var positionMs: Int64 = 0
  private var seekBaseMs: Int64 = 0
  private var seekBaseFrames: Int64 = 0
  private var playing = false
  private var useMediaPlayer = false
  private var gain: Float = 1.0
  private var title = ""
  private var artist = ""
  private var durationMs: Int64 = 0
  private var sessionActive = false

  // Main-thread-only media player & remote command state.
  private var avPlayer: AVPlayer?
  private var playerEndObserver: NSObjectProtocol?
  private var currentMediaURL: URL?
  private var nowPlayingArtwork: MPMediaItemArtwork?
  private var remoteCommandTargets: [(MPRemoteCommand, Any)] = []

  init(messenger: FlutterBinaryMessenger) {
    methodChannel = FlutterMethodChannel(
      name: BloodAudioBridge.methodChannelName,
      binaryMessenger: messenger
    )
    eventChannel = FlutterEventChannel(
      name: BloodAudioBridge.eventChannelName,
      binaryMessenger: messenger
    )
    super.init()
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
    eventChannel.setStreamHandler(self)
    installRemoteCommands()
  }

  deinit {
    release()
  }

  // MARK: - FlutterStreamHandler

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    lock.lock()
    eventSink = events
    lock.unlock()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    lock.lock()
    eventSink = nil
    lock.unlock()
    return nil
  }

  // MARK: - Method channel

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "play":
      result(doPlay(args))
    case "pause":
      result(doPause(args))
    case "seek":
      result(doSeek(args))
    case "updateTrack":
      result(doUpdateTrack(args))
    case "duck":
      result(doDuck(args))
    case "status":
      result(doStatus())
    case "stop":
      result(doStop())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func int64Value(_ value: Any?) -> Int64? {
    if let number = value as? NSNumber {
      return number.int64Value
    }
    return nil
  }

  private func doubleValue(_ value: Any?) -> Double? {
    if let number = value as? NSNumber {
      return number.doubleValue
    }
    return nil
  }

  private func resolveMediaURL(from args: [String: Any]?) -> (specified: Bool, url: URL?) {
    guard let args = args else { return (false, nil) }
    let hasPath = args.keys.contains("path")
    let hasURL = args.keys.contains("url")
    guard hasPath || hasURL else { return (false, nil) }

    if let path = args["path"] as? String, !path.isEmpty {
      return (true, URL(fileURLWithPath: path))
    }
    if let rawURL = args["url"] as? String, !rawURL.isEmpty {
      if let parsed = URL(string: rawURL), parsed.scheme != nil {
        return (true, parsed)
      }
      return (true, URL(fileURLWithPath: rawURL))
    }
    return (true, nil)
  }

  // MARK: - Method implementations (main thread)

  private func doPlay(_ args: [String: Any]?) -> [String: Any] {
    let mediaSpec = resolveMediaURL(from: args)
    // Play supplies the complete artwork value for the track. Missing or
    // invalid bytes clear the previous cover instead of leaving a stale one.
    nowPlayingArtwork = NowPlayingArtwork.makeArtwork(from: args?["artworkBytes"])

    lock.lock()
    if let value = args?["title"] as? String { title = value }
    if let value = args?["artist"] as? String { artist = value }
    if let value = int64Value(args?["durationMs"]) { durationMs = max(0, value) }
    var explicitPosition: Int64? = nil
    if let value = int64Value(args?["positionMs"]) {
      let clamped = durationMs > 0 ? min(max(value, 0), durationMs) : max(value, 0)
      positionMs = clamped
      seekBaseMs = clamped
      seekBaseFrames = framesWritten
      explicitPosition = clamped
    }
    playing = true
    sessionActive = true
    let currentGain = gain
    let targetPosition = explicitPosition
    lock.unlock()

    if mediaSpec.specified {
      if let mediaURL = mediaSpec.url {
        configureMediaPlayer(
          url: mediaURL,
          startPositionMs: targetPosition ?? 0,
          gain: currentGain,
          autoPlay: true
        )
      } else {
        tearDownMediaPlayer()
        ensureEngine()
      }
    } else if let player = avPlayer {
      player.volume = currentGain
      if let pos = targetPosition {
        player.seek(
          to: CMTime(value: pos, timescale: 1000),
          toleranceBefore: .zero,
          toleranceAfter: .zero
        )
      }
      player.play()
    } else {
      ensureEngine()
    }

    updateNowPlaying()
    return statusMap()
  }

  private func doPause(_ args: [String: Any]?) -> [String: Any] {
    let explicitPos = int64Value(args?["positionMs"])
    let livePos = currentMediaPositionMs()

    avPlayer?.pause()
    if let pos = explicitPos, let player = avPlayer {
      player.seek(
        to: CMTime(value: max(0, pos), timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }

    lock.lock()
    if let pos = explicitPos {
      let clamped = durationMs > 0 ? min(max(pos, 0), durationMs) : max(pos, 0)
      positionMs = clamped
      seekBaseMs = clamped
      seekBaseFrames = framesWritten
    } else if let pos = livePos {
      positionMs = pos
      seekBaseMs = pos
      seekBaseFrames = framesWritten
    }
    playing = false
    lock.unlock()

    updateNowPlaying()
    return statusMap()
  }

  private func doSeek(_ args: [String: Any]?) -> [String: Any] {
    let pos = int64Value(args?["positionMs"]) ?? 0
    let clamped = doSeekInternal(pos)
    return ["positionMs": clamped]
  }

  private func doUpdateTrack(_ args: [String: Any]?) -> [String: Any] {
    let mediaSpec = resolveMediaURL(from: args)

    lock.lock()
    if let value = args?["title"] as? String { title = value }
    if let value = args?["artist"] as? String { artist = value }
    if let value = int64Value(args?["durationMs"]) { durationMs = max(0, value) }
    let nextPos = max(0, int64Value(args?["positionMs"]) ?? 0)
    positionMs = durationMs > 0 ? min(nextPos, durationMs) : nextPos
    seekBaseMs = positionMs
    seekBaseFrames = framesWritten
    let isPlaying = playing
    let currentGain = gain
    let startPos = positionMs
    let currentTitle = title
    let currentArtist = artist
    let currentDuration = durationMs
    lock.unlock()

    if let mediaURL = mediaSpec.url {
      configureMediaPlayer(
        url: mediaURL,
        startPositionMs: startPos,
        gain: currentGain,
        autoPlay: isPlaying
      )
    } else {
      tearDownMediaPlayer()
      if isPlaying {
        ensureEngine()
      }
    }

    updateNowPlaying()
    return [
      "title": currentTitle,
      "artist": currentArtist,
      "durationMs": currentDuration,
      "positionMs": startPos,
      "mode": avPlayer != nil ? "media" : "tone",
    ]
  }

  private func doDuck(_ args: [String: Any]?) -> [String: Any] {
    let rawGain = doubleValue(args?["gain"]) ?? 0.2
    let clamped = Float(min(max(rawGain, 0.0), 1.0))
    setGain(clamped)
    return statusMap()
  }

  private func doStatus() -> [String: Any] {
    syncMediaMetrics()
    let map = statusMap()
    updateNowPlaying()
    return map
  }

  private func doStop() -> [String: Any] {
    tearDownMediaPlayer()

    lock.lock()
    playing = false
    sessionActive = false
    positionMs = 0
    seekBaseMs = 0
    seekBaseFrames = framesWritten
    let activeEngine = engine
    engine = nil
    sourceNode = nil
    lock.unlock()

    activeEngine?.stop()
    clearNowPlaying()
    return statusMap()
  }

  // MARK: - Transport internals (main thread)

  private func doPlayInternal() {
    lock.lock()
    if playing {
      lock.unlock()
      return
    }
    playing = true
    sessionActive = true
    let currentGain = gain
    lock.unlock()

    if let player = avPlayer {
      player.volume = currentGain
      player.play()
    } else {
      ensureEngine()
    }
    updateNowPlaying()
  }

  private func doPauseInternal() {
    let livePos = currentMediaPositionMs()
    avPlayer?.pause()

    lock.lock()
    if let pos = livePos {
      positionMs = pos
      seekBaseMs = pos
      seekBaseFrames = framesWritten
    }
    if !playing {
      lock.unlock()
      return
    }
    playing = false
    lock.unlock()

    updateNowPlaying()
  }

  @discardableResult
  private func doSeekInternal(_ pos: Int64) -> Int64 {
    lock.lock()
    let duration = durationMs
    let clamped = duration > 0 ? min(max(pos, 0), duration) : max(pos, 0)
    positionMs = clamped
    seekBaseMs = clamped
    seekBaseFrames = framesWritten
    lock.unlock()

    if let player = avPlayer {
      player.seek(
        to: CMTime(value: clamped, timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }
    updateNowPlaying()
    return clamped
  }

  private func setGain(_ value: Float) {
    lock.lock()
    gain = value
    lock.unlock()
    avPlayer?.volume = value
    updateNowPlaying()
  }

  // MARK: - AVPlayer media playback (main thread)

  private func configureMediaPlayer(
    url: URL,
    startPositionMs: Int64,
    gain: Float,
    autoPlay: Bool
  ) {
    if currentMediaURL == url, let existing = avPlayer {
      existing.volume = gain
      if startPositionMs > 0 {
        existing.seek(
          to: CMTime(value: startPositionMs, timescale: 1000),
          toleranceBefore: .zero,
          toleranceAfter: .zero
        )
      }
      if autoPlay {
        existing.play()
      } else {
        existing.pause()
      }
      lock.lock()
      useMediaPlayer = true
      engineError = nil
      lock.unlock()
      return
    }

    tearDownMediaPlayer()

    let item = AVPlayerItem(url: url)
    let player = AVPlayer(playerItem: item)
    player.volume = gain
    currentMediaURL = url
    avPlayer = player

    playerEndObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      self?.handleMediaPlaybackEnded()
    }

    lock.lock()
    useMediaPlayer = true
    engineError = nil
    lock.unlock()

    if startPositionMs > 0 {
      player.seek(
        to: CMTime(value: startPositionMs, timescale: 1000),
        toleranceBefore: .zero,
        toleranceAfter: .zero
      )
    }
    if autoPlay {
      player.play()
    }
  }

  private func tearDownMediaPlayer() {
    if let observer = playerEndObserver {
      NotificationCenter.default.removeObserver(observer)
      playerEndObserver = nil
    }
    avPlayer?.pause()
    avPlayer?.replaceCurrentItem(with: nil)
    avPlayer = nil
    currentMediaURL = nil

    lock.lock()
    useMediaPlayer = false
    lock.unlock()
  }

  private func handleMediaPlaybackEnded() {
    let liveDuration = currentMediaDurationMs()
    lock.lock()
    playing = false
    if let dur = liveDuration, dur > 0 {
      durationMs = dur
      positionMs = dur
    } else if durationMs > 0 {
      positionMs = durationMs
    }
    seekBaseMs = positionMs
    seekBaseFrames = framesWritten
    lock.unlock()

    updateNowPlaying()
    sendEvent(["action": "ended"])
  }

  private func currentMediaPositionMs() -> Int64? {
    guard let player = avPlayer else { return nil }
    let time = player.currentTime()
    guard time.isValid, time.isNumeric else { return nil }
    let seconds = CMTimeGetSeconds(time)
    guard seconds.isFinite, seconds >= 0 else { return nil }
    return Int64(seconds * 1000.0)
  }

  private func currentMediaDurationMs() -> Int64? {
    guard let item = avPlayer?.currentItem else { return nil }
    let time = item.duration
    guard time.isValid, time.isNumeric else { return nil }
    let seconds = CMTimeGetSeconds(time)
    guard seconds.isFinite, seconds > 0 else { return nil }
    return Int64(seconds * 1000.0)
  }

  private func syncMediaMetrics() {
    let livePos = currentMediaPositionMs()
    let liveDur = currentMediaDurationMs()
    guard livePos != nil || liveDur != nil else { return }
    lock.lock()
    if let dur = liveDur, durationMs == 0 {
      durationMs = dur
    }
    if let pos = livePos {
      positionMs = durationMs > 0 ? min(pos, durationMs) : pos
    }
    lock.unlock()
  }

  // MARK: - AVAudioEngine synthetic PCM fallback

  /// Starts the engine on first use. A headless host without an audio device
  /// makes `engine.start()` throw; the error is reported through `status()` as
  /// `engineError` and `framesWritten` stays 0 instead of crashing.
  private func ensureEngine() {
    lock.lock()
    let existing = engine
    lock.unlock()
    if let existing = existing {
      if !existing.isRunning {
        do {
          try existing.start()
          lock.lock()
          engineError = nil
          lock.unlock()
        } catch {
          lock.lock()
          engineError = error.localizedDescription
          lock.unlock()
        }
      }
      return
    }

    let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: BloodAudioBridge.sampleRate,
      channels: 2,
      interleaved: false
    )
    guard let format = format else {
      lock.lock()
      engineError = "no float32 format"
      lock.unlock()
      return
    }
    let node = AVAudioSourceNode(format: format) { [weak self] isSilence, _, frameCount, outputData in
      guard let self = self else { return noErr }
      return self.render(isSilence: isSilence, frameCount: frameCount, outputData: outputData)
    }
    let newEngine = AVAudioEngine()
    newEngine.attach(node)
    newEngine.connect(node, to: newEngine.mainMixerNode, format: format)
    newEngine.prepare()
    do {
      try newEngine.start()
      lock.lock()
      self.engine = newEngine
      self.sourceNode = node
      self.engineError = nil
      lock.unlock()
    } catch {
      lock.lock()
      self.engineError = error.localizedDescription
      lock.unlock()
    }
  }

  /// Real-time render callback (audio thread). Streams a quiet stereo 440 Hz
  /// sine scaled by the lock-guarded gain while playing in synthetic fallback
  /// mode, and silence when paused or when `AVPlayer` owns playback.
  private func render(
    isSilence: UnsafeMutablePointer<ObjCBool>,
    frameCount: AVAudioFrameCount,
    outputData: UnsafeMutablePointer<AudioBufferList>
  ) -> OSStatus {
    let buffers = UnsafeMutableAudioBufferListPointer(outputData)
    let frames = Int(frameCount)
    lock.lock()
    let running = playing && !useMediaPlayer
    let currentGain = gain
    var localPhase = phase
    lock.unlock()

    if !running {
      for buffer in buffers {
        if let data = buffer.mData {
          memset(data, 0, Int(buffer.mDataByteSize))
        }
      }
      isSilence.pointee = true
      return noErr
    }

    let amplitude = Float(BloodAudioBridge.sineAmplitude) * currentGain
    let step = 2.0 * Double.pi * BloodAudioBridge.sineFrequency / BloodAudioBridge.sampleRate
    for frame in 0..<frames {
      let sample = Float(sin(localPhase)) * amplitude
      localPhase += step
      if localPhase > 2.0 * Double.pi { localPhase -= 2.0 * Double.pi }
      for buffer in buffers {
        buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
      }
    }

    lock.lock()
    phase = localPhase
    framesWritten += Int64(frames)
    let elapsedMs = seekBaseMs + (framesWritten - seekBaseFrames) * 1000 / Int64(BloodAudioBridge.sampleRate)
    positionMs = durationMs > 0 ? min(elapsedMs, durationMs) : elapsedMs
    lock.unlock()
    isSilence.pointee = false
    return noErr
  }

  // MARK: - Now Playing & Remote Command Center

  private func updateNowPlaying() {
    syncMediaMetrics()
    lock.lock()
    let currentTitle = title
    let currentArtist = artist
    let currentDuration = durationMs
    let currentPosition = positionMs
    let currentPlaying = playing
    let active = sessionActive
    lock.unlock()

    guard active else { return }
    let center = MPNowPlayingInfoCenter.default()
    var info = center.nowPlayingInfo ?? [String: Any]()
    info[MPMediaItemPropertyTitle] = currentTitle
    info[MPMediaItemPropertyArtist] = currentArtist
    info[MPMediaItemPropertyPlaybackDuration] = Double(currentDuration) / 1000.0
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = Double(currentPosition) / 1000.0
    info[MPNowPlayingInfoPropertyPlaybackRate] = currentPlaying ? 1.0 : 0.0
    NowPlayingArtwork.apply(nowPlayingArtwork, to: &info)
    center.nowPlayingInfo = info
    center.playbackState = currentPlaying ? .playing : .paused
  }

  private func clearNowPlaying() {
    nowPlayingArtwork = nil
    let center = MPNowPlayingInfoCenter.default()
    center.nowPlayingInfo = nil
    center.playbackState = .stopped
  }

  private func installRemoteCommands() {
    guard remoteCommandTargets.isEmpty else { return }
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    let playTarget = center.playCommand.addTarget { [weak self] _ in
      self?.doPlayInternal()
      self?.sendEvent(["action": "play"])
      return .success
    }
    remoteCommandTargets.append((center.playCommand, playTarget))

    center.pauseCommand.isEnabled = true
    let pauseTarget = center.pauseCommand.addTarget { [weak self] _ in
      self?.doPauseInternal()
      self?.sendEvent(["action": "pause"])
      return .success
    }
    remoteCommandTargets.append((center.pauseCommand, pauseTarget))

    center.togglePlayPauseCommand.isEnabled = true
    let toggleTarget = center.togglePlayPauseCommand.addTarget { [weak self] _ in
      guard let self = self else { return .commandFailed }
      self.lock.lock()
      let isPlaying = self.playing
      self.lock.unlock()
      if isPlaying {
        self.doPauseInternal()
        self.sendEvent(["action": "pause"])
      } else {
        self.doPlayInternal()
        self.sendEvent(["action": "play"])
      }
      return .success
    }
    remoteCommandTargets.append((center.togglePlayPauseCommand, toggleTarget))

    center.changePlaybackPositionCommand.isEnabled = true
    let seekTarget = center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      let pos = Int64(positionEvent.positionTime * 1000.0)
      let clamped = self?.doSeekInternal(pos) ?? pos
      self?.sendEvent(["action": "seek", "positionMs": clamped])
      return .success
    }
    remoteCommandTargets.append((center.changePlaybackPositionCommand, seekTarget))

    center.nextTrackCommand.isEnabled = true
    let nextTarget = center.nextTrackCommand.addTarget { [weak self] _ in
      self?.sendEvent(["action": "skip_next"])
      return .success
    }
    remoteCommandTargets.append((center.nextTrackCommand, nextTarget))

    center.previousTrackCommand.isEnabled = true
    let previousTarget = center.previousTrackCommand.addTarget { [weak self] _ in
      self?.sendEvent(["action": "skip_previous"])
      return .success
    }
    remoteCommandTargets.append((center.previousTrackCommand, previousTarget))
  }

  // MARK: - Status & events

  /// Status contract: `playbackState` 3 playing / 2 paused / 1 stopped;
  /// `playState` 3 playing / 2 paused / 1 stopped (no active backend).
  private func statusMap() -> [String: Any] {
    let hasMediaPlayer = avPlayer != nil
    let nowPlayingTitle =
      MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String ?? ""

    lock.lock()
    let hasBackend = hasMediaPlayer || engine != nil
    let playbackState = playing ? 3 : (sessionActive ? 2 : 1)
    let playState = playing ? 3 : (hasBackend ? 2 : 1)
    var map: [String: Any] = [
      "playing": playing,
      "sessionActive": sessionActive,
      "playbackState": playbackState,
      "playState": playState,
      "framesWritten": framesWritten,
      "positionMs": positionMs,
      "durationMs": durationMs,
      "gain": Double(gain),
      "title": title,
      "artist": artist,
      "nowPlayingTitle": nowPlayingTitle,
      "mode": useMediaPlayer ? "media" : "tone",
    ]
    if let engineError = engineError {
      map["engineError"] = engineError
    }
    lock.unlock()
    return map
  }

  private func sendEvent(_ event: [String: Any]) {
    lock.lock()
    let sink = eventSink
    lock.unlock()
    guard let sink = sink else { return }
    DispatchQueue.main.async {
      sink(event)
    }
  }

  // MARK: - Lifecycle

  func release() {
    lock.lock()
    if released {
      lock.unlock()
      return
    }
    released = true
    playing = false
    sessionActive = false
    useMediaPlayer = false
    let activeEngine = engine
    engine = nil
    sourceNode = nil
    eventSink = nil
    lock.unlock()

    methodChannel.setMethodCallHandler(nil)
    eventChannel.setStreamHandler(nil)
    if let observer = playerEndObserver {
      NotificationCenter.default.removeObserver(observer)
      playerEndObserver = nil
    }
    avPlayer?.pause()
    avPlayer?.replaceCurrentItem(with: nil)
    avPlayer = nil
    currentMediaURL = nil

    activeEngine?.stop()
    clearNowPlaying()

    for (command, target) in remoteCommandTargets {
      command.removeTarget(target)
      command.isEnabled = false
    }
    remoteCommandTargets.removeAll()
  }
}
