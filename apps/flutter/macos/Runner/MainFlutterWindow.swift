import AVFoundation
import Cocoa
import CommonCrypto
import CoreMedia
import CryptoKit
import FlutterMacOS
import ImageIO
import MediaPlayer
import UniformTypeIdentifiers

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

/// App-private support directory shared with the Dart Blood host
/// (`_resolveSupportDirectory` in `lib/blood/blood_host.dart`): the
/// `VEHICOULE_BLOOD_DATA_DIR` override when set and non-empty, otherwise
/// `$HOME/Library/Application Support/org.vehicoule.vehicoule`.
enum BloodSupportDirectory {
  static let defaultRelativePath = "Library/Application Support/org.vehicoule.vehicoule"

  static func resolve(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> URL? {
    if let override = environment["VEHICOULE_BLOOD_DATA_DIR"], !override.isEmpty {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    guard let home = environment["HOME"], !home.isEmpty else { return nil }
    return URL(fileURLWithPath: home, isDirectory: true)
      .appendingPathComponent(defaultRelativePath, isDirectory: true)
  }
}

/// App-private offline layout consumed by the Dart `OfflineStore`:
/// `supportDir/offline-v1/incoming/<UUID>.part` for import staging and
/// `supportDir/offline-v1/files/<id>.bin` for verified publications.
enum BloodOfflineLayout {
  static let rootName = "offline-v1"
  static let incomingName = "incoming"
  static let filesName = "files"
  static let downloadsName = "downloads"
  static let foldersName = "folders"

  static func root(in supportDir: URL) -> URL {
    supportDir.appendingPathComponent(rootName, isDirectory: true)
  }

  static func incoming(in supportDir: URL) -> URL {
    root(in: supportDir).appendingPathComponent(incomingName, isDirectory: true)
  }

  static func files(in supportDir: URL) -> URL {
    root(in: supportDir).appendingPathComponent(filesName, isDirectory: true)
  }

  static func downloads(in supportDir: URL) -> URL {
    root(in: supportDir).appendingPathComponent(downloadsName, isDirectory: true)
  }

  /// App-private folder-grant storage: `folders/<folderId>.bookmark` security
  /// scopes plus the `folders/grants.json` backup metadata map. Native-only:
  /// no path, URI, URL or bookmark byte ever crosses to Dart.
  static func folders(in supportDir: URL) -> URL {
    root(in: supportDir).appendingPathComponent(foldersName, isDirectory: true)
  }
}

/// Strict resolver for verified local playback files. A `localFileId` is a
/// canonical u64 decimal string identifying `files/<id>.bin`; only regular
/// files owned by the current user directly under that root resolve, so
/// traversal, symlinks, directories and missing files are all rejected.
enum BloodLocalFileResolver {
  /// Parses a canonical u64 decimal string: ASCII digits only, no sign, no
  /// leading zeros and no overflow (the `String(value) == raw` round-trip
  /// rejects every non-canonical spelling).
  static func parseCanonicalID(_ raw: String) -> UInt64? {
    guard let value = UInt64(raw), String(value) == raw else { return nil }
    return value
  }

  static func resolve(id raw: String, supportDir: URL) -> URL? {
    guard let id = parseCanonicalID(raw) else { return nil }
    let filesRoot = BloodOfflineLayout.files(in: supportDir).standardizedFileURL
    let candidate = filesRoot.appendingPathComponent("\(id).bin", isDirectory: false)
    guard candidate.deletingLastPathComponent().standardizedFileURL.path == filesRoot.path else {
      return nil
    }
    var info = stat()
    guard lstat(candidate.path, &info) == 0 else { return nil }
    // lstat never follows symlinks: a link, directory or any other
    // non-regular node fails the type check, and the file must be owned by
    // the current user.
    guard Int(info.st_mode) & Int(S_IFMT) == Int(S_IFREG) else { return nil }
    guard info.st_uid == getuid() else { return nil }
    return candidate
  }
}

/// User-selected single audio import for the Blood host. Validates the picked
/// file with AVFoundation (at least one audio track, positive finite
/// duration), copies it in bounded chunks into the app-private staging area
/// and computes the SHA-256 digest incrementally with the platform
/// CommonCrypto implementation. The returned map never contains external
/// paths or URLs: only the staging basename, metadata and measurements.
enum BloodLocalAudioImport {
  static let maxBytes: Int64 = 256 * 1024 * 1024
  static let chunkBytes = 1024 * 1024

  enum ImportError: Error {
    case invalidAudio(String)
    case failed(String)
    /// Cooperative cancellation requested through `isCancelled` (folder
    /// scans); the staging file is deleted before this is returned.
    case cancelled
  }

  /// Imports one user-selected audio file into
  /// `supportDir/offline-v1/incoming/<UUID>.part`. Runs off the main thread;
  /// the caller holds any security-scoped access for the source URL for the
  /// whole call.
  ///
  /// `maxBytes` overrides the 256 MiB cap (folder scans pass their unified
  /// per-file bound). `stagingFileName` lets a caller choose the staging
  /// basename (folder scans register the in-flight `.part` for cancellation
  /// harvesting); it must be a plain `<name>.part` basename. `isCancelled` is
  /// polled before staging starts and between copy chunks; when it returns
  /// true the staging file is deleted and `.cancelled` is returned.
  static func importAudio(
    sourceURL: URL,
    supportDir: URL,
    maxBytes: Int64? = nil,
    stagingFileName: String? = nil,
    isCancelled: (() -> Bool)? = nil
  ) async -> Result<[String: Any], ImportError> {
    let byteCap = maxBytes ?? Self.maxBytes
    if isCancelled?() == true {
      return .failure(.cancelled)
    }
    // Reject non-regular or out-of-bounds sources before touching
    // AVFoundation. lstat refuses symlinks and directories.
    var info = stat()
    guard lstat(sourceURL.path, &info) == 0 else {
      return .failure(.invalidAudio("source is not readable"))
    }
    guard Int(info.st_mode) & Int(S_IFMT) == Int(S_IFREG) else {
      return .failure(.invalidAudio("source is not a regular file"))
    }
    let sourceSize = Int64(info.st_size)
    guard sourceSize > 0, sourceSize <= byteCap else {
      return .failure(.invalidAudio("source size out of bounds"))
    }

    // AVFoundation validation: at least one audio track and a positive,
    // finite duration. Undecodable containers fail as invalid audio.
    let asset = AVURLAsset(url: sourceURL, options: nil)
    let duration: CMTime
    let metadata: [AVMetadataItem]
    let audioTracks: [AVAssetTrack]
    do {
      duration = try await asset.load(.duration)
      metadata = try await asset.load(.commonMetadata)
      audioTracks = try await asset.loadTracks(withMediaType: .audio)
    } catch {
      return .failure(.invalidAudio("source is not a decodable audio asset"))
    }
    guard !audioTracks.isEmpty else {
      return .failure(.invalidAudio("no audio track"))
    }
    guard duration.isValid, duration.isNumeric else {
      return .failure(.invalidAudio("invalid duration"))
    }
    let seconds = CMTimeGetSeconds(duration)
    guard seconds.isFinite, seconds > 0 else {
      return .failure(.invalidAudio("invalid duration"))
    }
    let durationMs = Int64(seconds * 1000)
    guard durationMs > 0 else {
      return .failure(.invalidAudio("invalid duration"))
    }

    func metadataString(_ key: AVMetadataKey) -> String? {
      guard let value = metadata.first(where: { $0.commonKey == key })?.stringValue,
            !value.isEmpty else {
        return nil
      }
      return value
    }
    // The title falls back to the source basename; artist and album default
    // to empty strings when the container carries no such metadata.
    let title = metadataString(.commonKeyTitle) ?? sourceURL.lastPathComponent
    let artist = metadataString(.commonKeyArtist) ?? ""
    let album = metadataString(.commonKeyAlbumName) ?? ""

    // Bounded chunked copy into the app-private staging area with an
    // incremental platform digest.
    let incomingDir = BloodOfflineLayout.incoming(in: supportDir)
    do {
      try FileManager.default.createDirectory(at: incomingDir, withIntermediateDirectories: true)
    } catch {
      return .failure(.failed("cannot create the staging directory"))
    }
    let fileName: String
    if let requested = stagingFileName {
      // Caller-chosen basenames must stay plain `<name>.part` files directly
      // under the incoming directory: no separators, no dot-files, bounded.
      guard !requested.isEmpty, requested.utf8.count <= 255,
            requested.hasSuffix(".part"), !requested.hasPrefix("."),
            requested == (requested as NSString).lastPathComponent
      else {
        return .failure(.failed("invalid staging file name"))
      }
      fileName = requested
    } else {
      fileName = UUID().uuidString.lowercased() + ".part"
    }
    let stagingURL = incomingDir.appendingPathComponent(fileName, isDirectory: false)

    if isCancelled?() == true {
      return .failure(.cancelled)
    }

    var context = CC_SHA256_CTX()
    guard CC_SHA256_Init(&context) == 1 else {
      return .failure(.failed("digest initialization failed"))
    }

    let input: FileHandle
    let output: FileHandle
    do {
      input = try FileHandle(forReadingFrom: sourceURL)
      guard FileManager.default.createFile(atPath: stagingURL.path, contents: nil) else {
        return .failure(.failed("cannot create the staging file"))
      }
      output = try FileHandle(forWritingTo: stagingURL)
    } catch {
      return .failure(.failed("cannot open the import files"))
    }
    defer {
      try? input.close()
      try? output.close()
    }

    var total: Int64 = 0
    while true {
      if isCancelled?() == true {
        try? FileManager.default.removeItem(at: stagingURL)
        return .failure(.cancelled)
      }
      let chunk: Data
      do {
        chunk = try input.read(upToCount: chunkBytes) ?? Data()
      } catch {
        try? FileManager.default.removeItem(at: stagingURL)
        return .failure(.failed("source read failed"))
      }
      if chunk.isEmpty { break }
      do {
        try output.write(contentsOf: chunk)
      } catch {
        try? FileManager.default.removeItem(at: stagingURL)
        return .failure(.failed("staging write failed"))
      }
      _ = chunk.withUnsafeBytes { bytes in
        CC_SHA256_Update(&context, bytes.baseAddress, CC_LONG(chunk.count))
      }
      total += Int64(chunk.count)
      if total > byteCap {
        // The source grew past the cap while copying.
        try? FileManager.default.removeItem(at: stagingURL)
        return .failure(.invalidAudio("source exceeds the 256 MiB cap"))
      }
    }
    do {
      try output.synchronize()
    } catch {
      try? FileManager.default.removeItem(at: stagingURL)
      return .failure(.failed("staging flush failed"))
    }

    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    CC_SHA256_Final(&digest, &context)
    let sha256 = digest.map { String(format: "%02x", $0) }.joined()

    return .success([
      "fileName": fileName,
      "title": title,
      "artist": artist,
      "album": album,
      "durationMs": NSNumber(value: durationMs),
      "size": NSNumber(value: total),
      "sha256": sha256,
    ])
  }
}

// MARK: - Provider downloads (M6 native adapter)

/// Resolved provider stream as returned by the native-only
/// `vcp_resolve_playback_url` C ABI. The URL and headers are consumed
/// exclusively inside this process: they never cross to Dart, Blood, or any
/// reply/event map, and they are never logged.
struct BloodResolvedStream {
  let url: String
  let mime: String
  let expiresAtMs: UInt64?
  let headers: [String: String]
}

enum BloodDownloadResolveError: Error {
  case invalidArguments(String)
  case unavailable(String)
  case failed(Int64)
  case invalidPayload(String)
}

/// Injectable seam for stream resolution. Production uses
/// `BloodVCPDownloadResolver` (dlopen/dlsym on `libvehicoule_providers`);
/// tests inject scripted fakes against loopback HTTP servers.
protocol BloodDownloadResolving: AnyObject {
  func resolvePlaybackURL(
    handle: UInt64,
    pluginId: String,
    providerId: String
  ) -> Result<BloodResolvedStream, BloodDownloadResolveError>
}

/// Production resolver: locates `libvehicoule_providers.dylib` (explicit path,
/// `VEHICOULE_PROVIDERS_LIBRARY` / `VEHICOULE_BLOOD_SDK_DIR` overrides, app
/// bundle `Contents/Frameworks`, development checkouts — mirroring the Dart
/// host `_resolveNativeLibraryPath` candidate order) and calls
/// `vcp_resolve_playback_url` with the buffer-probe calling pattern shared
/// with the Android JNA bridge: a negative return is a `VCP_ERR_*` code, a
/// non-negative return is the required payload length (retry with a larger
/// buffer when it exceeds the capacity passed in).
final class BloodVCPDownloadResolver: BloodDownloadResolving {
  typealias ResolveFn = @convention(c) (
    UInt64,
    UnsafePointer<UInt8>?, Int,
    UnsafePointer<UInt8>?, Int,
    UnsafeMutablePointer<UInt8>?, Int
  ) -> Int64

  static let initialCapacity = 8192
  static let maxCapacity = 262_144

  private let explicitLibraryPath: String?
  private let searchFallbackPaths: Bool
  private let environment: [String: String]
  private let loadLock = NSLock()
  private var libraryHandle: UnsafeMutableRawPointer?
  private var resolveFn: ResolveFn?
  private var loadAttempted = false

  init(
    libraryPath: String? = nil,
    searchFallbackPaths: Bool = true,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) {
    self.explicitLibraryPath = libraryPath
    self.searchFallbackPaths = searchFallbackPaths
    self.environment = environment
  }

  func resolvePlaybackURL(
    handle: UInt64,
    pluginId: String,
    providerId: String
  ) -> Result<BloodResolvedStream, BloodDownloadResolveError> {
    guard handle != 0 else {
      return .failure(.invalidArguments("provider handle must be non-zero"))
    }
    guard !pluginId.isEmpty, pluginId.utf8.count <= 256 else {
      return .failure(.invalidArguments("pluginId out of bounds"))
    }
    guard !providerId.isEmpty, providerId.utf8.count <= 256 else {
      return .failure(.invalidArguments("providerId out of bounds"))
    }
    guard let fn = loadedResolveFn() else {
      return .failure(.unavailable("libvehicoule_providers.dylib unavailable"))
    }
    let pluginBytes = Array(pluginId.utf8)
    let providerBytes = Array(providerId.utf8)
    var capacity = BloodVCPDownloadResolver.initialCapacity
    while capacity <= BloodVCPDownloadResolver.maxCapacity {
      let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
      defer { buffer.deallocate() }
      let written = pluginBytes.withUnsafeBufferPointer { pluginBuffer in
        providerBytes.withUnsafeBufferPointer { providerBuffer in
          fn(
            handle,
            pluginBuffer.baseAddress, pluginBuffer.count,
            providerBuffer.baseAddress, providerBuffer.count,
            buffer, capacity
          )
        }
      }
      if written < 0 { return .failure(.failed(written)) }
      if written == 0 { return .failure(.invalidPayload("empty resolve payload")) }
      if written <= capacity {
        return Self.parseResolvePayload(Data(bytes: buffer, count: Int(written)))
      }
      capacity = Int(written)
    }
    return .failure(.invalidPayload("resolve payload exceeded max capacity"))
  }

  /// Parses the JSON payload written by `vcp_resolve_playback_url`:
  /// `{url, mime, bitrate_kbps?, expires_at?, headers}` where `expires_at` is
  /// epoch milliseconds. Missing `url`/`mime` or malformed JSON is an invalid
  /// payload. Expiry and scheme validation happen in the adapter, which owns
  /// the clock and the loopback test policy.
  static func parseResolvePayload(
    _ data: Data
  ) -> Result<BloodResolvedStream, BloodDownloadResolveError> {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return .failure(.invalidPayload("resolve payload is not a JSON object"))
    }
    guard let url = object["url"] as? String, !url.isEmpty else {
      return .failure(.invalidPayload("resolve payload missing url"))
    }
    guard let mime = object["mime"] as? String, !mime.isEmpty else {
      return .failure(.invalidPayload("resolve payload missing mime"))
    }
    var expiresAtMs: UInt64?
    if let rawExpiry = object["expires_at"] as? NSNumber, rawExpiry.int64Value > 0 {
      expiresAtMs = UInt64(rawExpiry.int64Value)
    }
    var headers: [String: String] = [:]
    if let rawHeaders = object["headers"] as? [String: Any] {
      for (key, value) in rawHeaders {
        if let stringValue = value as? String, !key.isEmpty, !stringValue.isEmpty {
          headers[key] = stringValue
        }
      }
    }
    return .success(
      BloodResolvedStream(url: url, mime: mime, expiresAtMs: expiresAtMs, headers: headers)
    )
  }

  private func loadedResolveFn() -> ResolveFn? {
    loadLock.lock()
    defer { loadLock.unlock() }
    if let fn = resolveFn { return fn }
    if loadAttempted { return nil }
    loadAttempted = true
    guard
      let path = Self.locateLibrary(
        explicitPath: explicitLibraryPath,
        searchFallbackPaths: searchFallbackPaths,
        environment: environment
      )
    else { return nil }
    guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { return nil }
    guard let symbol = dlsym(handle, "vcp_resolve_playback_url") else {
      dlclose(handle)
      return nil
    }
    libraryHandle = handle
    let fn = unsafeBitCast(symbol, to: ResolveFn.self)
    resolveFn = fn
    return fn
  }

  /// Candidate order mirrors the Dart host: explicit path, environment
  /// overrides, app bundle Frameworks, then development checkouts.
  static func locateLibrary(
    explicitPath: String?,
    searchFallbackPaths: Bool = true,
    environment: [String: String]
  ) -> String? {
    var candidates: [String] = []
    if let explicitPath = explicitPath, !explicitPath.isEmpty {
      candidates.append(explicitPath)
    }
    guard searchFallbackPaths else {
      return candidates.first(where: { FileManager.default.fileExists(atPath: $0) })
    }
    if let override = environment["VEHICOULE_PROVIDERS_LIBRARY"], !override.isEmpty {
      candidates.append(override)
    }
    let fileName = "libvehicoule_providers.dylib"
    if let executable = Bundle.main.executableURL {
      let exeDir = executable.deletingLastPathComponent()
      candidates.append(
        exeDir.deletingLastPathComponent().appendingPathComponent("Frameworks/\(fileName)").path
      )
      candidates.append(exeDir.appendingPathComponent(fileName).path)
    }
    if let sdkDir = environment["VEHICOULE_BLOOD_SDK_DIR"], !sdkDir.isEmpty {
      candidates.append("\(sdkDir)/macos/\(fileName)")
      candidates.append("\(sdkDir)/\(fileName)")
    }
    let cwd = FileManager.default.currentDirectoryPath
    candidates.append("\(cwd)/../../../vehicoule-blood/sdk/dist/macos/\(fileName)")
    candidates.append("\(cwd)/../../vehicoule-blood/sdk/dist/macos/\(fileName)")
    candidates.append("\(cwd)/../vehicoule-blood/sdk/dist/macos/\(fileName)")
    for candidate in candidates {
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
         !isDirectory.boolValue {
        return candidate
      }
    }
    return nil
  }
}

/// Tunables for the download adapter. Production defaults follow the design
/// (256 MiB per file, 2 GiB quota across `offline-v1`, 15 s connect/read
/// bound, 1 h whole-transfer bound, progress throttle 500 ms / 1 MiB, 3
/// concurrent transfers, Retry-After bounded to 60 s). Tests override caps,
/// timeouts and the clock, can allow plain HTTP on loopback only, and can
/// observe pause/cancel flag requests.
struct BloodDownloadConfiguration {
  let supportDir: URL
  let resolver: BloodDownloadResolving
  let eventHandler: ([String: Any]) -> Void
  var maxFileBytes: Int64 = 256 * 1024 * 1024
  var quotaBytes: Int64 = 2 * 1024 * 1024 * 1024
  var requestTimeout: TimeInterval = 15
  var resourceTimeout: TimeInterval = 3600
  var progressThrottleInterval: TimeInterval = 0.5
  var progressThrottleBytes: Int64 = 1024 * 1024
  var maxConcurrentTransfers = 3
  var maxRetryAfterMs: UInt64 = 60_000
  var allowLoopbackHTTP = false
  /// Test seam: invoked with the staging file URL after fsync and before the
  /// re-read/re-hash verification, so tests can tamper with staged bytes or
  /// block during verification while triggering cancel/pause.
  var prePublishHook: ((URL) -> Void)?
  /// Test seam: invoked after a pause/cancel request is recorded on a job's
  /// transfer flags, so tests can deterministically confirm the request
  /// landed while the worker is blocked in `prePublishHook`.
  var transferFlagsObserver: (() -> Void)?
  var now: () -> Date = { Date() }
}

/// Channel error codes: `invalid_args`, `unsupported_stream`,
/// `resolve_failed`, `quota_exceeded`, `failed`.
enum BloodDownloadError: Error {
  case invalidArgs(String)
  case unsupportedStream(String)
  case resolveFailed(String)
  case quotaExceeded(String)
  case failed(String)

  var code: String {
    switch self {
    case .invalidArgs: return "invalid_args"
    case .unsupportedStream: return "unsupported_stream"
    case .resolveFailed: return "resolve_failed"
    case .quotaExceeded: return "quota_exceeded"
    case .failed: return "failed"
    }
  }

  var message: String {
    switch self {
    case .invalidArgs(let message), .unsupportedStream(let message),
         .resolveFailed(let message), .quotaExceeded(let message),
         .failed(let message):
      return message
    }
  }
}

/// Minimal sidecar metadata under `offline-v1/downloads/<jobId>.json` for
/// cold-start reconciliation. Carries catalogue identities and host
/// measurements only: no credentials, no URLs, no headers. Writes are atomic
/// (temporary file + fsync + rename over the destination).
enum BloodDownloadSidecar {
  struct Metadata: Codable {
    var jobId: String
    var sourceId: String
    var pluginId: String
    var providerId: String
    var state: String
    var bytes: Int64
    var totalBytes: Int64?
    var sha256: String?
  }

  static let allowedStates: Set<String> = ["downloading", "paused", "failed", "published"]

  static func partURL(jobId: String, in downloadsDir: URL) -> URL {
    downloadsDir.appendingPathComponent("\(jobId).part", isDirectory: false)
  }

  static func sidecarURL(jobId: String, in downloadsDir: URL) -> URL {
    downloadsDir.appendingPathComponent("\(jobId).json", isDirectory: false)
  }

  static func read(jobId: String, in downloadsDir: URL) -> Metadata? {
    let url = sidecarURL(jobId: jobId, in: downloadsDir)
    guard let data = try? Data(contentsOf: url) else { return nil }
    guard let metadata = try? JSONDecoder().decode(Metadata.self, from: data) else { return nil }
    // Strict validation: canonical identities, known state, sane measurements.
    guard BloodLocalFileResolver.parseCanonicalID(metadata.jobId) != nil,
          metadata.jobId == jobId,
          BloodLocalFileResolver.parseCanonicalID(metadata.sourceId) != nil,
          allowedStates.contains(metadata.state),
          metadata.bytes >= 0
    else { return nil }
    return metadata
  }

  static func write(_ metadata: Metadata, in downloadsDir: URL) throws {
    try FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
    let destination = sidecarURL(jobId: metadata.jobId, in: downloadsDir)
    let temporary = downloadsDir.appendingPathComponent(
      ".\(metadata.jobId).\(UUID().uuidString).tmp", isDirectory: false
    )
    let data = try JSONEncoder().encode(metadata)
    guard FileManager.default.createFile(atPath: temporary.path, contents: data) else {
      throw BloodDownloadError.failed("cannot create the sidecar temporary file")
    }
    do {
      let handle = try FileHandle(forWritingTo: temporary)
      try handle.synchronize()
      try handle.close()
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw BloodDownloadError.failed("cannot flush the sidecar temporary file")
    }
    // rename(2) atomically replaces the destination on the same volume.
    if rename(temporary.path, destination.path) != 0 {
      try? FileManager.default.removeItem(at: temporary)
      throw BloodDownloadError.failed("cannot commit the sidecar file")
    }
    BloodDownloadStorage.fsyncDirectory(downloadsDir)
  }

  static func delete(jobId: String, in downloadsDir: URL) {
    try? FileManager.default.removeItem(at: sidecarURL(jobId: jobId, in: downloadsDir))
  }
}

/// Filesystem measurement helpers for the download adapter. All inspection is
/// lstat-based: symlinks and non-regular nodes are never followed, counted,
/// hashed or deleted through.
enum BloodDownloadStorage {
  /// Sums the sizes of regular files under the offline root (bounded depth and
  /// entry count, early exit past `cap`). Symlinked directories are not
  /// descended into.
  static func offlineUsage(root: URL, cap: Int64) -> Int64 {
    var total: Int64 = 0
    var stack: [(URL, Int)] = [(root, 0)]
    var visited = 0
    while let (directory, depth) = stack.popLast() {
      guard depth <= 4, visited < 100_000 else { continue }
      guard
        let entries = try? FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil
        )
      else { continue }
      for entry in entries {
        visited += 1
        var info = stat()
        guard lstat(entry.path, &info) == 0 else { continue }
        let mode = Int(info.st_mode) & Int(S_IFMT)
        if mode == Int(S_IFREG) {
          total += Int64(info.st_size)
          if total > cap { return total }
        } else if mode == Int(S_IFDIR) {
          stack.append((entry, depth + 1))
        }
      }
    }
    return total
  }

  /// Re-hashes a file in bounded chunks, returning its size and a hasher
  /// seeded with the full content (so a resumed transfer can continue the
  /// incremental digest).
  static func hashFile(
    _ url: URL, chunkBytes: Int = 1024 * 1024
  ) throws -> (size: Int64, hasher: SHA256) {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    var total: Int64 = 0
    while true {
      let chunk = try handle.read(upToCount: chunkBytes) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
      total += Int64(chunk.count)
    }
    return (total, hasher)
  }

  static func hexDigest(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }

  /// Size of a regular file, or nil for missing nodes, symlinks and other
  /// non-regular types.
  static func fileSize(_ url: URL) -> Int64? {
    var info = stat()
    guard lstat(url.path, &info) == 0,
          Int(info.st_mode) & Int(S_IFMT) == Int(S_IFREG)
    else { return nil }
    return Int64(info.st_size)
  }

  static func fsyncDirectory(_ url: URL) {
    let fd = open(url.path, O_RDONLY)
    if fd >= 0 {
      fsync(fd)
      close(fd)
    }
  }
}

/// RENAME_EXCL for `renamex_np`: fail the publication when the target exists
/// so a concurrent publisher keeps its file.
private let bloodRenameExcl: UInt32 = 0x00000004

// MARK: - Download transfer worker

/// Cancellation flags shared between the adapter (pause/cancel callers) and
/// the transfer worker plus its URLSession delegate.
final class BloodDownloadTransferFlags {
  private let lock = NSLock()
  private var pause = false
  private var cancel = false
  private let onRequest: (() -> Void)?

  init(onRequest: (() -> Void)? = nil) {
    self.onRequest = onRequest
  }

  func requestPause() {
    lock.lock()
    pause = true
    lock.unlock()
    onRequest?()
  }

  func requestCancel() {
    lock.lock()
    cancel = true
    lock.unlock()
    onRequest?()
  }

  var pauseRequested: Bool { lock.lock(); defer { lock.unlock() }; return pause }
  var cancelRequested: Bool { lock.lock(); defer { lock.unlock() }; return cancel }
}

/// Progress throttle: emit at most one progress event per `interval` seconds
/// or per `byteDelta` bytes, whichever comes first. Terminal events bypass
/// the throttle entirely.
private final class BloodDownloadProgressThrottle {
  private let lock = NSLock()
  private var lastEmitTime: Date
  private var lastEmitBytes: Int64
  private let interval: TimeInterval
  private let byteDelta: Int64

  init(interval: TimeInterval, byteDelta: Int64, now: Date) {
    self.interval = interval
    self.byteDelta = byteDelta
    lastEmitTime = now
    lastEmitBytes = 0
  }

  func shouldEmit(bytes: Int64, now: Date) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if now.timeIntervalSince(lastEmitTime) >= interval || bytes - lastEmitBytes >= byteDelta {
      lastEmitTime = now
      lastEmitBytes = bytes
      return true
    }
    return false
  }
}

/// One HTTP request of a download transfer. Delegate callbacks arrive on a
/// serial delegate queue while the owning worker thread blocks in `wait()`
/// until `didCompleteWithError` signals completion, so the result state is
/// only mutated on the delegate queue (cancellation flags excepted).
///
/// Response handling contract:
/// - `206` is accepted only when the `Content-Range` start equals the partial
///   size; otherwise the delegate records `rangeMismatch` and cancels.
/// - `200` while a partial exists means the Range header was ignored: the
///   staging file is truncated and the digest restarted inside this same
///   response, which carries the full object from byte zero.
/// - Error statuses (403/429/416/other) are recorded and the body is not
///   consumed; the worker decides retry/pause/fail from the recorded status.
private final class BloodDownloadRequestDelegate: NSObject, URLSessionDataDelegate {
  struct Result {
    var statusCode = 0
    var contentLength: Int64?
    var contentRangeStart: Int64?
    var contentRangeTotal: Int64?
    var retryAfterMs: UInt64?
    var responseBytes: Int64 = 0
    var fileBytes: Int64 = 0
    var transportError: Error?
    var userCancelled = false
    var capExceeded = false
    var quotaExceeded = false
    var rangeMismatch = false
    var rangeIgnoredRestart = false
    var responseSeen = false
    var hasher: SHA256
  }

  private let lock = NSLock()
  private var result: Result
  private let fileHandle: FileHandle
  private let partialBytes: Int64
  private let configuration: BloodDownloadConfiguration
  private let flags: BloodDownloadTransferFlags
  private let throttle: BloodDownloadProgressThrottle
  private let usageBase: Int64
  private let emitProgress: (Int64, Int64?) -> Void
  private let done = DispatchSemaphore(value: 0)

  init(
    fileHandle: FileHandle,
    partialBytes: Int64,
    hasher: SHA256,
    usageBase: Int64,
    configuration: BloodDownloadConfiguration,
    flags: BloodDownloadTransferFlags,
    throttle: BloodDownloadProgressThrottle,
    emitProgress: @escaping (Int64, Int64?) -> Void
  ) {
    self.fileHandle = fileHandle
    self.partialBytes = partialBytes
    self.usageBase = usageBase
    self.configuration = configuration
    self.flags = flags
    self.throttle = throttle
    self.emitProgress = emitProgress
    result = Result(hasher: hasher)
    super.init()
  }

  func wait() { done.wait() }

  func snapshot() -> Result {
    lock.lock()
    defer { lock.unlock() }
    return result
  }

  // MARK: URLSessionDataDelegate

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    lock.lock()
    result.responseSeen = true
    guard let http = response as? HTTPURLResponse else {
      result.transportError = BloodDownloadError.failed("non-HTTP response")
      lock.unlock()
      completionHandler(.cancel)
      return
    }
    result.statusCode = http.statusCode
    if http.expectedContentLength > 0 {
      result.contentLength = http.expectedContentLength
    }
    result.retryAfterMs = Self.parseRetryAfter(
      http.value(forHTTPHeaderField: "Retry-After"), configuration: configuration
    )
    let status = http.statusCode
    if status == 206 {
      if let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
         let parsed = Self.parseContentRange(contentRange) {
        result.contentRangeStart = parsed.start
        result.contentRangeTotal = parsed.total
        if parsed.start == partialBytes {
          lock.unlock()
          completionHandler(.allow)
        } else {
          result.rangeMismatch = true
          lock.unlock()
          completionHandler(.cancel)
        }
      } else {
        // A 206 without a parseable Content-Range cannot be validated.
        result.rangeMismatch = true
        lock.unlock()
        completionHandler(.cancel)
      }
      return
    }
    if status == 200 {
      if partialBytes > 0 {
        // The server ignored the Range header: the body is the full object
        // from zero. Truncate the staging file and restart the digest so this
        // same response can be consumed from byte zero.
        result.rangeIgnoredRestart = true
        do {
          try fileHandle.truncate(atOffset: 0)
          try fileHandle.seek(toOffset: 0)
          result.hasher = SHA256()
          result.responseBytes = 0
          result.fileBytes = 0
          lock.unlock()
          completionHandler(.allow)
        } catch {
          result.transportError = error
          lock.unlock()
          completionHandler(.cancel)
        }
      } else {
        lock.unlock()
        completionHandler(.allow)
      }
      return
    }
    // 403 / 429 / 416 / any other status: the body is not consumed.
    lock.unlock()
    completionHandler(.cancel)
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive data: Data
  ) {
    lock.lock()
    if flags.cancelRequested || flags.pauseRequested || result.capExceeded
        || result.quotaExceeded || result.transportError != nil {
      lock.unlock()
      dataTask.cancel()
      return
    }
    do {
      try fileHandle.write(contentsOf: data)
    } catch {
      result.transportError = error
      lock.unlock()
      dataTask.cancel()
      return
    }
    result.hasher.update(data: data)
    result.responseBytes += Int64(data.count)
    let base: Int64 = result.rangeIgnoredRestart ? 0 : partialBytes
    let fileBytes = base + result.responseBytes
    result.fileBytes = fileBytes
    if fileBytes > configuration.maxFileBytes {
      result.capExceeded = true
      lock.unlock()
      dataTask.cancel()
      return
    }
    // usageBase already includes the staging file as it was when the job
    // started; only the growth since the request began counts against quota.
    if usageBase + (fileBytes - partialBytes) > configuration.quotaBytes {
      result.quotaExceeded = true
      lock.unlock()
      dataTask.cancel()
      return
    }
    let totalBytes = result.contentRangeTotal ?? result.contentLength.map { base + $0 }
    if throttle.shouldEmit(bytes: fileBytes, now: configuration.now()) {
      let emit = emitProgress
      let total = totalBytes
      lock.unlock()
      emit(fileBytes, total)
      return
    }
    lock.unlock()
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    lock.lock()
    if let error = error {
      let nsError = error as NSError
      let selfCancelled =
        nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
      if flags.cancelRequested || flags.pauseRequested {
        result.userCancelled = true
      } else if selfCancelled && result.responseSeen {
        // The delegate cancelled after inspecting the response (error status
        // or Range mismatch): the recorded status fields carry the outcome.
      } else if result.capExceeded || result.quotaExceeded {
        // Recorded already; the cancellation is the enforcement mechanism.
      } else {
        result.transportError = error
      }
    }
    lock.unlock()
    done.signal()
  }

  /// Redirects must re-validate the scheme: never follow https down to http.
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    if let url = request.url,
       BloodDownloadAdapter.isAllowedURL(url, configuration: configuration) {
      completionHandler(request)
    } else {
      completionHandler(nil)
    }
  }

  /// Parses `bytes <start>-<end>/<total|`*`` from a Content-Range header.
  static func parseContentRange(_ header: String) -> (start: Int64, end: Int64, total: Int64?)? {
    let trimmed = header.trimmingCharacters(in: .whitespaces)
    guard trimmed.hasPrefix("bytes ") else { return nil }
    let spec = trimmed.dropFirst("bytes ".count)
    guard let slash = spec.firstIndex(of: "/") else { return nil }
    let rangePart = spec[..<slash]
    let totalPart = spec[spec.index(after: slash)...]
    guard let dash = rangePart.firstIndex(of: "-") else { return nil }
    guard
      let start = Int64(rangePart[..<dash].trimmingCharacters(in: .whitespaces)),
      let end = Int64(
        rangePart[rangePart.index(after: dash)...].trimmingCharacters(in: .whitespaces)
      ),
      start >= 0, end >= start
    else { return nil }
    let totalRaw = totalPart.trimmingCharacters(in: .whitespaces)
    let total: Int64? = totalRaw == "*" ? nil : Int64(totalRaw)
    return (start, end, total)
  }

  /// Delta-seconds Retry-After only, bounded to the configured maximum;
  /// HTTP-date forms and missing headers fall back to the bounded default.
  static func parseRetryAfter(
    _ header: String?, configuration: BloodDownloadConfiguration
  ) -> UInt64? {
    guard let header = header?.trimmingCharacters(in: .whitespaces), !header.isEmpty else {
      return nil
    }
    guard let seconds = UInt64(header) else { return configuration.maxRetryAfterMs }
    return min(seconds * 1000, configuration.maxRetryAfterMs)
  }
}

/// Identity of one download job attempt. All IDs are canonical u64 decimal
/// strings; `providerHandle` is the opaque native provider-session pointer.
struct BloodDownloadJobIdentity {
  let jobId: String
  let attempt: String
  let sourceId: String
  let pluginId: String
  let providerId: String
  let providerHandle: UInt64
}

/// Blocking transfer worker: runs on a GCD background thread, owns one job
/// for one attempt, and emits every event for that attempt. Pause/cancel
/// arrive through `flags` plus task cancellation; the worker finalizes
/// (sidecar write, staging cleanup, terminal event) before signaling
/// `waitTerminal` waiters.
private final class BloodDownloadTransferWorker {
  private let identity: BloodDownloadJobIdentity
  private weak var adapter: BloodDownloadAdapter?
  private let configuration: BloodDownloadConfiguration
  private let flags: BloodDownloadTransferFlags
  private let throttle: BloodDownloadProgressThrottle
  private let initialStream: BloodResolvedStream?
  private let initialResolveBudget: Int
  private let initialPartialBytes: Int64
  private let initialHasher: SHA256
  private let usageBase: Int64

  private let lock = NSLock()
  private var currentTask: URLSessionTask?
  private let terminal = DispatchSemaphore(value: 0)
  private var terminalSignaled = false

  // Worker-thread-only state (run() is the sole consumer).
  private var lastKnownBytes: Int64

  init(
    adapter: BloodDownloadAdapter,
    configuration: BloodDownloadConfiguration,
    identity: BloodDownloadJobIdentity,
    flags: BloodDownloadTransferFlags,
    initialStream: BloodResolvedStream?,
    resolveBudget: Int,
    initialPartialBytes: Int64,
    initialHasher: SHA256,
    usageBase: Int64
  ) {
    self.adapter = adapter
    self.configuration = configuration
    self.identity = identity
    self.flags = flags
    self.initialStream = initialStream
    self.initialResolveBudget = resolveBudget
    self.initialPartialBytes = initialPartialBytes
    self.initialHasher = initialHasher
    self.usageBase = usageBase
    lastKnownBytes = initialPartialBytes
    throttle = BloodDownloadProgressThrottle(
      interval: configuration.progressThrottleInterval,
      byteDelta: configuration.progressThrottleBytes,
      now: configuration.now()
    )
  }

  func cancelCurrentTask() {
    lock.lock()
    let task = currentTask
    lock.unlock()
    task?.cancel()
  }

  func waitTerminal(timeout: TimeInterval) -> Bool {
    lock.lock()
    let already = terminalSignaled
    lock.unlock()
    if already { return true }
    return terminal.wait(timeout: .now() + timeout) == .success
  }

  private func signalTerminal() {
    lock.lock()
    if !terminalSignaled {
      terminalSignaled = true
      terminal.signal()
    }
    lock.unlock()
  }

  // MARK: Event emission

  private func emitEvent(
    action: String,
    bytes: Int64,
    totalBytes: Int64?,
    error: String?,
    retryAfterMs: UInt64?
  ) {
    let map = BloodDownloadAdapter.buildEventMap(
      jobId: identity.jobId,
      attempt: identity.attempt,
      action: action,
      bytes: bytes,
      totalBytes: totalBytes,
      error: error,
      retryAfterMs: retryAfterMs
    )
    configuration.eventHandler(map)
  }

  private func emitFailed(_ error: String, bytes: Int64? = nil) {
    lastKnownBytes = bytes ?? lastKnownBytes
    emitEvent(
      action: "failed", bytes: lastKnownBytes, totalBytes: nil, error: error, retryAfterMs: nil
    )
  }

  // MARK: run()

  func run() {
    defer { signalTerminal() }
    let supportDir = configuration.supportDir
    let downloadsDir = BloodOfflineLayout.downloads(in: supportDir)
    let filesDir = BloodOfflineLayout.files(in: supportDir)
    let partURL = BloodDownloadSidecar.partURL(jobId: identity.jobId, in: downloadsDir)
    let jobId = identity.jobId

    var currentPartial = initialPartialBytes
    var currentHasher = initialHasher
    var totalBytes: Int64?
    var stream = initialStream
    var budget = initialResolveBudget
    var rangeRestartUsed = false

    while true {
      if flags.cancelRequested {
        finalizeCancelled(partURL: partURL, downloadsDir: downloadsDir)
        return
      }
      if flags.pauseRequested {
        finalizePaused(
          partURL: partURL, downloadsDir: downloadsDir, bytes: currentPartial,
          totalBytes: totalBytes, error: nil, retryAfterMs: nil
        )
        return
      }

      // Resolve + validate when no usable stream is held (resume always
      // re-resolves for a fresh grant; 403 retries re-resolve once).
      if stream == nil {
        guard let resolved = resolveWithBudget(&budget) else {
          adapter?.finishJob(jobId: jobId, state: "failed", bytes: currentPartial)
          return
        }
        stream = resolved
      }
      guard let activeStream = stream else {
        adapter?.finishJob(jobId: jobId, state: "failed", bytes: currentPartial)
        return
      }

      // Open the staging file at the current partial offset.
      let fileHandle: FileHandle
      do {
        if !FileManager.default.fileExists(atPath: partURL.path) {
          guard FileManager.default.createFile(atPath: partURL.path, contents: nil) else {
            throw BloodDownloadError.failed("cannot create the staging file")
          }
        }
        let handle = try FileHandle(forWritingTo: partURL)
        try handle.seek(toOffset: UInt64(max(0, currentPartial)))
        fileHandle = handle
      } catch {
        emitFailed("staging_io")
        adapter?.finishJob(jobId: jobId, state: "failed", bytes: currentPartial)
        return
      }

      let partialAtRequestStart = currentPartial
      let emitProgress: (Int64, Int64?) -> Void = { [weak self] bytes, total in
        guard let self = self else { return }
        self.emitEvent(
          action: "progress", bytes: bytes, totalBytes: total, error: nil, retryAfterMs: nil
        )
      }
      let delegate = BloodDownloadRequestDelegate(
        fileHandle: fileHandle,
        partialBytes: partialAtRequestStart,
        hasher: currentHasher,
        usageBase: usageBase,
        configuration: configuration,
        flags: flags,
        throttle: throttle,
        emitProgress: emitProgress
      )
      let delegateQueue = OperationQueue()
      delegateQueue.maxConcurrentOperationCount = 1
      delegateQueue.underlyingQueue = DispatchQueue.global(qos: .userInitiated)
      let session = URLSession(
        configuration: sessionConfiguration(), delegate: delegate, delegateQueue: delegateQueue
      )
      let task = session.dataTask(with: buildRequest(stream: activeStream, rangeStart: partialAtRequestStart))
      lock.lock()
      currentTask = task
      lock.unlock()
      task.resume()
      delegate.wait()
      lock.lock()
      currentTask = nil
      lock.unlock()
      session.invalidateAndCancel()
      try? fileHandle.close()
      let result = delegate.snapshot()

      // Fold the request's measurements into the worker state.
      currentHasher = result.hasher
      currentPartial = result.fileBytes
      lastKnownBytes = result.fileBytes
      if let total = result.contentRangeTotal
          ?? result.contentLength.map({ (result.rangeIgnoredRestart ? 0 : partialAtRequestStart) + $0 }) {
        totalBytes = total
      }

      // Interpret the outcome. Order matters: user cancellation, enforcement,
      // Range validation, transport failure, then status-based handling.
      if flags.cancelRequested {
        finalizeCancelled(partURL: partURL, downloadsDir: downloadsDir)
        return
      }
      if flags.pauseRequested {
        finalizePaused(
          partURL: partURL, downloadsDir: downloadsDir, bytes: currentPartial,
          totalBytes: totalBytes, error: nil, retryAfterMs: nil
        )
        return
      }
      if result.capExceeded {
        // The object can never fit the per-file cap: the partial is useless.
        deleteStaging(partURL: partURL, downloadsDir: downloadsDir)
        emitFailed("quota_exceeded", bytes: 0)
        adapter?.finishJob(jobId: jobId, state: "failed", bytes: 0)
        return
      }
      if result.quotaExceeded {
        // Keep the partial: space may be freed and the job resumed.
        markResumable(downloadsDir: downloadsDir, bytes: currentPartial, totalBytes: totalBytes)
        emitFailed("quota_exceeded")
        adapter?.finishJob(jobId: jobId, state: "paused", bytes: currentPartial, totalBytes: totalBytes)
        return
      }
      if result.rangeMismatch {
        if !rangeRestartUsed && partialAtRequestStart > 0 {
          // Content-Range start did not match the partial: discard the
          // partial and restart from zero with a fresh request (no Range).
          rangeRestartUsed = true
          truncateStaging(partURL: partURL)
          currentPartial = 0
          currentHasher = SHA256()
          lastKnownBytes = 0
          continue
        }
        markResumable(downloadsDir: downloadsDir, bytes: currentPartial, totalBytes: totalBytes)
        emitFailed("range_mismatch")
        adapter?.finishJob(jobId: jobId, state: "paused", bytes: currentPartial, totalBytes: totalBytes)
        return
      }
      if result.transportError != nil {
        if let contentLength = result.contentLength, result.responseBytes < contentLength {
          markResumable(downloadsDir: downloadsDir, bytes: currentPartial, totalBytes: totalBytes)
          emitFailed("truncated")
        } else {
          markResumable(downloadsDir: downloadsDir, bytes: currentPartial, totalBytes: totalBytes)
          emitFailed("transfer_error")
        }
        adapter?.finishJob(jobId: jobId, state: "paused", bytes: currentPartial, totalBytes: totalBytes)
        return
      }
      let status = result.statusCode
      if status == 403 {
        if budget > 0 {
          // One in-attempt re-resolve + retry (grants are ephemeral).
          budget -= 1
          stream = nil
          continue
        }
        markResumable(downloadsDir: downloadsDir, bytes: currentPartial, totalBytes: totalBytes)
        emitFailed("access_denied")
        adapter?.finishJob(jobId: jobId, state: "paused", bytes: currentPartial, totalBytes: totalBytes)
        return
      }
      if status == 429 {
        let retryAfter = result.retryAfterMs ?? configuration.maxRetryAfterMs
        finalizePaused(
          partURL: partURL, downloadsDir: downloadsDir, bytes: currentPartial,
          totalBytes: totalBytes, error: "rate_limited", retryAfterMs: retryAfter
        )
        return
      }
      if status == 416, partialAtRequestStart > 0, !rangeRestartUsed {
        // The partial is at or past the object end: restart from zero once.
        rangeRestartUsed = true
        truncateStaging(partURL: partURL)
        currentPartial = 0
        currentHasher = SHA256()
        lastKnownBytes = 0
        continue
      }
      if status == 200 || status == 206 {
        if let contentLength = result.contentLength, result.responseBytes != contentLength {
          markResumable(downloadsDir: downloadsDir, bytes: currentPartial, totalBytes: totalBytes)
          emitFailed("truncated")
          adapter?.finishJob(jobId: jobId, state: "paused", bytes: currentPartial, totalBytes: totalBytes)
          return
        }
        break
      }
      markResumable(downloadsDir: downloadsDir, bytes: currentPartial, totalBytes: totalBytes)
      emitFailed("http_\(status)")
      adapter?.finishJob(jobId: jobId, state: "paused", bytes: currentPartial, totalBytes: totalBytes)
      return
    }

    verifyAndPublish(
      partURL: partURL, filesDir: filesDir, downloadsDir: downloadsDir,
      bytes: currentPartial, hasher: currentHasher, totalBytes: totalBytes
    )
  }

  // MARK: Resolution & validation

  /// Resolves and validates a stream, spending the in-attempt re-resolve
  /// budget on validation failures (expired URL, bad scheme, bad MIME).
  /// Resolver errors themselves fail the attempt immediately as
  /// `resolve_failed`. Emits the terminal failure event before returning nil.
  private func resolveWithBudget(_ budget: inout Int) -> BloodResolvedStream? {
    while true {
      let outcome = configuration.resolver.resolvePlaybackURL(
        handle: identity.providerHandle,
        pluginId: identity.pluginId,
        providerId: identity.providerId
      )
      switch outcome {
      case .failure:
        emitFailed("resolve_failed")
        return nil
      case .success(let resolved):
        if BloodDownloadAdapter.isValidStream(resolved, configuration: configuration) {
          return resolved
        }
        if budget > 0 {
          budget -= 1
          continue
        }
        emitFailed("unsupported_stream")
        return nil
      }
    }
  }

  private func buildRequest(stream: BloodResolvedStream, rangeStart: Int64) -> URLRequest {
    var request = URLRequest(url: URL(string: stream.url)!)
    request.httpMethod = "GET"
    request.timeoutInterval = configuration.requestTimeout
    request.cachePolicy = .reloadIgnoringLocalCacheData
    // Provider-supplied headers, filtered against hop-by-hop and
    // transfer-controlled fields. Never logged, never sent to Dart.
    let blocked = [
      "content-length", "host", "connection", "range", "transfer-encoding",
      "expect", "upgrade", "keep-alive", "te", "trailer", "proxy-authorization",
    ]
    var applied = 0
    for (key, value) in stream.headers {
      if applied >= 16 { break }
      if blocked.contains(key.lowercased()) { continue }
      guard key.utf8.count <= 64, value.utf8.count <= 2048 else { continue }
      request.setValue(value, forHTTPHeaderField: key)
      applied += 1
    }
    if rangeStart > 0 {
      request.setValue("bytes=\(rangeStart)-", forHTTPHeaderField: "Range")
    }
    request.setValue("Vehicoule/1.0 (macOS; BloodDownloads)", forHTTPHeaderField: "User-Agent")
    return request
  }

  private func sessionConfiguration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = configuration.requestTimeout
    config.timeoutIntervalForResource = configuration.resourceTimeout
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.waitsForConnectivity = false
    return config
  }

  // MARK: Finalization

  private func finalizePaused(
    partURL: URL,
    downloadsDir: URL,
    bytes: Int64,
    totalBytes: Int64?,
    error: String?,
    retryAfterMs: UInt64?
  ) {
    if let handle = try? FileHandle(forWritingTo: partURL) {
      try? handle.synchronize()
      try? handle.close()
    }
    writeSidecar(downloadsDir: downloadsDir, state: "paused", bytes: bytes, totalBytes: totalBytes, sha256: nil)
    lastKnownBytes = bytes
    adapter?.finishJob(jobId: identity.jobId, state: "paused", bytes: bytes, totalBytes: totalBytes)
    emitEvent(
      action: "paused", bytes: bytes, totalBytes: totalBytes, error: error,
      retryAfterMs: retryAfterMs
    )
  }

  private func finalizeCancelled(partURL: URL, downloadsDir: URL) {
    deleteStaging(partURL: partURL, downloadsDir: downloadsDir)
    lastKnownBytes = 0
    adapter?.finishJob(jobId: identity.jobId, state: "cancelled", bytes: 0)
    emitEvent(action: "cancelled", bytes: 0, totalBytes: nil, error: nil, retryAfterMs: nil)
  }

  /// Re-reads the staging file, re-hashes it, and requires size and digest to
  /// match the streaming measurements before the exclusive atomic publication
  /// into `offline-v1/files/<sourceId>.bin`. Cancel/pause requested at any
  /// point during verification win over the publication: the fenced gate
  /// after the re-hash and the atomic commit around the rename re-check the
  /// transfer flags under the registry lock, so no cancel/pause that wins
  /// the lock is ever followed by a publish.
  private func verifyAndPublish(
    partURL: URL,
    filesDir: URL,
    downloadsDir: URL,
    bytes: Int64,
    hasher: SHA256,
    totalBytes: Int64?
  ) {
    let jobId = identity.jobId
    if let handle = try? FileHandle(forWritingTo: partURL) {
      try? handle.synchronize()
      try? handle.close()
    }
    // Test seam: tamper with the staged bytes between transfer and verify,
    // or block here while a test triggers cancel/pause.
    configuration.prePublishHook?(partURL)

    let streamedDigest = BloodDownloadStorage.hexDigest(hasher.finalize())
    do {
      let rehashed = try BloodDownloadStorage.hashFile(partURL)
      guard rehashed.size == bytes,
            BloodDownloadStorage.hexDigest(rehashed.hasher.finalize()) == streamedDigest
      else {
        deleteStaging(partURL: partURL, downloadsDir: downloadsDir)
        emitFailed("digest_mismatch", bytes: 0)
        adapter?.finishJob(jobId: jobId, state: "failed", bytes: 0)
        return
      }
    } catch {
      deleteStaging(partURL: partURL, downloadsDir: downloadsDir)
      emitFailed("digest_mismatch", bytes: 0)
      adapter?.finishJob(jobId: jobId, state: "failed", bytes: 0)
      return
    }

    // Fenced gate after the re-hash: a cancel/pause that won the registry
    // lock during verification must not be followed by a publication.
    switch adapter?.publishGate(jobId: jobId, flags: flags) {
    case .cancelled:
      finalizeCancelled(partURL: partURL, downloadsDir: downloadsDir)
      return
    case .paused:
      finalizePaused(
        partURL: partURL, downloadsDir: downloadsDir, bytes: bytes,
        totalBytes: totalBytes, error: nil, retryAfterMs: nil
      )
      return
    case .superseded:
      // The registry no longer binds this worker to the job: the superseding
      // path owns the terminal state and event.
      return
    case nil:
      return
    case .proceed:
      break
    }

    try? FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
    let target = filesDir.appendingPathComponent("\(identity.sourceId).bin", isDirectory: false)

    // Atomic commit: the final flag re-check, the exclusive rename and the
    // registry transition happen under one registry-lock hold, so no
    // cancel/pause can win between the check and the rename.
    switch adapter?.commitPublish(
      jobId: jobId, flags: flags, partURL: partURL, target: target,
      bytes: bytes, totalBytes: totalBytes
    ) {
    case .published:
      BloodDownloadStorage.fsyncDirectory(filesDir)
      writeSidecar(
        downloadsDir: downloadsDir, state: "published", bytes: bytes,
        totalBytes: totalBytes, sha256: streamedDigest
      )
      lastKnownBytes = bytes
      emitEvent(action: "complete", bytes: bytes, totalBytes: totalBytes, error: nil, retryAfterMs: nil)
      emitEvent(action: "verified", bytes: bytes, totalBytes: totalBytes, error: nil, retryAfterMs: nil)
    case .conflict:
      // A concurrent publisher keeps its file; the duplicate staging copy is
      // discarded and the job fails instead of overwriting.
      deleteStaging(partURL: partURL, downloadsDir: downloadsDir)
      emitFailed("publish_conflict", bytes: 0)
    case .ioError:
      // Publish I/O failure: consistently failed (the commit already
      // transitioned the registry). The staging copy is discarded and the
      // sidecar records the failure so no paused state diverges across
      // host/Blood/native.
      try? FileManager.default.removeItem(at: partURL)
      writeSidecar(downloadsDir: downloadsDir, state: "failed", bytes: 0, totalBytes: nil, sha256: nil)
      emitFailed("publish_failed", bytes: 0)
    case .cancelled:
      finalizeCancelled(partURL: partURL, downloadsDir: downloadsDir)
    case .paused:
      finalizePaused(
        partURL: partURL, downloadsDir: downloadsDir, bytes: bytes,
        totalBytes: totalBytes, error: nil, retryAfterMs: nil
      )
    case .superseded:
      return
    case nil:
      return
    }
  }

  private func markResumable(downloadsDir: URL, bytes: Int64, totalBytes: Int64?) {
    writeSidecar(downloadsDir: downloadsDir, state: "paused", bytes: bytes, totalBytes: totalBytes, sha256: nil)
  }

  private func writeSidecar(
    downloadsDir: URL,
    state: String,
    bytes: Int64,
    totalBytes: Int64?,
    sha256: String?
  ) {
    let metadata = BloodDownloadSidecar.Metadata(
      jobId: identity.jobId,
      sourceId: identity.sourceId,
      pluginId: identity.pluginId,
      providerId: identity.providerId,
      state: state,
      bytes: bytes,
      totalBytes: totalBytes,
      sha256: sha256
    )
    try? BloodDownloadSidecar.write(metadata, in: downloadsDir)
  }

  private func deleteStaging(partURL: URL, downloadsDir: URL) {
    try? FileManager.default.removeItem(at: partURL)
    BloodDownloadSidecar.delete(jobId: identity.jobId, in: downloadsDir)
  }

  private func truncateStaging(partURL: URL) {
    if let handle = try? FileHandle(forWritingTo: partURL) {
      try? handle.truncate(atOffset: 0)
      try? handle.close()
    }
  }
}

/// Runner window hosting the Flutter view controller, the native macOS audio
/// bridge (`org.vehicoule/blood_audio` and `org.vehicoule/blood_audio_events`)
/// and the user-selected local audio import bridge
/// (`org.vehicoule/blood_local_audio`).
// MARK: - Download adapter engine

private final class BloodDownloadJobState {
  let flags: BloodDownloadTransferFlags
  var identity: BloodDownloadJobIdentity
  var state: String
  var bytes: Int64
  var totalBytes: Int64?
  var worker: BloodDownloadTransferWorker?

  init(
    identity: BloodDownloadJobIdentity, state: String, bytes: Int64,
    flagsObserver: (() -> Void)? = nil
  ) {
    self.flags = BloodDownloadTransferFlags(onRequest: flagsObserver)
    self.identity = identity
    self.state = state
    self.bytes = bytes
  }
}

/// Outcome of the fenced pre-publish gate (`BloodDownloadAdapter.publishGate`).
enum BloodDownloadPublishGate {
  case proceed
  case cancelled
  case paused
  case superseded
}

/// Outcome of the atomic publish commit (`BloodDownloadAdapter.commitPublish`).
enum BloodDownloadPublishCommit {
  case published
  case conflict
  case ioError
  case cancelled
  case paused
  case superseded
}

/// Native download engine behind `org.vehicoule/blood_downloads`. Owns the
/// live job registry (session-scoped, expires on restart per D59) and the
/// durable artifacts under `offline-v1`: staging partials and sidecars in
/// `downloads/`, published copies in `files/<sourceId>.bin` so the existing
/// strict local-file resolvers work unchanged for playback.
///
/// All u64 values cross the channel as canonical decimal strings; replies and
/// events never contain URLs, headers or paths.
final class BloodDownloadAdapter {
  private let configuration: BloodDownloadConfiguration
  private let lock = NSLock()
  private var jobs: [String: BloodDownloadJobState] = [:]
  private var activeTransfers = 0

  init(configuration: BloodDownloadConfiguration) {
    self.configuration = configuration
    try? FileManager.default.createDirectory(
      at: BloodOfflineLayout.downloads(in: configuration.supportDir),
      withIntermediateDirectories: true
    )
    try? FileManager.default.createDirectory(
      at: BloodOfflineLayout.files(in: configuration.supportDir),
      withIntermediateDirectories: true
    )
  }

  // MARK: Validation helpers

  static func isCanonical(_ value: String) -> Bool {
    BloodLocalFileResolver.parseCanonicalID(value) != nil
  }

  static func isValidCatalogueID(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 256
  }

  /// HTTPS only in production; plain HTTP is accepted solely for loopback
  /// literals when the configuration explicitly allows it (tests).
  static func isAllowedURL(_ url: URL, configuration: BloodDownloadConfiguration) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    if scheme == "https" {
      guard url.user == nil, url.password == nil else { return false }
      return url.host != nil
    }
    if scheme == "http", configuration.allowLoopbackHTTP {
      let host = url.host?.lowercased() ?? ""
      return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }
    return false
  }

  /// Progressive `audio/*` only. Segmented/playlist containers are refused
  /// before the first byte when detectable from the MIME type; the v1
  /// resolver payload carries no `isProgressive` flag (reported gap).
  static func isAllowedMime(_ mime: String) -> Bool {
    let lower = mime.lowercased()
    guard lower.hasPrefix("audio/") else { return false }
    if lower.contains("mpegurl") || lower.contains("dash") { return false }
    return true
  }

  static func isValidStream(
    _ stream: BloodResolvedStream, configuration: BloodDownloadConfiguration
  ) -> Bool {
    guard let url = URL(string: stream.url),
          isAllowedURL(url, configuration: configuration),
          isAllowedMime(stream.mime)
    else { return false }
    if let expiry = stream.expiresAtMs {
      let nowMs = UInt64(max(0, configuration.now().timeIntervalSince1970 * 1000))
      if expiry <= nowMs { return false }
    }
    return true
  }

  static func buildEventMap(
    jobId: String,
    attempt: String,
    action: String,
    bytes: Int64,
    totalBytes: Int64?,
    error: String?,
    retryAfterMs: UInt64?
  ) -> [String: Any] {
    var map: [String: Any] = [
      "jobId": jobId,
      "attempt": attempt,
      "action": action,
      "bytes": String(bytes),
    ]
    if let totalBytes = totalBytes { map["totalBytes"] = String(totalBytes) }
    if let error = error { map["error"] = error }
    if let retryAfterMs = retryAfterMs { map["retryAfterMs"] = NSNumber(value: retryAfterMs) }
    return map
  }

  func emitEvent(
    jobId: String,
    attempt: String,
    action: String,
    bytes: Int64,
    totalBytes: Int64?,
    error: String?,
    retryAfterMs: UInt64?
  ) {
    configuration.eventHandler(
      Self.buildEventMap(
        jobId: jobId, attempt: attempt, action: action, bytes: bytes,
        totalBytes: totalBytes, error: error, retryAfterMs: retryAfterMs
      )
    )
  }

  // MARK: Registry

  func finishJob(jobId: String, state: String, bytes: Int64, totalBytes: Int64? = nil) {
    lock.lock()
    defer { lock.unlock() }
    guard let job = jobs[jobId] else { return }
    transitionJobLocked(job, state: state, bytes: bytes, totalBytes: totalBytes)
  }

  /// Caller holds `lock`. Transitions the job, decrementing the active
  /// transfer count exactly once when leaving the downloading state.
  private func transitionJobLocked(
    _ job: BloodDownloadJobState, state: String, bytes: Int64, totalBytes: Int64?
  ) {
    if job.state == "downloading" {
      activeTransfers = max(0, activeTransfers - 1)
    }
    job.state = state
    job.bytes = bytes
    if let totalBytes = totalBytes { job.totalBytes = totalBytes }
    job.worker = nil
  }

  /// Read-only gate decided under the registry lock after the staging
  /// re-hash: the worker may only attempt publication while the registry
  /// still binds this worker to the job (same flags object, still
  /// downloading) and no cancel/pause was requested. The worker performs
  /// the matching finalization outside the lock.
  func publishGate(jobId: String, flags: BloodDownloadTransferFlags) -> BloodDownloadPublishGate {
    lock.lock()
    defer { lock.unlock() }
    guard let job = jobs[jobId], job.flags === flags, job.state == "downloading" else {
      return .superseded
    }
    if flags.cancelRequested { return .cancelled }
    if flags.pauseRequested { return .paused }
    return .proceed
  }

  /// Atomic publish commit: under one registry-lock hold, re-checks the gate
  /// conditions and, when clear, exclusively renames the staged file into
  /// place and transitions the registry. A cancel/pause that wins the lock
  /// first is therefore never followed by a publication, and one arriving
  /// after the commit observes the transitioned state.
  func commitPublish(
    jobId: String,
    flags: BloodDownloadTransferFlags,
    partURL: URL,
    target: URL,
    bytes: Int64,
    totalBytes: Int64?
  ) -> BloodDownloadPublishCommit {
    lock.lock()
    defer { lock.unlock() }
    guard let job = jobs[jobId], job.flags === flags, job.state == "downloading" else {
      return .superseded
    }
    if flags.cancelRequested { return .cancelled }
    if flags.pauseRequested { return .paused }
    if renamex_np(partURL.path, target.path, bloodRenameExcl) != 0 {
      let publishErrno = errno
      // Both failure modes discard the staging copy and fail the job; the
      // worker performs the matching cleanup and terminal event outside the
      // lock.
      transitionJobLocked(job, state: "failed", bytes: 0, totalBytes: nil)
      return publishErrno == EEXIST ? .conflict : .ioError
    }
    transitionJobLocked(job, state: "published", bytes: bytes, totalBytes: totalBytes)
    return .published
  }

  // MARK: startDownload

  private struct PreparedStart {
    let stream: BloodResolvedStream?
    let resolveBudget: Int
    let partialBytes: Int64
    let hasher: SHA256
    let usageBase: Int64
  }

  func startDownload(
    jobId: String,
    attempt: String,
    sourceId: String,
    pluginId: String,
    providerId: String,
    providerHandle: UInt64
  ) async -> Result<[String: Any], BloodDownloadError> {
    guard Self.isCanonical(jobId), Self.isCanonical(attempt), Self.isCanonical(sourceId) else {
      return .failure(.invalidArgs("jobId, attempt and sourceId must be canonical u64 decimal strings"))
    }
    guard Self.isValidCatalogueID(pluginId), Self.isValidCatalogueID(providerId) else {
      return .failure(.invalidArgs("pluginId and providerId must be non-empty and at most 256 bytes"))
    }
    guard providerHandle != 0 else {
      return .failure(.invalidArgs("providerHandle must be a non-zero integer"))
    }

    lock.lock()
    if let existing = jobs[jobId], existing.state == "downloading" || existing.state == "paused" {
      lock.unlock()
      return .failure(.invalidArgs("download job is already active"))
    }
    let slotAvailable = activeTransfers < configuration.maxConcurrentTransfers
    lock.unlock()
    guard slotAvailable else {
      return .failure(.failed("too many active downloads"))
    }

    // Blocking preparation (quota walk, staging seed, first resolve) runs off
    // the caller thread so method replies fail fast with resolve/quota errors.
    let preparation = await Task.detached(priority: .userInitiated) {
      self.prepareStart(
        jobId: jobId, sourceId: sourceId, pluginId: pluginId,
        providerId: providerId, providerHandle: providerHandle
      )
    }.value
    let prepared: PreparedStart
    switch preparation {
    case .failure(let error): return .failure(error)
    case .success(let value): prepared = value
    }

    let identity = BloodDownloadJobIdentity(
      jobId: jobId, attempt: attempt, sourceId: sourceId,
      pluginId: pluginId, providerId: providerId, providerHandle: providerHandle
    )
    return spawnWorker(
      identity: identity,
      stream: prepared.stream,
      resolveBudget: prepared.resolveBudget,
      partialBytes: prepared.partialBytes,
      hasher: prepared.hasher,
      usageBase: prepared.usageBase,
      resuming: false
    )
  }

  /// Blocking: quota pre-check, staging adoption (only with a matching
  /// sidecar), and the first resolve + validation with one in-attempt
  /// re-resolve budget for invalid/expired streams.
  private func prepareStart(
    jobId: String,
    sourceId: String,
    pluginId: String,
    providerId: String,
    providerHandle: UInt64
  ) -> Result<PreparedStart, BloodDownloadError> {
    let supportDir = configuration.supportDir
    let downloadsDir = BloodOfflineLayout.downloads(in: supportDir)
    let partURL = BloodDownloadSidecar.partURL(jobId: jobId, in: downloadsDir)

    let usage = BloodDownloadStorage.offlineUsage(
      root: BloodOfflineLayout.root(in: supportDir), cap: configuration.quotaBytes
    )
    guard usage < configuration.quotaBytes else {
      return .failure(.quotaExceeded("offline-v1 quota exhausted"))
    }

    var partialBytes: Int64 = 0
    var hasher = SHA256()
    if let size = BloodDownloadStorage.fileSize(partURL), size > 0 {
      if let metadata = BloodDownloadSidecar.read(jobId: jobId, in: downloadsDir) {
        guard metadata.sourceId == sourceId else {
          return .failure(.invalidArgs("staging file belongs to a different source"))
        }
        do {
          let hashed = try BloodDownloadStorage.hashFile(partURL)
          partialBytes = hashed.size
          hasher = hashed.hasher
        } catch {
          return .failure(.failed("staging file is unreadable"))
        }
      } else {
        // Orphaned partial without a sidecar cannot be reconciled: discard.
        try? FileManager.default.removeItem(at: partURL)
      }
    }

    var budget = 1
    var stream: BloodResolvedStream?
    resolveLoop: while true {
      let outcome = configuration.resolver.resolvePlaybackURL(
        handle: providerHandle, pluginId: pluginId, providerId: providerId
      )
      switch outcome {
      case .failure:
        return .failure(.resolveFailed("provider stream resolution failed"))
      case .success(let resolved):
        if Self.isValidStream(resolved, configuration: configuration) {
          stream = resolved
          break resolveLoop
        }
        if budget > 0 {
          budget -= 1
          continue
        }
        return .failure(.unsupportedStream("resolved stream failed validation (HTTPS, audio MIME, expiry)"))
      }
    }

    return .success(
      PreparedStart(
        stream: stream, resolveBudget: budget, partialBytes: partialBytes,
        hasher: hasher, usageBase: usage
      )
    )
  }

  // MARK: pauseDownload

  func pauseDownload(jobId: String, attempt: String) async -> Result<[String: Any], BloodDownloadError> {
    guard Self.isCanonical(jobId), Self.isCanonical(attempt) else {
      return .failure(.invalidArgs("jobId and attempt must be canonical u64 decimal strings"))
    }
    lock.lock()
    guard let state = jobs[jobId] else {
      lock.unlock()
      // Cold job: reflect on-disk state if a resumable partial exists.
      let downloadsDir = BloodOfflineLayout.downloads(in: configuration.supportDir)
      if BloodDownloadSidecar.read(jobId: jobId, in: downloadsDir) != nil,
         let size = BloodDownloadStorage.fileSize(
           BloodDownloadSidecar.partURL(jobId: jobId, in: downloadsDir)
         ) {
        return .success(["jobId": jobId, "state": "paused", "bytes": String(size)])
      }
      return .failure(.invalidArgs("unknown download job"))
    }
    guard state.identity.attempt == attempt else {
      lock.unlock()
      return .failure(.invalidArgs("stale attempt"))
    }
    if state.state != "downloading" {
      let reply: [String: Any] = [
        "jobId": jobId, "state": state.state, "bytes": String(state.bytes),
      ]
      lock.unlock()
      return .success(reply)
    }
    let worker = state.worker
    state.flags.requestPause()
    lock.unlock()
    worker?.cancelCurrentTask()
    // Wait for the worker to finalize so the reply carries exact bytes.
    if let worker = worker {
      _ = await Task.detached { worker.waitTerminal(timeout: 10) }.value
    }
    lock.lock()
    let bytes = jobs[jobId]?.bytes ?? 0
    let jobState = jobs[jobId]?.state ?? "paused"
    lock.unlock()
    return .success(["jobId": jobId, "state": jobState, "bytes": String(bytes)])
  }

  // MARK: resumeDownload

  func resumeDownload(
    jobId: String, attempt: String, providerHandle: UInt64?
  ) async -> Result<[String: Any], BloodDownloadError> {
    guard Self.isCanonical(jobId), Self.isCanonical(attempt) else {
      return .failure(.invalidArgs("jobId and attempt must be canonical u64 decimal strings"))
    }

    lock.lock()
    let existing = jobs[jobId]
    lock.unlock()

    let identity: BloodDownloadJobIdentity
    if let state = existing {
      guard state.state == "paused" else {
        return .failure(.invalidArgs("download job is not resumable (state: \(state.state))"))
      }
      let handle = providerHandle ?? state.identity.providerHandle
      guard handle != 0 else {
        return .failure(.invalidArgs("providerHandle must be a non-zero integer"))
      }
      identity = BloodDownloadJobIdentity(
        jobId: jobId, attempt: attempt, sourceId: state.identity.sourceId,
        pluginId: state.identity.pluginId, providerId: state.identity.providerId,
        providerHandle: handle
      )
    } else {
      // Cold start: reconstruct from the sidecar; a fresh provider handle is
      // required because session pointers do not survive a restart (D59).
      let downloadsDir = BloodOfflineLayout.downloads(in: configuration.supportDir)
      guard let metadata = BloodDownloadSidecar.read(jobId: jobId, in: downloadsDir),
            metadata.state == "paused" || metadata.state == "downloading"
      else {
        return .failure(.invalidArgs("unknown download job"))
      }
      guard let handle = providerHandle, handle != 0 else {
        return .failure(.invalidArgs("providerHandle is required to resume after a restart"))
      }
      identity = BloodDownloadJobIdentity(
        jobId: jobId, attempt: attempt, sourceId: metadata.sourceId,
        pluginId: metadata.pluginId, providerId: metadata.providerId,
        providerHandle: handle
      )
    }

    // Seed from the current staging file (blocking disk I/O off the caller).
    let seed = await Task.detached(priority: .userInitiated) {
      self.seedStaging(jobId: jobId)
    }.value
    let seeded: (partial: Int64, hasher: SHA256, usageBase: Int64)
    switch seed {
    case .failure(let error): return .failure(error)
    case .success(let value): seeded = value
    }

    // Resume always re-resolves a fresh URL inside the worker (initialStream
    // nil) with a fresh in-attempt budget, sending Range from the partial.
    let outcome = spawnWorker(
      identity: identity,
      stream: nil,
      resolveBudget: 1,
      partialBytes: seeded.partial,
      hasher: seeded.hasher,
      usageBase: seeded.usageBase,
      resuming: true
    )
    if case .success = outcome {
      emitEvent(
        jobId: jobId, attempt: attempt, action: "resumed", bytes: seeded.partial,
        totalBytes: nil, error: nil, retryAfterMs: nil
      )
    }
    return outcome
  }

  private func seedStaging(
    jobId: String
  ) -> Result<(partial: Int64, hasher: SHA256, usageBase: Int64), BloodDownloadError> {
    let supportDir = configuration.supportDir
    let downloadsDir = BloodOfflineLayout.downloads(in: supportDir)
    let partURL = BloodDownloadSidecar.partURL(jobId: jobId, in: downloadsDir)
    guard let size = BloodDownloadStorage.fileSize(partURL) else {
      return .failure(.invalidArgs("no staging data to resume"))
    }
    let usage = BloodDownloadStorage.offlineUsage(
      root: BloodOfflineLayout.root(in: supportDir), cap: configuration.quotaBytes
    )
    if size == 0 {
      return .success((0, SHA256(), usage))
    }
    do {
      let hashed = try BloodDownloadStorage.hashFile(partURL)
      return .success((hashed.size, hashed.hasher, usage))
    } catch {
      return .failure(.failed("staging file is unreadable"))
    }
  }

  // MARK: cancelDownload

  func cancelDownload(jobId: String, attempt: String) async -> Result<[String: Any], BloodDownloadError> {
    guard Self.isCanonical(jobId), Self.isCanonical(attempt) else {
      return .failure(.invalidArgs("jobId and attempt must be canonical u64 decimal strings"))
    }
    lock.lock()
    guard let state = jobs[jobId] else {
      lock.unlock()
      // Cold job: best-effort deletion, idempotent.
      deleteArtifacts(jobId: jobId)
      return .success(["jobId": jobId, "state": "cancelled"])
    }
    guard state.identity.attempt == attempt else {
      lock.unlock()
      return .failure(.invalidArgs("stale attempt"))
    }
    if state.state == "downloading" {
      let worker = state.worker
      state.flags.requestCancel()
      lock.unlock()
      worker?.cancelCurrentTask()
      if let worker = worker {
        _ = await Task.detached { worker.waitTerminal(timeout: 10) }.value
      }
    } else {
      lock.unlock()
      deleteArtifacts(jobId: jobId)
      finishJob(jobId: jobId, state: "cancelled", bytes: 0)
    }
    return .success(["jobId": jobId, "state": "cancelled"])
  }

  // MARK: removeDownload

  func removeDownload(jobId: String, sourceId: String) async -> Result<[String: Any], BloodDownloadError> {
    guard Self.isCanonical(jobId), Self.isCanonical(sourceId) else {
      return .failure(.invalidArgs("jobId and sourceId must be canonical u64 decimal strings"))
    }
    // Stop a live job first (remove carries no attempt; the wire layer fences).
    // Capture the jobId↔sourceId binding before stopping: the worker's
    // cancellation finalization deletes the sidecar.
    lock.lock()
    let state = jobs[jobId]
    let tiedToSource = state?.identity.sourceId == sourceId
    lock.unlock()
    let downloadsDir = BloodOfflineLayout.downloads(in: configuration.supportDir)
    let sidecarSource = BloodDownloadSidecar.read(jobId: jobId, in: downloadsDir)?.sourceId
    if let state = state, state.state == "downloading" {
      state.flags.requestCancel()
      let worker = state.worker
      worker?.cancelCurrentTask()
      if let worker = worker {
        _ = await Task.detached { worker.waitTerminal(timeout: 10) }.value
      }
    } else if state != nil {
      finishJob(jobId: jobId, state: "cancelled", bytes: 0)
    }
    deleteArtifacts(jobId: jobId)
    // Delete the published copy only when this jobId is tied to the sourceId
    // through the registry or the sidecar, so a remove can never delete an
    // unrelated local import sharing offline-v1/files; the strict resolver
    // checks (canonical id, regular file, owned by the current user, no
    // symlink) still apply.
    if tiedToSource || sidecarSource == sourceId,
       let published = BloodLocalFileResolver.resolve(
         id: sourceId, supportDir: configuration.supportDir
       ) {
      try? FileManager.default.removeItem(at: published)
      BloodDownloadStorage.fsyncDirectory(BloodOfflineLayout.files(in: configuration.supportDir))
    }
    return .success(["jobId": jobId, "state": "removed"])
  }

  private func deleteArtifacts(jobId: String) {
    let downloadsDir = BloodOfflineLayout.downloads(in: configuration.supportDir)
    try? FileManager.default.removeItem(
      at: BloodDownloadSidecar.partURL(jobId: jobId, in: downloadsDir)
    )
    BloodDownloadSidecar.delete(jobId: jobId, in: downloadsDir)
  }

  // MARK: listDownloads (cold-start reconciliation)

  func listDownloads() async -> [String: Any] {
    await Task.detached(priority: .userInitiated) { self.scanDownloads() }.value
  }

  private func scanDownloads() -> [String: Any] {
    let supportDir = configuration.supportDir
    let downloadsDir = BloodOfflineLayout.downloads(in: supportDir)
    var rows: [[String: Any]] = []
    var seen = Set<String>()

    // Live registry rows for this session's unfinished jobs.
    lock.lock()
    let live = jobs.values.filter { $0.state == "downloading" || $0.state == "paused" }
    lock.unlock()
    for job in live {
      var row: [String: Any] = [
        "jobId": job.identity.jobId,
        "sourceId": job.identity.sourceId,
        "state": job.state,
        "bytes": String(job.bytes),
      ]
      if let total = job.totalBytes { row["totalBytes"] = String(total) }
      rows.append(row)
      seen.insert(job.identity.jobId)
    }

    guard
      let entries = try? FileManager.default.contentsOfDirectory(
        at: downloadsDir, includingPropertiesForKeys: nil
      )
    else {
      return ["downloads": rows]
    }

    // Staging partials: resumable paused rows when a valid sidecar exists;
    // orphaned partials of unknown jobs are deleted (they can never be
    // reconciled or published).
    for entry in entries {
      let name = entry.lastPathComponent
      guard name.hasSuffix(".part") else { continue }
      let jobId = String(name.dropLast(".part".count))
      guard Self.isCanonical(jobId), !seen.contains(jobId) else { continue }
      let partURL = BloodDownloadSidecar.partURL(jobId: jobId, in: downloadsDir)
      guard let size = BloodDownloadStorage.fileSize(partURL) else { continue }
      if let metadata = BloodDownloadSidecar.read(jobId: jobId, in: downloadsDir) {
        var row: [String: Any] = [
          "jobId": jobId,
          "sourceId": metadata.sourceId,
          "state": "paused",
          "bytes": String(size),
        ]
        if let total = metadata.totalBytes { row["totalBytes"] = String(total) }
        rows.append(row)
        seen.insert(jobId)
      } else {
        try? FileManager.default.removeItem(at: partURL)
      }
    }

    // Sidecars: published copies are re-hashed against the sidecar digest;
    // tampered or missing copies are reported revoked so the host unlinks
    // them. Stale non-published sidecars without a partial are cleaned up.
    for entry in entries {
      let name = entry.lastPathComponent
      guard name.hasSuffix(".json") else { continue }
      let jobId = String(name.dropLast(".json".count))
      guard Self.isCanonical(jobId), !seen.contains(jobId) else { continue }
      guard let metadata = BloodDownloadSidecar.read(jobId: jobId, in: downloadsDir) else {
        continue
      }
      switch metadata.state {
      case "published":
        seen.insert(jobId)
        if let published = BloodLocalFileResolver.resolve(
          id: metadata.sourceId, supportDir: supportDir
        ) {
          do {
            let hashed = try BloodDownloadStorage.hashFile(published)
            let digest = BloodDownloadStorage.hexDigest(hashed.hasher.finalize())
            if hashed.size == metadata.bytes && digest == metadata.sha256 {
              var row: [String: Any] = [
                "jobId": jobId,
                "sourceId": metadata.sourceId,
                "state": "published",
                "bytes": String(hashed.size),
                "sha256": digest,
              ]
              if let total = metadata.totalBytes { row["totalBytes"] = String(total) }
              rows.append(row)
            } else {
              rows.append([
                "jobId": jobId, "sourceId": metadata.sourceId, "state": "revoked",
                "bytes": String(hashed.size), "error": "tampered",
              ])
            }
          } catch {
            rows.append([
              "jobId": jobId, "sourceId": metadata.sourceId, "state": "revoked",
              "bytes": "0", "error": "unreadable",
            ])
          }
        } else {
          rows.append([
            "jobId": jobId, "sourceId": metadata.sourceId, "state": "revoked",
            "bytes": "0", "error": "missing",
          ])
        }
      case "paused", "downloading", "failed":
        let partURL = BloodDownloadSidecar.partURL(jobId: jobId, in: downloadsDir)
        if BloodDownloadStorage.fileSize(partURL) == nil {
          try? FileManager.default.removeItem(at: entry)
        }
      default:
        break
      }
    }
    return ["downloads": rows]
  }

  // MARK: Worker spawning & shutdown

  private func spawnWorker(
    identity: BloodDownloadJobIdentity,
    stream: BloodResolvedStream?,
    resolveBudget: Int,
    partialBytes: Int64,
    hasher: SHA256,
    usageBase: Int64,
    resuming: Bool
  ) -> Result<[String: Any], BloodDownloadError> {
    let state = BloodDownloadJobState(
      identity: identity, state: "downloading", bytes: partialBytes,
      flagsObserver: configuration.transferFlagsObserver
    )
    let worker = BloodDownloadTransferWorker(
      adapter: self,
      configuration: configuration,
      identity: identity,
      flags: state.flags,
      initialStream: stream,
      resolveBudget: resolveBudget,
      initialPartialBytes: partialBytes,
      initialHasher: hasher,
      usageBase: usageBase
    )
    lock.lock()
    if activeTransfers >= configuration.maxConcurrentTransfers {
      lock.unlock()
      return .failure(.failed("too many active downloads"))
    }
    activeTransfers += 1
    jobs[identity.jobId] = state
    state.worker = worker
    lock.unlock()

    // Sidecar so a cold start during the transfer sees a resumable row.
    let downloadsDir = BloodOfflineLayout.downloads(in: configuration.supportDir)
    let metadata = BloodDownloadSidecar.Metadata(
      jobId: identity.jobId,
      sourceId: identity.sourceId,
      pluginId: identity.pluginId,
      providerId: identity.providerId,
      state: "downloading",
      bytes: partialBytes,
      totalBytes: nil,
      sha256: nil
    )
    try? BloodDownloadSidecar.write(metadata, in: downloadsDir)

    DispatchQueue.global(qos: .userInitiated).async { worker.run() }
    return .success([
      "jobId": identity.jobId,
      "state": "downloading",
      "bytes": String(partialBytes),
    ])
  }

  /// Pauses all active transfers, keeping partials for a later resume.
  func shutdown() {
    lock.lock()
    let active = jobs.values.filter { $0.state == "downloading" }
    lock.unlock()
    for job in active {
      job.flags.requestPause()
      job.worker?.cancelCurrentTask()
    }
  }
}

// MARK: - Flutter channel bridge

/// Flutter channel glue for provider downloads: method channel
/// `org.vehicoule/blood_downloads`, event channel
/// `org.vehicoule/blood_download_events`. Registered in `MainFlutterWindow`
/// alongside the audio bridges and released on window close. Replies and
/// events never contain URLs, headers or paths; all u64 values are canonical
/// decimal strings (`retryAfterMs` is a bounded millisecond number).
final class BloodDownloadsBridge: NSObject, FlutterStreamHandler {
  static let methodChannelName = "org.vehicoule/blood_downloads"
  static let eventChannelName = "org.vehicoule/blood_download_events"

  /// Forwards adapter events to the Dart event sink once the bridge exists
  /// (the adapter is constructed before `super.init`, so the closure captures
  /// this box instead of `self`).
  private final class EventBox {
    weak var bridge: BloodDownloadsBridge?
    func emit(_ event: [String: Any]) { bridge?.dispatchEvent(event) }
  }

  private let methodChannel: FlutterMethodChannel
  private let eventChannel: FlutterEventChannel
  private let adapter: BloodDownloadAdapter?
  private var eventBox: EventBox?
  private let lock = NSLock()
  private var eventSink: FlutterEventSink?
  private var released = false

  init(messenger: FlutterBinaryMessenger, adapter: BloodDownloadAdapter? = nil) {
    methodChannel = FlutterMethodChannel(
      name: Self.methodChannelName, binaryMessenger: messenger
    )
    eventChannel = FlutterEventChannel(
      name: Self.eventChannelName, binaryMessenger: messenger
    )
    if let adapter = adapter {
      self.adapter = adapter
    } else if let supportDir = BloodSupportDirectory.resolve() {
      let box = EventBox()
      eventBox = box
      let configuration = BloodDownloadConfiguration(
        supportDir: supportDir,
        resolver: BloodVCPDownloadResolver(),
        eventHandler: { [weak box] event in box?.emit(event) }
      )
      self.adapter = BloodDownloadAdapter(configuration: configuration)
    } else {
      self.adapter = nil
    }
    super.init()
    eventBox?.bridge = self
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
    eventChannel.setStreamHandler(self)
  }

  // MARK: FlutterStreamHandler

  func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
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

  private func dispatchEvent(_ event: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.lock.lock()
      let sink = self.eventSink
      let isReleased = self.released
      self.lock.unlock()
      if !isReleased { sink?(event) }
    }
  }

  // MARK: Method channel

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    lock.lock()
    let isReleased = released
    lock.unlock()
    guard !isReleased else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let adapter = adapter else {
      result(FlutterError(code: "failed", message: "no app support directory", details: nil))
      return
    }
    switch call.method {
    case "startDownload":
      let parsed = Self.parseStartArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any], BloodDownloadError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let args):
          outcome = await adapter.startDownload(
            jobId: args.jobId, attempt: args.attempt, sourceId: args.sourceId,
            pluginId: args.pluginId, providerId: args.providerId,
            providerHandle: args.providerHandle
          )
        }
        Self.reply(result, outcome)
      }
    case "pauseDownload":
      let parsed = Self.parseJobAttemptArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any], BloodDownloadError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let args):
          outcome = await adapter.pauseDownload(jobId: args.jobId, attempt: args.attempt)
        }
        Self.reply(result, outcome)
      }
    case "resumeDownload":
      let parsed = Self.parseResumeArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any], BloodDownloadError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let args):
          outcome = await adapter.resumeDownload(
            jobId: args.jobId, attempt: args.attempt, providerHandle: args.providerHandle
          )
        }
        Self.reply(result, outcome)
      }
    case "cancelDownload":
      let parsed = Self.parseJobAttemptArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any], BloodDownloadError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let args):
          outcome = await adapter.cancelDownload(jobId: args.jobId, attempt: args.attempt)
        }
        Self.reply(result, outcome)
      }
    case "removeDownload":
      let parsed = Self.parseRemoveArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any], BloodDownloadError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let args):
          outcome = await adapter.removeDownload(jobId: args.jobId, sourceId: args.sourceId)
        }
        Self.reply(result, outcome)
      }
    case "listDownloads":
      Task.detached(priority: .userInitiated) {
        let reply = await adapter.listDownloads()
        Self.reply(result, .success(reply))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func reply(
    _ result: @escaping FlutterResult,
    _ outcome: Result<[String: Any], BloodDownloadError>
  ) {
    DispatchQueue.main.async {
      switch outcome {
      case .success(let map):
        result(map)
      case .failure(let error):
        result(FlutterError(code: error.code, message: error.message, details: nil))
      }
    }
  }

  // MARK: Argument parsing (internal for tests)

  struct StartArguments {
    let jobId: String
    let attempt: String
    let sourceId: String
    let pluginId: String
    let providerId: String
    let providerHandle: UInt64
  }

  static func parseStartArguments(
    _ arguments: Any?
  ) -> Result<StartArguments, BloodDownloadError> {
    guard let args = arguments as? [String: Any] else {
      return .failure(.invalidArgs("arguments must be a map"))
    }
    guard let jobId = args["jobId"] as? String, BloodDownloadAdapter.isCanonical(jobId) else {
      return .failure(.invalidArgs("jobId must be a canonical u64 decimal string"))
    }
    guard let attempt = args["attempt"] as? String, BloodDownloadAdapter.isCanonical(attempt) else {
      return .failure(.invalidArgs("attempt must be a canonical u64 decimal string"))
    }
    guard let sourceId = args["sourceId"] as? String, BloodDownloadAdapter.isCanonical(sourceId) else {
      return .failure(.invalidArgs("sourceId must be a canonical u64 decimal string"))
    }
    guard let pluginId = args["pluginId"] as? String,
          BloodDownloadAdapter.isValidCatalogueID(pluginId)
    else {
      return .failure(.invalidArgs("pluginId must be a non-empty string of at most 256 bytes"))
    }
    guard let providerId = args["providerId"] as? String,
          BloodDownloadAdapter.isValidCatalogueID(providerId)
    else {
      return .failure(.invalidArgs("providerId must be a non-empty string of at most 256 bytes"))
    }
    guard let handle = parseProviderHandle(args["providerHandle"]) else {
      return .failure(.invalidArgs("providerHandle must be a non-zero integer"))
    }
    return .success(
      StartArguments(
        jobId: jobId, attempt: attempt, sourceId: sourceId,
        pluginId: pluginId, providerId: providerId, providerHandle: handle
      )
    )
  }

  static func parseJobAttemptArguments(
    _ arguments: Any?
  ) -> Result<(jobId: String, attempt: String), BloodDownloadError> {
    guard let args = arguments as? [String: Any] else {
      return .failure(.invalidArgs("arguments must be a map"))
    }
    guard let jobId = args["jobId"] as? String, BloodDownloadAdapter.isCanonical(jobId) else {
      return .failure(.invalidArgs("jobId must be a canonical u64 decimal string"))
    }
    guard let attempt = args["attempt"] as? String, BloodDownloadAdapter.isCanonical(attempt) else {
      return .failure(.invalidArgs("attempt must be a canonical u64 decimal string"))
    }
    return .success((jobId, attempt))
  }

  static func parseResumeArguments(
    _ arguments: Any?
  ) -> Result<(jobId: String, attempt: String, providerHandle: UInt64?), BloodDownloadError> {
    guard let args = arguments as? [String: Any] else {
      return .failure(.invalidArgs("arguments must be a map"))
    }
    switch parseJobAttemptArguments(arguments) {
    case .failure(let error):
      return .failure(error)
    case .success(let pair):
      // providerHandle is optional: required only when resuming a cold job
      // whose session pointer did not survive the restart.
      if let rawHandle = args["providerHandle"] {
        guard let handle = parseProviderHandle(rawHandle) else {
          return .failure(.invalidArgs("providerHandle must be a non-zero integer"))
        }
        return .success((pair.jobId, pair.attempt, handle))
      }
      return .success((pair.jobId, pair.attempt, nil))
    }
  }

  static func parseRemoveArguments(
    _ arguments: Any?
  ) -> Result<(jobId: String, sourceId: String), BloodDownloadError> {
    guard let args = arguments as? [String: Any] else {
      return .failure(.invalidArgs("arguments must be a map"))
    }
    guard let jobId = args["jobId"] as? String, BloodDownloadAdapter.isCanonical(jobId) else {
      return .failure(.invalidArgs("jobId must be a canonical u64 decimal string"))
    }
    guard let sourceId = args["sourceId"] as? String, BloodDownloadAdapter.isCanonical(sourceId) else {
      return .failure(.invalidArgs("sourceId must be a canonical u64 decimal string"))
    }
    return .success((jobId, sourceId))
  }

  /// Accepts an NSNumber (Dart int) or a canonical decimal string; rejects
  /// zero, negatives and non-canonical spellings.
  static func parseProviderHandle(_ value: Any?) -> UInt64? {
    if let number = value as? NSNumber {
      let raw = number.int64Value
      guard raw > 0 else { return nil }
      return UInt64(raw)
    }
    if let string = value as? String,
       let parsed = BloodLocalFileResolver.parseCanonicalID(string), parsed != 0 {
      return parsed
    }
    return nil
  }

  // MARK: Lifecycle

  func release() {
    lock.lock()
    if released {
      lock.unlock()
      return
    }
    released = true
    eventSink = nil
    lock.unlock()
    adapter?.shutdown()
    methodChannel.setMethodCallHandler(nil)
    eventChannel.setStreamHandler(nil)
  }
}

class MainFlutterWindow: NSWindow {
  private var audioBridge: BloodAudioBridge?
  private var localAudioBridge: BloodLocalAudioBridge?
  private var localFoldersBridge: BloodLocalFoldersBridge?
  private var downloadsBridge: BloodDownloadsBridge?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    audioBridge = BloodAudioBridge(messenger: flutterViewController.engine.binaryMessenger)
    localAudioBridge = BloodLocalAudioBridge(
      messenger: flutterViewController.engine.binaryMessenger,
      window: self
    )
    localFoldersBridge = BloodLocalFoldersBridge(
      messenger: flutterViewController.engine.binaryMessenger,
      window: self
    )
    downloadsBridge = BloodDownloadsBridge(
      messenger: flutterViewController.engine.binaryMessenger
    )

    super.awakeFromNib()
  }

  override func close() {
    audioBridge?.release()
    audioBridge = nil
    localAudioBridge?.release()
    localAudioBridge = nil
    localFoldersBridge?.release()
    localFoldersBridge = nil
    downloadsBridge?.release()
    downloadsBridge = nil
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

  private func doPlay(_ args: [String: Any]?) -> Any {
    // Optional verified local file. A local request resolves strictly under
    // the app-private offline root and never falls back to remote or fixture
    // playback: an unresolvable id rejects the call before any playback
    // state changes.
    var localMediaURL: URL?
    if let rawLocalID = args?["localFileId"] {
      guard let localID = rawLocalID as? String,
            let supportDir = BloodSupportDirectory.resolve(),
            let resolved = BloodLocalFileResolver.resolve(id: localID, supportDir: supportDir)
      else {
        return FlutterError(
          code: "invalid_local_file",
          message: "localFileId must be a canonical u64 decimal string naming a regular owned file under the offline files root",
          details: nil
        )
      }
      localMediaURL = resolved
    }
    let mediaSpec = localMediaURL != nil
      ? (specified: true, url: localMediaURL)
      : resolveMediaURL(from: args)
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

/// Dedicated native host for user-selected single audio import on
/// `org.vehicoule/blood_local_audio`. `pickAudio` takes no arguments and is
/// only meaningful as a direct user action: it presents an open panel,
/// validates the selection with AVFoundation, copies it in bounded chunks off
/// the main thread into the app-private staging area and returns metadata
/// plus the platform SHA-256 digest. Cancel returns null, invalid audio
/// reports `invalid_audio` and any other failure reports `failed`. External
/// paths and URLs never cross the channel; Dart validates and consumes the
/// staging file through `OfflineStore` and deletes it afterwards.
private final class BloodLocalAudioBridge: NSObject {
  static let methodChannelName = "org.vehicoule/blood_local_audio"

  private let methodChannel: FlutterMethodChannel
  private weak var window: NSWindow?
  private var released = false

  init(messenger: FlutterBinaryMessenger, window: NSWindow) {
    methodChannel = FlutterMethodChannel(
      name: BloodLocalAudioBridge.methodChannelName,
      binaryMessenger: messenger
    )
    self.window = window
    super.init()
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self, !self.released else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
  }

  func release() {
    released = true
    methodChannel.setMethodCallHandler(nil)
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "pickAudio" else {
      result(FlutterMethodNotImplemented)
      return
    }
    pickAudio(result: result)
  }

  /// Main thread only: presents the panel as a sheet on the Flutter window.
  private func pickAudio(result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = false
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.audio]

    let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard let self = self else { return }
      guard response == .OK, let sourceURL = panel.url else {
        // User cancelled: null result, no error.
        result(nil)
        return
      }
      self.importPickedAudio(at: sourceURL, result: result)
    }
    if let window = window {
      panel.beginSheetModal(for: window, completionHandler: completion)
    } else {
      completion(panel.runModal())
    }
  }

  private func importPickedAudio(at sourceURL: URL, result: @escaping FlutterResult) {
    guard let supportDir = BloodSupportDirectory.resolve() else {
      result(FlutterError(code: "failed", message: "no app support directory", details: nil))
      return
    }
    Task.detached {
      // Security-scoped access covers validation and the whole copy.
      let accessed = sourceURL.startAccessingSecurityScopedResource()
      defer {
        if accessed { sourceURL.stopAccessingSecurityScopedResource() }
      }
      let outcome = await BloodLocalAudioImport.importAudio(
        sourceURL: sourceURL,
        supportDir: supportDir
      )
      DispatchQueue.main.async {
        switch outcome {
        case .success(let map):
          result(map)
        case .failure(.invalidAudio(let message)):
          result(FlutterError(code: "invalid_audio", message: message, details: nil))
        case .failure(.failed(let message)):
          result(FlutterError(code: "failed", message: message, details: nil))
        case .failure(.cancelled):
          // Unreachable for single picks (no cancellation source is passed).
          result(FlutterError(code: "failed", message: "import cancelled", details: nil))
        }
      }
    }
  }
}

// MARK: - Local folder imports (M6 native adapter)

/// Channel error codes for `org.vehicoule/blood_local_folders`:
/// `invalid_args`, `revoked`, `failed`.
enum BloodLocalFolderError: Error {
  case invalidArgs(String)
  case revoked(String)
  case failed(String)

  var code: String {
    switch self {
    case .invalidArgs: return "invalid_args"
    case .revoked: return "revoked"
    case .failed: return "failed"
    }
  }

  var message: String {
    switch self {
    case .invalidArgs(let message), .revoked(let message), .failed(let message):
      return message
    }
  }
}

/// Legacy scan bounds (mirrors Android `FolderBounds`): BFS depth 32,
/// 4096 directories, 50000 entries, 256 MiB per file (unified with
/// `BloodLocalAudioImport.maxBytes` so staged copies stay publishable).
struct BloodFolderScanLimits {
  var maxDepth = 32
  var maxDirectories = 4096
  var maxEntries = 50_000
  var maxFileBytes: Int64 = 256 * 1024 * 1024
}

/// Outcome of a folder enumeration. The adapter maps these to terminal
/// scan states: `completed` → "completed", `boundExceeded` → "failed"
/// (legacy fails the scan when a traversal bound is hit), `rootUnreadable`
/// → "revoked" (the grant yields no usable tree), `cancelled` → "cancelled".
enum BloodFolderEnumerationOutcome: Equatable {
  case completed
  case cancelled
  case boundExceeded
  case rootUnreadable
}

/// Legacy audio pre-filter (mirrors Android `isAudioDocument`): a MIME type
/// of `audio/*` or `application/ogg` accepts; any other concrete MIME
/// rejects; an absent or `application/octet-stream` MIME falls back to the
/// extension allowlist copied verbatim from `FolderImport.kt`.
enum BloodFolderAudioFilter {
  static let allowedExtensions: Set<String> = [
    "aac", "aif", "aiff", "alac", "amr", "ape", "caf", "dff", "dsf", "flac",
    "m4a", "mid", "midi", "mka", "mp3", "mp4a", "oga", "ogg", "opus", "spx",
    "wav", "wave", "wma", "wv",
  ]

  static func isAudioCandidate(
    name: String, mime: String?, isDirectory: Bool, isVirtual: Bool
  ) -> Bool {
    if isDirectory || isVirtual { return false }
    let normalized = mime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if !normalized.isEmpty {
      if normalized.hasPrefix("audio/") || normalized == "application/ogg" { return true }
      if normalized != "application/octet-stream" { return false }
    }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let dot = trimmed.lastIndex(of: "."),
          dot != trimmed.startIndex,
          dot != trimmed.index(before: trimmed.endIndex)
    else { return false }
    let ext = trimmed[trimmed.index(after: dot)...].lowercased()
    return allowedExtensions.contains(ext)
  }

  /// Derives the MIME type from the file extension via UniformTypeIdentifiers
  /// (the macOS equivalent of the SAF provider MIME on Android).
  static func mimeType(for url: URL) -> String? {
    let ext = url.pathExtension.lowercased()
    guard !ext.isEmpty else { return nil }
    return UTType(filenameExtension: ext)?.preferredMIMEType
  }
}

/// Injectable seam for security-scoped bookmark creation, resolution and
/// access. Production uses App Sandbox security-scoped bookmarks
/// (`.withSecurityScope`); tests inject a path-based fake rooted in temp
/// directories so no real user files or sandbox grants are touched.
protocol BloodFolderBookmarking: AnyObject {
  func makeBookmark(for url: URL) throws -> Data
  /// Returns the resolved directory URL, or nil when the bookmark is
  /// corrupt or unresolvable. Stale-but-resolvable bookmarks still return
  /// a URL; `beginAccessing` is the authoritative validity check.
  func resolve(_ bookmark: Data) -> URL?
  func beginAccessing(_ url: URL) -> Bool
  func endAccessing(_ url: URL)
}

/// Production bookmarking: security-scoped bookmarks under the App Sandbox
/// `user-selected.read-only` entitlement (present in both entitlements files).
final class BloodSecurityScopedFolderBookmarking: BloodFolderBookmarking {
  func makeBookmark(for url: URL) throws -> Data {
    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed { url.stopAccessingSecurityScopedResource() }
    }
    return try url.bookmarkData(
      options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil
    )
  }

  func resolve(_ bookmark: Data) -> URL? {
    var isStale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: bookmark,
        options: .withSecurityScope,
        relativeTo: nil,
        bookmarkDataIsStale: &isStale
      )
    else { return nil }
    return url
  }

  func beginAccessing(_ url: URL) -> Bool {
    url.startAccessingSecurityScopedResource()
  }

  func endAccessing(_ url: URL) {
    url.stopAccessingSecurityScopedResource()
  }
}

/// A resolved folder grant held for the duration of one scan (or one
/// listFolders validation pass). `beginAccess()` must succeed before the
/// root URL is read; `endAccess()` balances it exactly once.
protocol BloodFolderGrantSession: AnyObject {
  var rootURL: URL { get }
  func beginAccess() -> Bool
  func endAccess()
}

/// Injectable grant-store seam. Production persists security-scoped
/// bookmarks at `offline-v1/folders/<folderId>.bookmark` plus backup
/// metadata (title + fingerprint) in `offline-v1/folders/grants.json`;
/// tests use the same file store rooted in a temp directory with a fake
/// bookmarking seam. No path, URI, URL or bookmark byte ever leaves this
/// store across the channel.
protocol BloodFolderGrantStoring: AnyObject {
  /// Creates or refreshes the grant for `folderId` rooted at `url`.
  func store(folderId: String, url: URL, title: String, fingerprint: String) throws
  /// Resolves the stored grant; nil when the bookmark is missing, corrupt
  /// or unresolvable. The returned session has not begun access yet.
  func resolve(folderId: String) -> BloodFolderGrantSession?
  /// Deletes the bookmark file and the grants.json entry. Idempotent.
  func remove(folderId: String) throws
  /// All known folderIds (union of grants.json keys and bookmark files),
  /// sorted ascending by canonical u64 value.
  func folderIDs() -> [String]
  /// Repeat-pick dedup: the folderId whose stored fingerprint matches, if any.
  func folderID(matchingFingerprint fingerprint: String) -> String?
}

/// Backup metadata persisted in `grants.json`. The fingerprint is the
/// SHA-256 of the standardized, symlink-resolved directory path; it never
/// appears in any reply or event map.
struct BloodFolderGrantEntry: Codable {
  var title: String
  var fingerprint: String
}

/// File-backed grant store under `offline-v1/folders`. All writes are
/// atomic (temporary file + fsync + rename over the destination, mirroring
/// `BloodDownloadSidecar`). grants.json is read strictly: entries with
/// non-canonical folderIds, malformed fingerprints or oversized titles are
/// dropped on load.
final class BloodFileFolderGrantStore: BloodFolderGrantStoring {
  private let foldersDir: URL
  private let bookmarking: BloodFolderBookmarking
  private let lock = NSLock()

  init(foldersDir: URL, bookmarking: BloodFolderBookmarking) {
    self.foldersDir = foldersDir
    self.bookmarking = bookmarking
  }

  private func bookmarkURL(_ folderId: String) -> URL {
    foldersDir.appendingPathComponent("\(folderId).bookmark", isDirectory: false)
  }

  private var grantsURL: URL {
    foldersDir.appendingPathComponent("grants.json", isDirectory: false)
  }

  func store(folderId: String, url: URL, title: String, fingerprint: String) throws {
    guard BloodLocalFileResolver.parseCanonicalID(folderId) != nil else {
      throw BloodLocalFolderError.invalidArgs("folderId must be a canonical u64 decimal string")
    }
    let bookmark: Data
    do {
      bookmark = try bookmarking.makeBookmark(for: url)
    } catch {
      throw BloodLocalFolderError.failed("cannot create the folder bookmark")
    }
    try writeAtomically(bookmark, to: bookmarkURL(folderId))
    lock.lock()
    defer { lock.unlock() }
    var grants = loadGrantsLocked()
    grants[folderId] = BloodFolderGrantEntry(title: title, fingerprint: fingerprint)
    try saveGrantsLocked(grants)
  }

  func resolve(folderId: String) -> BloodFolderGrantSession? {
    guard BloodLocalFileResolver.parseCanonicalID(folderId) != nil else { return nil }
    guard let data = try? Data(contentsOf: bookmarkURL(folderId)) else { return nil }
    guard let url = bookmarking.resolve(data) else { return nil }
    return BloodFileGrantSession(rootURL: url, bookmarking: bookmarking)
  }

  func remove(folderId: String) throws {
    guard BloodLocalFileResolver.parseCanonicalID(folderId) != nil else {
      throw BloodLocalFolderError.invalidArgs("folderId must be a canonical u64 decimal string")
    }
    try? FileManager.default.removeItem(at: bookmarkURL(folderId))
    lock.lock()
    defer { lock.unlock() }
    var grants = loadGrantsLocked()
    guard grants.removeValue(forKey: folderId) != nil else { return }
    if grants.isEmpty {
      try? FileManager.default.removeItem(at: grantsURL)
    } else {
      try saveGrantsLocked(grants)
    }
  }

  func folderIDs() -> [String] {
    lock.lock()
    defer { lock.unlock() }
    var ids = Set(loadGrantsLocked().keys)
    if let entries = try? FileManager.default.contentsOfDirectory(
      at: foldersDir, includingPropertiesForKeys: nil
    ) {
      for entry in entries {
        let name = entry.lastPathComponent
        guard name.hasSuffix(".bookmark") else { continue }
        let id = String(name.dropLast(".bookmark".count))
        if BloodLocalFileResolver.parseCanonicalID(id) != nil { ids.insert(id) }
      }
    }
    return ids.sorted { (UInt64($0) ?? 0) < (UInt64($1) ?? 0) }
  }

  func folderID(matchingFingerprint fingerprint: String) -> String? {
    lock.lock()
    defer { lock.unlock() }
    let grants = loadGrantsLocked()
    return grants.keys.sorted { (UInt64($0) ?? 0) < (UInt64($1) ?? 0) }
      .first { grants[$0]?.fingerprint == fingerprint }
  }

  // MARK: grants.json (caller holds `lock`)

  private func loadGrantsLocked() -> [String: BloodFolderGrantEntry] {
    guard let data = try? Data(contentsOf: grantsURL),
          let decoded = try? JSONDecoder().decode(
            [String: BloodFolderGrantEntry].self, from: data
          )
    else { return [:] }
    var grants: [String: BloodFolderGrantEntry] = [:]
    for (folderId, entry) in decoded {
      guard BloodLocalFileResolver.parseCanonicalID(folderId) != nil,
            Self.isValidFingerprint(entry.fingerprint),
            entry.title.utf8.count <= 512
      else { continue }
      grants[folderId] = entry
    }
    return grants
  }

  private func saveGrantsLocked(_ grants: [String: BloodFolderGrantEntry]) throws {
    let data = try JSONEncoder().encode(grants)
    try writeAtomically(data, to: grantsURL)
  }

  static func isValidFingerprint(_ fingerprint: String) -> Bool {
    fingerprint.count == 64
      && fingerprint.allSatisfy { $0.isNumber || ("a"..."f").contains($0) }
  }

  /// Atomic write: temporary file + fsync + rename(2) over the destination
  /// + directory fsync, mirroring `BloodDownloadSidecar.write`.
  private func writeAtomically(_ data: Data, to destination: URL) throws {
    let directory = destination.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      throw BloodLocalFolderError.failed("cannot create the folder grant directory")
    }
    let temporary = directory.appendingPathComponent(
      ".\(destination.lastPathComponent).\(UUID().uuidString).tmp", isDirectory: false
    )
    guard FileManager.default.createFile(atPath: temporary.path, contents: data) else {
      throw BloodLocalFolderError.failed("cannot create the grant temporary file")
    }
    do {
      let handle = try FileHandle(forWritingTo: temporary)
      try handle.synchronize()
      try handle.close()
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw BloodLocalFolderError.failed("cannot flush the grant temporary file")
    }
    if rename(temporary.path, destination.path) != 0 {
      try? FileManager.default.removeItem(at: temporary)
      throw BloodLocalFolderError.failed("cannot commit the grant file")
    }
    BloodDownloadStorage.fsyncDirectory(directory)
  }
}

/// Session returned by `BloodFileFolderGrantStore.resolve`; balances the
/// security-scoped access calls exactly once. Used from a single thread.
final class BloodFileGrantSession: BloodFolderGrantSession {
  let rootURL: URL
  private let bookmarking: BloodFolderBookmarking
  private var accessing = false

  init(rootURL: URL, bookmarking: BloodFolderBookmarking) {
    self.rootURL = rootURL
    self.bookmarking = bookmarking
  }

  func beginAccess() -> Bool {
    let granted = bookmarking.beginAccessing(rootURL)
    accessing = granted
    return granted
  }

  func endAccess() {
    guard accessing else { return }
    accessing = false
    bookmarking.endAccessing(rootURL)
  }
}

/// Injectable folder-picker seam. Production presents an `NSOpenPanel`
/// (`canChooseDirectories`, single selection) as a sheet on the Flutter
/// window; tests inject scripted fakes. Returns nil when the user cancels.
protocol BloodFolderPicking: AnyObject {
  func pickFolder() async -> URL?
}

final class BloodOpenPanelFolderPicker: BloodFolderPicking {
  private weak var window: NSWindow?

  init(window: NSWindow?) {
    self.window = window
  }

  func pickFolder() async -> URL? {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { [weak self] in
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        let completion: (NSApplication.ModalResponse) -> Void = { response in
          guard response == .OK, let url = panel.url else {
            continuation.resume(returning: nil)
            return
          }
          continuation.resume(returning: url)
        }
        if let window = self?.window {
          panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
          completion(panel.runModal())
        }
      }
    }
  }
}

/// Injectable enumerator seam. Production (`BloodFileFolderEnumerator`)
/// walks the tree breadth-first off the main thread with lstat-based node
/// classification: symlinks and other non-regular nodes, hidden entries
/// (dot-names), oversize files and non-audio candidates are skipped without
/// failing the scan; traversal bounds mirror the legacy Android policy.
/// Every non-directory entry examined triggers exactly one callback:
/// `onSkippedFile` or `onCandidate`.
protocol BloodFolderEnumerating: AnyObject {
  func enumerate(
    root: URL,
    limits: BloodFolderScanLimits,
    isCancelled: () -> Bool,
    onSkippedFile: () -> Void,
    onCandidate: (URL) async -> Void
  ) async -> BloodFolderEnumerationOutcome
}

final class BloodFileFolderEnumerator: BloodFolderEnumerating {
  /// Best-effort iCloud dataless (virtual) detection via the private
  /// resource key; unsupported systems simply report not-dataless.
  private static let datalessKey = URLResourceKey(rawValue: "NSURLIsDatalessKey")

  func enumerate(
    root: URL,
    limits: BloodFolderScanLimits,
    isCancelled: () -> Bool,
    onSkippedFile: () -> Void,
    onCandidate: (URL) async -> Void
  ) async -> BloodFolderEnumerationOutcome {
    var queue: [(url: URL, depth: Int)] = [(root, 0)]
    var head = 0
    var directoriesVisited = 0
    var entriesVisited = 0
    while head < queue.count {
      if isCancelled() { return .cancelled }
      let (directory, depth) = queue[head]
      head += 1
      directoriesVisited += 1
      if directoriesVisited > limits.maxDirectories { return .boundExceeded }
      let entries: [URL]
      do {
        entries = try FileManager.default.contentsOfDirectory(
          at: directory, includingPropertiesForKeys: nil
        )
      } catch {
        // An unreadable root means the grant yields no usable tree
        // (revoked); an unreadable subdirectory is skipped without failing
        // the scan (macOS has no SecurityException equivalent to
        // distinguish mid-scan revocation from plain I/O errors).
        if directory == root { return .rootUnreadable }
        continue
      }
      entriesVisited += entries.count
      if entriesVisited > limits.maxEntries { return .boundExceeded }
      for entry in entries {
        if isCancelled() { return .cancelled }
        let name = entry.lastPathComponent
        var info = stat()
        guard lstat(entry.path, &info) == 0 else {
          onSkippedFile()
          continue
        }
        let mode = Int(info.st_mode) & Int(S_IFMT)
        if mode == Int(S_IFDIR) {
          if name.hasPrefix(".") { continue }
          // Legacy policy: exceeding the depth bound fails the scan.
          if depth + 1 > limits.maxDepth { return .boundExceeded }
          queue.append((entry, depth + 1))
          continue
        }
        // Non-directory node: exactly one callback per entry.
        guard mode == Int(S_IFREG) else {
          // Symlinks, fifos and other virtual nodes are never followed.
          onSkippedFile()
          continue
        }
        if name.hasPrefix(".") {
          onSkippedFile()
          continue
        }
        if Int64(info.st_size) > limits.maxFileBytes {
          onSkippedFile()
          continue
        }
        let mime = BloodFolderAudioFilter.mimeType(for: entry)
        guard
          BloodFolderAudioFilter.isAudioCandidate(
            name: name, mime: mime, isDirectory: false, isVirtual: false
          )
        else {
          onSkippedFile()
          continue
        }
        if Self.isDataless(entry) {
          onSkippedFile()
          continue
        }
        await onCandidate(entry)
      }
    }
    return .completed
  }

  private static func isDataless(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [datalessKey]) else { return false }
    return values.allValues[datalessKey] as? Bool ?? false
  }
}

/// Configuration for `BloodLocalFoldersAdapter`, mirroring
/// `BloodDownloadConfiguration`: production wires real seams, tests inject
/// fakes and shrink bounds/thresholds.
struct BloodLocalFoldersConfiguration {
  let supportDir: URL
  let picker: BloodFolderPicking
  let grantStore: BloodFolderGrantStoring
  let enumerator: BloodFolderEnumerating
  /// Event sink for `fileStaged` / `scanProgress` / `scanComplete` maps.
  /// Invoked while the adapter registry lock is held, so it must never call
  /// back into the adapter synchronously (the production bridge dispatches
  /// asynchronously to the main queue; test collectors append under their
  /// own lock).
  let eventHandler: ([String: Any]) -> Void
  var limits = BloodFolderScanLimits()
  var progressThrottleInterval: TimeInterval = 0.5
  var progressThrottleBytes: Int64 = 1024 * 1024
  /// Test seam: invoked on the staging thread after a candidate file has
  /// been copied but before its `fileStaged` event is emitted, so tests can
  /// deterministically cancel or preempt mid-staging.
  var stagingHook: ((URL) async -> Void)?
  var now: () -> Date = { Date() }
}

/// Cancellation flag for one active scan, mirroring
/// `BloodDownloadTransferFlags` (cancel only; folder scans have no pause).
private final class BloodFolderScanFlags {
  private let lock = NSLock()
  private var cancel = false

  func requestCancel() {
    lock.lock()
    cancel = true
    lock.unlock()
  }

  var cancelRequested: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancel
  }
}

/// Live scan counters shared between the scan loop and the cancelling
/// thread (cancelScan/stopFolder read them for the terminal event).
/// Lock ordering rule: the adapter registry lock may be held while taking
/// this lock, never the reverse.
private final class BloodFolderScanProgress {
  private let lock = NSLock()
  private var seen = 0
  var imported = 0
  private var skipped = 0
  private var bytes: Int64 = 0
  private var fatalFailed = false

  struct Snapshot {
    var seen = 0
    var imported = 0
    var skipped = 0
    var bytes: Int64 = 0
    var fatalFailed = false
  }

  func recordSkippedFile() {
    lock.lock()
    seen += 1
    skipped += 1
    lock.unlock()
  }

  func recordCandidateSeen() {
    lock.lock()
    seen += 1
    lock.unlock()
  }

  func recordStaged(size: Int64) {
    lock.lock()
    imported += 1
    bytes += size
    lock.unlock()
  }

  func recordSkippedCandidate() {
    lock.lock()
    skipped += 1
    lock.unlock()
  }

  func recordFatalFailure() {
    lock.lock()
    fatalFailed = true
    lock.unlock()
  }

  var fatalFailedValue: Bool {
    lock.lock()
    defer { lock.unlock() }
    return fatalFailed
  }

  func snapshot() -> Snapshot {
    lock.lock()
    defer { lock.unlock() }
    return Snapshot(
      seen: seen, imported: imported, skipped: skipped, bytes: bytes,
      fatalFailed: fatalFailed
    )
  }
}

/// One active scan registered in the adapter. `partFiles` is guarded by the
/// adapter registry lock (in-flight `.part` URLs harvested on
/// cancel/preempt/stop); everything else is immutable or self-locked.
private final class BloodFolderScanState {
  let folderId: String
  let scanId: String
  let flags = BloodFolderScanFlags()
  let progress = BloodFolderScanProgress()
  var partFiles: [URL] = []

  init(folderId: String, scanId: String) {
    self.folderId = folderId
    self.scanId = scanId
  }
}

/// Native folder-import engine behind `org.vehicoule/blood_local_folders`.
/// Owns the grant store (app-private bookmarks + grants.json), the
/// one-active-scan-per-folder registry with scanId fencing, and the scan
/// loop that stages validated audio into `offline-v1/incoming/<uuid>.part`
/// reusing `BloodLocalAudioImport`. Native only stages; the Dart host
/// publishes through `OfflineStore`. All u64 values cross as canonical
/// decimal strings; replies and events never contain paths, URIs, URLs or
/// bookmark material.
final class BloodLocalFoldersAdapter {
  private let configuration: BloodLocalFoldersConfiguration
  private let lock = NSLock()
  private var activeScans: [String: BloodFolderScanState] = [:]

  init(configuration: BloodLocalFoldersConfiguration) {
    self.configuration = configuration
    try? FileManager.default.createDirectory(
      at: BloodOfflineLayout.folders(in: configuration.supportDir),
      withIntermediateDirectories: true
    )
    try? FileManager.default.createDirectory(
      at: BloodOfflineLayout.incoming(in: configuration.supportDir),
      withIntermediateDirectories: true
    )
  }

  // MARK: Validation helpers

  static func isCanonical(_ value: String) -> Bool {
    BloodLocalFileResolver.parseCanonicalID(value) != nil
  }

  /// SHA-256 of the standardized, symlink-resolved directory path. Kept
  /// only inside the app-private grants.json map for repeat-pick dedup.
  static func fingerprint(for directoryURL: URL) -> String {
    let resolved = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
    let digest = SHA256.hash(data: Data(resolved.path.utf8))
    return BloodDownloadStorage.hexDigest(digest)
  }

  /// Folder title from the last path component (legacy `fallbackFolderTitle`
  /// policy: trimmed, at most 512 bytes, "Folder" when empty).
  static func folderTitle(for directoryURL: URL) -> String {
    let raw = directoryURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
    if raw.isEmpty || raw == "/" { return "Folder" }
    if raw.utf8.count <= 512 { return raw }
    return String(decoding: raw.utf8.prefix(512), as: UTF8.self)
  }

  // MARK: pickFolder

  /// Shows the picker and stores the grant. Repeat picks of an already
  /// granted tree return the existing folderId with state "regranted"
  /// (bookmark refreshed); new trees are stored under the requested
  /// folderId with state "granted". Cancel replies nil.
  func pickFolder(folderId: String) async -> Result<[String: Any]?, BloodLocalFolderError> {
    guard let picked = await configuration.picker.pickFolder() else {
      return .success(nil)
    }
    var info = stat()
    guard lstat(picked.path, &info) == 0, Int(info.st_mode) & Int(S_IFMT) == Int(S_IFDIR) else {
      return .failure(.failed("picked URL is not a directory"))
    }
    let fingerprint = Self.fingerprint(for: picked)
    let title = Self.folderTitle(for: picked)
    do {
      if let existing = configuration.grantStore.folderID(matchingFingerprint: fingerprint) {
        try configuration.grantStore.store(
          folderId: existing, url: picked, title: title, fingerprint: fingerprint
        )
        return .success([
          "folderId": existing, "title": title, "state": "regranted",
        ])
      }
      try configuration.grantStore.store(
        folderId: folderId, url: picked, title: title, fingerprint: fingerprint
      )
      return .success([
        "folderId": folderId, "title": title, "state": "granted",
      ])
    } catch let error as BloodLocalFolderError {
      return .failure(error)
    } catch {
      return .failure(.failed("cannot store the folder grant"))
    }
  }

  // MARK: scanFolder

  /// Registers a new scan on `folderId` (preempting any prior scan on the
  /// same folder), validates the grant and starts the scan loop detached.
  /// Replies `{folderId, scanId, state: "started"}`; a missing/invalid/
  /// revoked grant emits the terminal `scanComplete` "revoked" event and
  /// replies `revoked`.
  func scanFolder(folderId: String, scanId: String) async -> Result<[String: Any], BloodLocalFolderError> {
    let state = BloodFolderScanState(folderId: folderId, scanId: scanId)
    var harvested: [URL] = []
    lock.lock()
    if let prior = activeScans.removeValue(forKey: folderId) {
      prior.flags.requestCancel()
      harvested = prior.partFiles
      prior.partFiles = []
    }
    activeScans[folderId] = state
    lock.unlock()
    deleteFiles(harvested)

    guard let session = configuration.grantStore.resolve(folderId: folderId) else {
      revokeScan(state)
      return .failure(.revoked("no stored grant for this folder"))
    }
    guard session.beginAccess() else {
      revokeScan(state)
      return .failure(.revoked("folder grant is revoked"))
    }
    Task.detached { [weak self] in
      guard let self = self else {
        // The adapter was released before the loop started: balance the
        // security-scope access begun in scanFolder.
        session.endAccess()
        return
      }
      await self.runScan(state: state, session: session)
    }
    return .success(["folderId": folderId, "scanId": scanId, "state": "started"])
  }

  /// Emits the terminal "revoked" event while the scan is still current,
  /// then unregisters it. A scan preempted in the meantime emits nothing.
  private func revokeScan(_ state: BloodFolderScanState) {
    lock.lock()
    if activeScans[state.folderId] === state {
      configuration.eventHandler(
        scanCompleteEvent(state, terminalState: "revoked", state.progress.snapshot())
      )
      activeScans.removeValue(forKey: state.folderId)
    }
    lock.unlock()
  }

  // MARK: cancelScan

  /// Aborts the active scan matching (folderId, scanId): deletes its
  /// in-flight `.part` files and emits the terminal "cancelled" event.
  /// Idempotent: unknown or already-finished scans reply the same map
  /// without emitting anything.
  func cancelScan(folderId: String, scanId: String) async -> [String: Any] {
    var harvested: [URL] = []
    lock.lock()
    if let state = activeScans[folderId], state.scanId == scanId {
      activeScans.removeValue(forKey: folderId)
      state.flags.requestCancel()
      harvested = state.partFiles
      state.partFiles = []
      configuration.eventHandler(
        scanCompleteEvent(state, terminalState: "cancelled", state.progress.snapshot())
      )
    }
    lock.unlock()
    deleteFiles(harvested)
    return ["folderId": folderId, "scanId": scanId, "state": "cancelled"]
  }

  // MARK: stopFolder

  /// Stops any active scan on the folder (terminal "cancelled" for that
  /// scan), deletes the bookmark file and the grants.json entry. Never
  /// deletes published copies or already-announced staged files. Idempotent.
  func stopFolder(folderId: String) async -> Result<[String: Any], BloodLocalFolderError> {
    var harvested: [URL] = []
    lock.lock()
    if let state = activeScans.removeValue(forKey: folderId) {
      state.flags.requestCancel()
      harvested = state.partFiles
      state.partFiles = []
      configuration.eventHandler(
        scanCompleteEvent(state, terminalState: "cancelled", state.progress.snapshot())
      )
    }
    lock.unlock()
    deleteFiles(harvested)
    do {
      try configuration.grantStore.remove(folderId: folderId)
    } catch let error as BloodLocalFolderError {
      return .failure(error)
    } catch {
      return .failure(.failed("cannot remove the folder grant"))
    }
    return .success(["folderId": folderId, "state": "stopped"])
  }

  // MARK: listFolders

  /// Cold-start reconciliation: resolves every stored grant and validates
  /// it with a begin/end security-scope access pass. Missing or corrupt
  /// bookmarks report `grantValid: false`. No paths are exposed.
  func listFolders() async -> [String: Any] {
    var rows: [[String: Any]] = []
    for folderId in configuration.grantStore.folderIDs() {
      var grantValid = false
      if let session = configuration.grantStore.resolve(folderId: folderId) {
        grantValid = session.beginAccess()
        if grantValid { session.endAccess() }
      }
      rows.append(["folderId": folderId, "grantValid": grantValid])
    }
    return ["folders": rows]
  }

  // MARK: Scan loop

  private func runScan(state: BloodFolderScanState, session: BloodFolderGrantSession) async {
    defer { session.endAccess() }
    guard isCurrent(state) else { return }
    let progress = state.progress
    let throttle = BloodDownloadProgressThrottle(
      interval: configuration.progressThrottleInterval,
      byteDelta: configuration.progressThrottleBytes,
      now: configuration.now()
    )
    let outcome = await configuration.enumerator.enumerate(
      root: session.rootURL,
      limits: configuration.limits,
      isCancelled: { [weak self] in self?.scanStopRequested(state) ?? true },
      onSkippedFile: { [weak self] in
        guard let self = self else { return }
        progress.recordSkippedFile()
        self.emitThrottledProgress(state, throttle: throttle)
      },
      onCandidate: { [weak self] url in
        guard let self = self else { return }
        await self.stageCandidate(url, state: state, throttle: throttle)
      }
    )

    // Terminal emission, fenced: a preempted or cancelled scan emits
    // nothing further (the canceller already emitted its terminal event,
    // or preemption silences the stale scan entirely).
    lock.lock()
    guard activeScans[state.folderId] === state else {
      lock.unlock()
      return
    }
    activeScans.removeValue(forKey: state.folderId)
    let snapshot = progress.snapshot()
    let terminalState: String
    if snapshot.fatalFailed {
      terminalState = "failed"
    } else {
      switch outcome {
      case .completed: terminalState = "completed"
      case .boundExceeded: terminalState = "failed"
      case .rootUnreadable: terminalState = "revoked"
      case .cancelled: terminalState = "cancelled"
      }
    }
    configuration.eventHandler(scanCompleteEvent(state, terminalState: terminalState, snapshot))
    lock.unlock()
  }

  /// Stops the enumeration when the scan was cancelled/preempted, is no
  /// longer current, or hit a fatal staging I/O failure.
  private func scanStopRequested(_ state: BloodFolderScanState) -> Bool {
    if state.flags.cancelRequested { return true }
    if state.progress.fatalFailedValue { return true }
    return !isCurrent(state)
  }

  /// Validates and stages one candidate file, then emits `fileStaged`.
  /// Validation failures (invalid audio) are skipped, not scan-fatal;
  /// staging I/O failures fail the scan (legacy policy).
  private func stageCandidate(
    _ url: URL, state: BloodFolderScanState, throttle: BloodDownloadProgressThrottle
  ) async {
    let progress = state.progress
    progress.recordCandidateSeen()
    let fileName = UUID().uuidString.lowercased() + ".part"
    let partURL = BloodOfflineLayout.incoming(in: configuration.supportDir)
      .appendingPathComponent(fileName, isDirectory: false)
    registerPart(partURL, state: state)
    let outcome = await BloodLocalAudioImport.importAudio(
      sourceURL: url,
      supportDir: configuration.supportDir,
      maxBytes: configuration.limits.maxFileBytes,
      stagingFileName: fileName,
      isCancelled: { [weak self] in self?.scanStopRequested(state) ?? true }
    )
    switch outcome {
    case .success(let map):
      await configuration.stagingHook?(partURL)
      let size = (map["size"] as? NSNumber)?.int64Value ?? 0
      let durationMs = (map["durationMs"] as? NSNumber)?.int64Value ?? 0
      let event: [String: Any] = [
        "event": "fileStaged",
        "folderId": state.folderId,
        "scanId": state.scanId,
        "fileName": map["fileName"] as? String ?? fileName,
        "title": map["title"] as? String ?? "",
        "artist": map["artist"] as? String ?? "",
        "album": map["album"] as? String ?? "",
        "durationMs": String(durationMs),
        "size": String(size),
        "sha256": map["sha256"] as? String ?? "",
      ]
      // Emit + unregister atomically under the registry lock so a
      // concurrent cancel either harvests the part before the event (the
      // event is then fenced out) or after it (the host owns the file).
      lock.lock()
      if activeScans[state.folderId] === state {
        configuration.eventHandler(event)
        state.partFiles.removeAll { $0 == partURL }
        progress.recordStaged(size: size)
        lock.unlock()
      } else {
        lock.unlock()
        try? FileManager.default.removeItem(at: partURL)
        progress.recordSkippedCandidate()
      }
    case .failure(.invalidAudio):
      unregisterPart(partURL, state: state)
      progress.recordSkippedCandidate()
    case .failure(.cancelled):
      unregisterPart(partURL, state: state)
    case .failure(.failed):
      unregisterPart(partURL, state: state)
      progress.recordSkippedCandidate()
      progress.recordFatalFailure()
    }
    emitThrottledProgress(state, throttle: throttle)
  }

  // MARK: Event maps

  private func progressEvent(
    _ state: BloodFolderScanState, _ snapshot: BloodFolderScanProgress.Snapshot
  ) -> [String: Any] {
    [
      "event": "scanProgress",
      "folderId": state.folderId,
      "scanId": state.scanId,
      "seen": String(snapshot.seen),
      "imported": String(snapshot.imported),
      "skipped": String(snapshot.skipped),
      "bytes": String(snapshot.bytes),
    ]
  }

  private func scanCompleteEvent(
    _ state: BloodFolderScanState,
    terminalState: String,
    _ snapshot: BloodFolderScanProgress.Snapshot
  ) -> [String: Any] {
    [
      "event": "scanComplete",
      "folderId": state.folderId,
      "scanId": state.scanId,
      "state": terminalState,
      "seen": String(snapshot.seen),
      "imported": String(snapshot.imported),
      "skipped": String(snapshot.skipped),
    ]
  }

  private func emitThrottledProgress(
    _ state: BloodFolderScanState, throttle: BloodDownloadProgressThrottle
  ) {
    let snapshot = state.progress.snapshot()
    guard throttle.shouldEmit(bytes: snapshot.bytes, now: configuration.now()) else { return }
    emitIfCurrent(state, progressEvent(state, snapshot))
  }

  // MARK: Registry fencing

  private func isCurrent(_ state: BloodFolderScanState) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return activeScans[state.folderId] === state
  }

  /// Emits only while the scan is still the registered one for its folder;
  /// stale scanIds emit nothing further. The event handler is invoked under
  /// the registry lock (see `BloodLocalFoldersConfiguration.eventHandler`).
  private func emitIfCurrent(_ state: BloodFolderScanState, _ event: [String: Any]) {
    lock.lock()
    defer { lock.unlock() }
    guard activeScans[state.folderId] === state else { return }
    configuration.eventHandler(event)
  }

  private func registerPart(_ url: URL, state: BloodFolderScanState) {
    lock.lock()
    if activeScans[state.folderId] === state {
      state.partFiles.append(url)
    }
    lock.unlock()
  }

  private func unregisterPart(_ url: URL, state: BloodFolderScanState) {
    lock.lock()
    state.partFiles.removeAll { $0 == url }
    lock.unlock()
  }

  private func deleteFiles(_ urls: [URL]) {
    for url in urls {
      try? FileManager.default.removeItem(at: url)
    }
  }

  // MARK: Lifecycle

  /// Cancels all active scans and deletes their in-flight partials without
  /// emitting events (the bridge is being released).
  func shutdown() {
    var harvested: [URL] = []
    lock.lock()
    for state in activeScans.values {
      state.flags.requestCancel()
      harvested.append(contentsOf: state.partFiles)
      state.partFiles = []
    }
    activeScans.removeAll()
    lock.unlock()
    deleteFiles(harvested)
  }
}

/// Flutter channel glue for local folder imports: method channel
/// `org.vehicoule/blood_local_folders`, event channel
/// `org.vehicoule/blood_local_folder_events`. Registered in
/// `MainFlutterWindow` alongside the local audio bridge and released on
/// window close. Replies and events never contain paths, URIs, URLs or
/// bookmark material; all u64 values are canonical decimal strings.
///
/// Methods: `pickFolder {folderId}` (nil reply = cancelled),
/// `scanFolder {folderId, scanId}`, `cancelScan {folderId, scanId}`,
/// `stopFolder {folderId}`, `listFolders {}`. Events carry an `event` key:
/// `fileStaged`, `scanProgress`, `scanComplete`.
final class BloodLocalFoldersBridge: NSObject, FlutterStreamHandler {
  static let methodChannelName = "org.vehicoule/blood_local_folders"
  static let eventChannelName = "org.vehicoule/blood_local_folder_events"

  /// Forwards adapter events to the Dart event sink once the bridge exists
  /// (the adapter is constructed before `super.init`, so the closure captures
  /// this box instead of `self`).
  private final class EventBox {
    weak var bridge: BloodLocalFoldersBridge?
    func emit(_ event: [String: Any]) { bridge?.dispatchEvent(event) }
  }

  private let methodChannel: FlutterMethodChannel
  private let eventChannel: FlutterEventChannel
  private let adapter: BloodLocalFoldersAdapter?
  private var eventBox: EventBox?
  private let lock = NSLock()
  private var eventSink: FlutterEventSink?
  private var released = false

  init(
    messenger: FlutterBinaryMessenger, window: NSWindow,
    adapter: BloodLocalFoldersAdapter? = nil
  ) {
    methodChannel = FlutterMethodChannel(
      name: Self.methodChannelName, binaryMessenger: messenger
    )
    eventChannel = FlutterEventChannel(
      name: Self.eventChannelName, binaryMessenger: messenger
    )
    if let adapter = adapter {
      self.adapter = adapter
    } else if let supportDir = BloodSupportDirectory.resolve() {
      let box = EventBox()
      eventBox = box
      let configuration = BloodLocalFoldersConfiguration(
        supportDir: supportDir,
        picker: BloodOpenPanelFolderPicker(window: window),
        grantStore: BloodFileFolderGrantStore(
          foldersDir: BloodOfflineLayout.folders(in: supportDir),
          bookmarking: BloodSecurityScopedFolderBookmarking()
        ),
        enumerator: BloodFileFolderEnumerator(),
        eventHandler: { [weak box] event in box?.emit(event) }
      )
      self.adapter = BloodLocalFoldersAdapter(configuration: configuration)
    } else {
      self.adapter = nil
    }
    super.init()
    eventBox?.bridge = self
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handle(call, result: result)
    }
    eventChannel.setStreamHandler(self)
  }

  // MARK: FlutterStreamHandler

  func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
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

  private func dispatchEvent(_ event: [String: Any]) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      self.lock.lock()
      let sink = self.eventSink
      let isReleased = self.released
      self.lock.unlock()
      if !isReleased { sink?(event) }
    }
  }

  // MARK: Method channel

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    lock.lock()
    let isReleased = released
    lock.unlock()
    guard !isReleased else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let adapter = adapter else {
      result(FlutterError(code: "failed", message: "no app support directory", details: nil))
      return
    }
    switch call.method {
    case "pickFolder":
      let parsed = Self.parseFolderArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any]?, BloodLocalFolderError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let folderId): outcome = await adapter.pickFolder(folderId: folderId)
        }
        Self.reply(result, outcome)
      }
    case "scanFolder":
      let parsed = Self.parseScanArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any]?, BloodLocalFolderError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let args):
          outcome = await adapter.scanFolder(folderId: args.folderId, scanId: args.scanId)
            .map { Optional($0) }
        }
        Self.reply(result, outcome)
      }
    case "cancelScan":
      let parsed = Self.parseScanArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any]?, BloodLocalFolderError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let args):
          outcome = .success(
            await adapter.cancelScan(folderId: args.folderId, scanId: args.scanId)
          )
        }
        Self.reply(result, outcome)
      }
    case "stopFolder":
      let parsed = Self.parseFolderArguments(call.arguments)
      Task.detached(priority: .userInitiated) {
        let outcome: Result<[String: Any]?, BloodLocalFolderError>
        switch parsed {
        case .failure(let error): outcome = .failure(error)
        case .success(let folderId):
          outcome = await adapter.stopFolder(folderId: folderId).map { Optional($0) }
        }
        Self.reply(result, outcome)
      }
    case "listFolders":
      Task.detached(priority: .userInitiated) {
        let reply = await adapter.listFolders()
        Self.reply(result, .success(reply))
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func reply(
    _ result: @escaping FlutterResult,
    _ outcome: Result<[String: Any]?, BloodLocalFolderError>
  ) {
    DispatchQueue.main.async {
      switch outcome {
      case .success(let map):
        result(map)
      case .failure(let error):
        result(FlutterError(code: error.code, message: error.message, details: nil))
      }
    }
  }

  // MARK: Argument parsing (internal for tests)

  static func parseFolderArguments(
    _ arguments: Any?
  ) -> Result<String, BloodLocalFolderError> {
    guard let args = arguments as? [String: Any] else {
      return .failure(.invalidArgs("arguments must be a map"))
    }
    guard let folderId = args["folderId"] as? String,
          BloodLocalFoldersAdapter.isCanonical(folderId)
    else {
      return .failure(.invalidArgs("folderId must be a canonical u64 decimal string"))
    }
    return .success(folderId)
  }

  static func parseScanArguments(
    _ arguments: Any?
  ) -> Result<(folderId: String, scanId: String), BloodLocalFolderError> {
    guard let args = arguments as? [String: Any] else {
      return .failure(.invalidArgs("arguments must be a map"))
    }
    guard let folderId = args["folderId"] as? String,
          BloodLocalFoldersAdapter.isCanonical(folderId)
    else {
      return .failure(.invalidArgs("folderId must be a canonical u64 decimal string"))
    }
    guard let scanId = args["scanId"] as? String,
          BloodLocalFoldersAdapter.isCanonical(scanId)
    else {
      return .failure(.invalidArgs("scanId must be a canonical u64 decimal string"))
    }
    return .success((folderId: folderId, scanId: scanId))
  }

  // MARK: Lifecycle

  func release() {
    lock.lock()
    if released {
      lock.unlock()
      return
    }
    released = true
    eventSink = nil
    lock.unlock()
    adapter?.shutdown()
    methodChannel.setMethodCallHandler(nil)
    eventChannel.setStreamHandler(nil)
  }
}
