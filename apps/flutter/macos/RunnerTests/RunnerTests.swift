import Cocoa
import CommonCrypto
import CryptoKit
import FlutterMacOS
import ImageIO
import MediaPlayer
import XCTest
@testable import vehicoule

private enum ArtworkTestError: Error {
  case imageCreationFailed
}

final class NowPlayingArtworkTests: XCTestCase {
  func testUInt8TypedDataCreatesArtwork() throws {
    let data = try makePNG(width: 64, height: 32)
    let typedData = FlutterStandardTypedData(bytes: data)

    let artwork = try XCTUnwrap(NowPlayingArtwork.makeArtwork(from: typedData))

    XCTAssertEqual(artwork.bounds.size.width, 64)
    XCTAssertEqual(artwork.bounds.size.height, 32)
    let rendered = try XCTUnwrap(artwork.image(at: artwork.bounds.size))
    XCTAssertEqual(rendered.size.width, 64)
    XCTAssertEqual(rendered.size.height, 32)
  }

  func testLargeImageIsDownsampledWithAspectRatioPreserved() throws {
    let data = try makePNG(width: 2048, height: 1024)

    let image = try XCTUnwrap(NowPlayingArtwork.image(from: data))

    XCTAssertEqual(image.size.width, CGFloat(NowPlayingArtwork.maximumDimension))
    XCTAssertEqual(image.size.height, 256)
  }

  func testSmallImageIsNotUpscaled() throws {
    let data = try makePNG(width: 32, height: 16)

    let image = try XCTUnwrap(NowPlayingArtwork.image(from: data))

    XCTAssertEqual(image.size.width, 32)
    XCTAssertEqual(image.size.height, 16)
  }

  func testMissingInvalidWrongTypeAndOversizedBytesAreRejected() throws {
    XCTAssertNil(NowPlayingArtwork.makeArtwork(from: nil))
    XCTAssertNil(NowPlayingArtwork.makeArtwork(from: Data([0, 1, 2, 3])))

    let wrongType = FlutterStandardTypedData(int32: Data([0, 0, 0, 0]))
    XCTAssertNil(NowPlayingArtwork.makeArtwork(from: wrongType))

    let oversized = Data(
      repeating: 0xFF,
      count: NowPlayingArtwork.maximumEncodedByteCount + 1
    )
    XCTAssertNil(NowPlayingArtwork.image(from: oversized))
  }

  func testMetadataChangeKeepsSameArtworkInstance() throws {
    let first = try XCTUnwrap(
      NowPlayingArtwork.makeArtwork(from: try makePNG(width: 64, height: 64))
    )
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: "Before",
      MPMediaItemPropertyArtwork: first,
    ]

    info[MPMediaItemPropertyTitle] = "After"
    NowPlayingArtwork.apply(first, to: &info)

    XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "After")
    let applied = try XCTUnwrap(info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
    XCTAssertTrue(applied === first)
  }

  func testApplyReplacesAndRemovesStaleArtwork() throws {
    let first = try XCTUnwrap(
      NowPlayingArtwork.makeArtwork(from: try makePNG(width: 64, height: 64))
    )
    let second = try XCTUnwrap(
      NowPlayingArtwork.makeArtwork(from: try makePNG(width: 32, height: 32))
    )
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: "Track",
      MPMediaItemPropertyArtwork: first,
    ]

    NowPlayingArtwork.apply(second, to: &info)
    let replacement = try XCTUnwrap(info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
    XCTAssertTrue(replacement === second)
    XCTAssertFalse(replacement === first)

    NowPlayingArtwork.apply(nil, to: &info)
    XCTAssertNil(info[MPMediaItemPropertyArtwork])
    XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Track")
  }

  private func makePNG(width: Int, height: Int) throws -> Data {
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      throw ArtworkTestError.imageCreationFailed
    }
    context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))

    guard let image = context.makeImage() else {
      throw ArtworkTestError.imageCreationFailed
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      data as CFMutableData,
      "public.png" as CFString,
      1,
      nil
    ) else {
      throw ArtworkTestError.imageCreationFailed
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw ArtworkTestError.imageCreationFailed
    }
    return data as Data
  }
}

final class BloodSupportDirectoryTests: XCTestCase {
  func testEnvironmentOverrideWins() {
    let resolved = BloodSupportDirectory.resolve(environment: [
      "VEHICOULE_BLOOD_DATA_DIR": "/tmp/vehicoule-override",
      "HOME": "/Users/ignored",
    ])
    XCTAssertEqual(resolved?.path, "/tmp/vehicoule-override")
  }

  func testDefaultPathDerivesFromHome() {
    let resolved = BloodSupportDirectory.resolve(environment: ["HOME": "/Users/tester"])
    XCTAssertEqual(
      resolved?.path,
      "/Users/tester/Library/Application Support/org.vehicoule.vehicoule"
    )
  }

  func testEmptyOverrideFallsBackToHome() {
    let resolved = BloodSupportDirectory.resolve(environment: [
      "VEHICOULE_BLOOD_DATA_DIR": "",
      "HOME": "/Users/tester",
    ])
    XCTAssertEqual(
      resolved?.path,
      "/Users/tester/Library/Application Support/org.vehicoule.vehicoule"
    )
  }

  func testMissingHomeAndOverrideReturnsNil() {
    XCTAssertNil(BloodSupportDirectory.resolve(environment: [:]))
  }
}

final class BloodLocalFileResolverTests: XCTestCase {
  private var tempDir: URL!
  private var supportDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("BloodLocalFileResolverTests-\(UUID().uuidString)")
    supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
    try FileManager.default.createDirectory(
      at: BloodOfflineLayout.files(in: supportDir),
      withIntermediateDirectories: true
    )
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testCanonicalIDParsing() {
    XCTAssertEqual(BloodLocalFileResolver.parseCanonicalID("0"), 0)
    XCTAssertEqual(BloodLocalFileResolver.parseCanonicalID("42"), 42)
    XCTAssertEqual(
      BloodLocalFileResolver.parseCanonicalID("18446744073709551615"),
      UInt64.max
    )
    for rejected in [
      "", "007", "0 ", "+1", "-1", " 1", "1.0", "1e3", "abc", "0x2A",
      "18446744073709551616", "42\n",
    ] {
      XCTAssertNil(
        BloodLocalFileResolver.parseCanonicalID(rejected),
        "accepted non-canonical id \(rejected)"
      )
    }
  }

  func testResolvesRegularOwnedFile() throws {
    let fileURL = BloodOfflineLayout.files(in: supportDir).appendingPathComponent("42.bin")
    try Data([1, 2, 3]).write(to: fileURL)

    let resolved = BloodLocalFileResolver.resolve(id: "42", supportDir: supportDir)

    XCTAssertEqual(resolved?.standardizedFileURL.path, fileURL.standardizedFileURL.path)
  }

  func testRejectsMissingFile() {
    XCTAssertNil(BloodLocalFileResolver.resolve(id: "43", supportDir: supportDir))
  }

  func testRejectsSymlink() throws {
    let target = tempDir.appendingPathComponent("target.bin")
    try Data([1, 2, 3]).write(to: target)
    let link = BloodOfflineLayout.files(in: supportDir).appendingPathComponent("42.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    XCTAssertNil(BloodLocalFileResolver.resolve(id: "42", supportDir: supportDir))
  }

  func testRejectsDirectory() throws {
    let dir = BloodOfflineLayout.files(in: supportDir).appendingPathComponent("42.bin")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)

    XCTAssertNil(BloodLocalFileResolver.resolve(id: "42", supportDir: supportDir))
  }

  func testRejectsNonCanonicalAndTraversalIDs() throws {
    let fileURL = BloodOfflineLayout.files(in: supportDir).appendingPathComponent("42.bin")
    try Data([1]).write(to: fileURL)

    for rejected in ["042", "+42", "../42", "42/../42", "42.bin", ""] {
      XCTAssertNil(
        BloodLocalFileResolver.resolve(id: rejected, supportDir: supportDir),
        "resolved rejected id \(rejected)"
      )
    }
  }
}

final class BloodLocalAudioImportTests: XCTestCase {
  private var tempDir: URL!
  private var supportDir: URL!
  private var sourceDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("BloodLocalAudioImportTests-\(UUID().uuidString)")
    supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
    sourceDir = tempDir.appendingPathComponent("picked", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempDir)
  }

  func testImportsSyntheticWAVWithMetadataAndDigest() async throws {
    let wav = makeWAV(frameCount: 44_100)
    let sourceURL = sourceDir.appendingPathComponent("synthetic tone.wav")
    try wav.write(to: sourceURL)

    let outcome = await BloodLocalAudioImport.importAudio(
      sourceURL: sourceURL,
      supportDir: supportDir
    )
    let map: [String: Any]
    do {
      map = try outcome.get()
    } catch {
      return XCTFail("import failed: \(error)")
    }

    let fileName = try XCTUnwrap(map["fileName"] as? String)
    XCTAssertTrue(fileName.hasSuffix(".part"))
    XCTAssertFalse(fileName.contains("/"))
    XCTAssertEqual(fileName.count, 36 + ".part".count)

    // The synthetic WAV carries no container metadata: the title falls back
    // to the source basename and artist/album default to empty strings.
    XCTAssertEqual(map["title"] as? String, "synthetic tone.wav")
    XCTAssertEqual(map["artist"] as? String, "")
    XCTAssertEqual(map["album"] as? String, "")

    let durationMs = try XCTUnwrap((map["durationMs"] as? NSNumber)?.int64Value)
    XCTAssertEqual(durationMs, 1_000)
    let size = try XCTUnwrap((map["size"] as? NSNumber)?.int64Value)
    XCTAssertEqual(size, Int64(wav.count))
    XCTAssertEqual(map["sha256"] as? String, sha256Hex(wav))

    // The staging file exists under the app-private incoming directory and
    // matches the reported digest and size.
    let stagingURL = BloodOfflineLayout.incoming(in: supportDir)
      .appendingPathComponent(fileName)
    let staged = try Data(contentsOf: stagingURL)
    XCTAssertEqual(staged.count, wav.count)
    XCTAssertEqual(sha256Hex(staged), map["sha256"] as? String)
  }

  func testRejectsNonAudioSource() async throws {
    let sourceURL = sourceDir.appendingPathComponent("notes.txt")
    try Data("not an audio file".utf8).write(to: sourceURL)

    let outcome = await BloodLocalAudioImport.importAudio(
      sourceURL: sourceURL,
      supportDir: supportDir
    )

    guard case .failure(.invalidAudio) = outcome else {
      return XCTFail("expected invalidAudio, got \(outcome)")
    }
    // No staging file may be left behind.
    let incoming = BloodOfflineLayout.incoming(in: supportDir)
    let leftovers =
      (try? FileManager.default.contentsOfDirectory(
        at: incoming,
        includingPropertiesForKeys: nil
      )) ?? []
    XCTAssertTrue(leftovers.isEmpty)
  }

  func testRejectsDirectorySource() async throws {
    let outcome = await BloodLocalAudioImport.importAudio(
      sourceURL: sourceDir,
      supportDir: supportDir
    )

    guard case .failure(.invalidAudio) = outcome else {
      return XCTFail("expected invalidAudio, got \(outcome)")
    }
  }

  func testRejectsOversizedSource() async throws {
    let sourceURL = sourceDir.appendingPathComponent("oversized.wav")
    XCTAssertTrue(FileManager.default.createFile(atPath: sourceURL.path, contents: nil))
    let handle = try FileHandle(forWritingTo: sourceURL)
    // Sparse truncate: instant, no real bytes written.
    try handle.truncate(atOffset: UInt64(BloodLocalAudioImport.maxBytes) + 1)
    try handle.close()

    let outcome = await BloodLocalAudioImport.importAudio(
      sourceURL: sourceURL,
      supportDir: supportDir
    )

    guard case .failure(.invalidAudio) = outcome else {
      return XCTFail("expected invalidAudio, got \(outcome)")
    }
  }

  // MARK: - Synthetic fixtures

  /// Builds a minimal 16-bit PCM stereo WAV of silence (offline, synthetic).
  private func makeWAV(frameCount: Int, sampleRate: Int = 44_100, channels: Int = 2) -> Data {
    let bitsPerSample = 16
    let blockAlign = channels * bitsPerSample / 8
    let dataSize = frameCount * blockAlign
    var data = Data()
    data.append(contentsOf: Array("RIFF".utf8))
    data.append(contentsOf: uint32LE(UInt32(36 + dataSize)))
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8))
    data.append(contentsOf: uint32LE(16))
    data.append(contentsOf: uint16LE(1))
    data.append(contentsOf: uint16LE(UInt16(channels)))
    data.append(contentsOf: uint32LE(UInt32(sampleRate)))
    data.append(contentsOf: uint32LE(UInt32(sampleRate * blockAlign)))
    data.append(contentsOf: uint16LE(UInt16(blockAlign)))
    data.append(contentsOf: uint16LE(UInt16(bitsPerSample)))
    data.append(contentsOf: Array("data".utf8))
    data.append(contentsOf: uint32LE(UInt32(dataSize)))
    data.append(Data(repeating: 0, count: dataSize))
    return data
  }

  private func uint16LE(_ value: UInt16) -> [UInt8] {
    [UInt8(value & 0xFF), UInt8(value >> 8)]
  }

  private func uint32LE(_ value: UInt32) -> [UInt8] {
    [
      UInt8(value & 0xFF),
      UInt8((value >> 8) & 0xFF),
      UInt8((value >> 16) & 0xFF),
      UInt8(value >> 24),
    ]
  }

  private func sha256Hex(_ data: Data) -> String {
    var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
    data.withUnsafeBytes { raw in
      digest.withUnsafeMutableBytes { mutable in
        _ = CC_SHA256(raw.baseAddress, CC_LONG(data.count), mutable.baseAddress)
      }
    }
    return digest.map { String(format: "%02x", $0) }.joined()
  }
}

// MARK: - Provider download test infrastructure

/// Minimal loopback HTTP/1.1 server for download adapter tests. Binds
/// 127.0.0.1 on an ephemeral port; each accepted connection is served on its
/// own GCD queue. Handlers receive the parsed request and produce a scripted
/// response; a custom `serve` closure replaces the default serve logic for
/// truncation, stalls and drip feeds. Offline, loopback only.
final class BloodDownloadTestServer {
  struct Request {
    let method: String
    let path: String
    let headers: [String: String]  // lowercased keys
  }

  struct Response {
    var status = 200
    var headers: [(String, String)] = []
    var body = Data()
    /// When set, replaces the default serve logic (truncation, stalls, drips).
    var serve: ((Int32, Request) -> Void)?
  }

  enum ServerError: Error {
    case socketFailed
  }

  private let listenerFD: Int32
  private(set) var port: UInt16 = 0
  private let handler: (Request) -> Response
  private let lock = NSLock()
  private var requests: [Request] = []
  private var connectionFDs: [Int32] = []
  private var running = true
  private let acceptQueue = DispatchQueue(label: "BloodDownloadTestServer.accept")

  init(handler: @escaping (Request) -> Response) throws {
    self.handler = handler
    listenerFD = socket(AF_INET, SOCK_STREAM, 0)
    guard listenerFD >= 0 else { throw ServerError.socketFailed }
    var reuse: Int32 = 1
    setsockopt(
      listenerFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size)
    )
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(0).bigEndian
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let bindResult = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
        bind(listenerFD, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0, listen(listenerFD, 16) == 0 else {
      close(listenerFD)
      throw ServerError.socketFailed
    }
    var bound = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &bound) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
        getsockname(listenerFD, socketAddress, &length)
      }
    }
    guard nameResult == 0 else {
      close(listenerFD)
      throw ServerError.socketFailed
    }
    port = UInt16(bigEndian: bound.sin_port)
    acceptQueue.async { self.acceptLoop() }
  }

  func url(_ path: String = "/stream") -> String {
    "http://127.0.0.1:\(port)\(path)"
  }

  var receivedRequests: [Request] {
    lock.lock()
    defer { lock.unlock() }
    return requests
  }

  func stop() {
    lock.lock()
    running = false
    let fds = connectionFDs
    lock.unlock()
    shutdown(listenerFD, SHUT_RDWR)
    close(listenerFD)
    // Shut down (not close) connection sockets: the serving queues close
    // them in their defers, so no double close can occur.
    for fd in fds {
      shutdown(fd, SHUT_RDWR)
    }
  }

  static func writeAll(fd: Int32, data: Data) {
    data.withUnsafeBytes { raw in
      guard var pointer = raw.baseAddress else { return }
      var remaining = data.count
      while remaining > 0 {
        let written = send(fd, pointer, remaining, 0)
        if written <= 0 { return }
        pointer += written
        remaining -= written
      }
    }
  }

  private func acceptLoop() {
    while true {
      lock.lock()
      let isRunning = running
      lock.unlock()
      guard isRunning else { break }
      var address = sockaddr_in()
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let fd = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
          accept(listenerFD, socketAddress, &length)
        }
      }
      if fd < 0 {
        lock.lock()
        let isRunning = running
        lock.unlock()
        if !isRunning { break }
        continue
      }
      lock.lock()
      connectionFDs.append(fd)
      lock.unlock()
      DispatchQueue.global(qos: .userInitiated).async { self.serveConnection(fd) }
    }
  }

  private func serveConnection(_ fd: Int32) {
    defer {
      lock.lock()
      connectionFDs.removeAll { $0 == fd }
      lock.unlock()
      close(fd)
    }
    // Read the request header block (bounded to 64 KiB).
    var buffer = Data()
    let terminator = Data("\r\n\r\n".utf8)
    var headerEnd: Int?
    while buffer.count < 65_536 {
      var temp = [UInt8](repeating: 0, count: 4096)
      let count = temp.withUnsafeMutableBytes { raw in
        recv(fd, raw.baseAddress, raw.count, 0)
      }
      if count <= 0 { return }
      buffer.append(contentsOf: temp[0..<count])
      if let range = buffer.range(of: terminator) {
        headerEnd = range.lowerBound
        break
      }
    }
    guard let end = headerEnd,
          let headerText = String(data: buffer.subdata(in: 0..<end), encoding: .utf8)
    else { return }
    var lines = headerText.components(separatedBy: "\r\n")
    let requestLine = lines.removeFirst()
    let parts = requestLine.split(separator: " ")
    guard parts.count >= 2 else { return }
    var headers: [String: String] = [:]
    for line in lines {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers[key] = value
    }
    let request = Request(method: String(parts[0]), path: String(parts[1]), headers: headers)
    lock.lock()
    requests.append(request)
    lock.unlock()
    let response = handler(request)
    if let serve = response.serve {
      serve(fd, request)
      return
    }
    serveDefault(fd: fd, response: response)
  }

  private func serveDefault(fd: Int32, response: Response) {
    var head = "HTTP/1.1 \(response.status) \(Self.reasonPhrase(response.status))\r\n"
    var hasContentLength = false
    for (key, value) in response.headers {
      if key.lowercased() == "content-length" { hasContentLength = true }
      head += "\(key): \(value)\r\n"
    }
    if !hasContentLength {
      head += "Content-Length: \(response.body.count)\r\n"
    }
    head += "Connection: close\r\n\r\n"
    var packet = Data(head.utf8)
    packet.append(response.body)
    Self.writeAll(fd: fd, data: packet)
  }

  private static func reasonPhrase(_ status: Int) -> String {
    switch status {
    case 200: return "OK"
    case 206: return "Partial Content"
    case 403: return "Forbidden"
    case 416: return "Range Not Satisfiable"
    case 429: return "Too Many Requests"
    case 500: return "Internal Server Error"
    default: return "Status"
    }
  }
}

/// Scripted resolver fake: counts calls and delegates to a closure so tests
/// can return fresh, expired, invalid or failing streams per call.
final class FakeDownloadResolver: BloodDownloadResolving {
  private let lock = NSLock()
  private let handler: (UInt64, String, String) -> Result<BloodResolvedStream, BloodDownloadResolveError>
  private var calls = 0

  init(
    handler: @escaping (UInt64, String, String) -> Result<BloodResolvedStream, BloodDownloadResolveError>
  ) {
    self.handler = handler
  }

  func resolvePlaybackURL(
    handle: UInt64,
    pluginId: String,
    providerId: String
  ) -> Result<BloodResolvedStream, BloodDownloadResolveError> {
    lock.lock()
    calls += 1
    lock.unlock()
    return handler(handle, pluginId, providerId)
  }

  var callCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return calls
  }
}

/// Thread-safe event collector with async polling waits.
final class BloodDownloadEventCollector {
  private let lock = NSLock()
  private var events: [[String: Any]] = []

  func emit(_ event: [String: Any]) {
    lock.lock()
    events.append(event)
    lock.unlock()
  }

  var snapshot: [[String: Any]] {
    lock.lock()
    defer { lock.unlock() }
    return events
  }

  func events(action: String, jobId: String? = nil) -> [[String: Any]] {
    lock.lock()
    defer { lock.unlock() }
    return events.filter {
      ($0["action"] as? String) == action
        && (jobId == nil || ($0["jobId"] as? String) == jobId)
    }
  }

  func waitFor(action: String, jobId: String? = nil, timeout: TimeInterval = 15) async -> [String: Any]? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let found = events(action: action, jobId: jobId).first {
        return found
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return events(action: action, jobId: jobId).first
  }
}

// MARK: - Provider download adapter tests

final class BloodDownloadAdapterTests: XCTestCase {
  private var tempDir: URL!
  private var supportDir: URL!
  private var servers: [BloodDownloadTestServer] = []

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("BloodDownloadAdapterTests-\(UUID().uuidString)")
    supportDir = tempDir.appendingPathComponent("support", isDirectory: true)
    try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    for server in servers { server.stop() }
    servers.removeAll()
    try? FileManager.default.removeItem(at: tempDir)
  }

    // MARK: Helpers

  private func makeServer(
    _ handler: @escaping (BloodDownloadTestServer.Request) -> BloodDownloadTestServer.Response
  ) throws -> BloodDownloadTestServer {
    let server = try BloodDownloadTestServer(handler: handler)
    servers.append(server)
    return server
  }

  private func makeAdapter(
    resolver: BloodDownloadResolving,
    collector: BloodDownloadEventCollector,
    configure: (inout BloodDownloadConfiguration) -> Void = { _ in }
  ) -> BloodDownloadAdapter {
    var configuration = BloodDownloadConfiguration(
      supportDir: supportDir,
      resolver: resolver,
      eventHandler: { collector.emit($0) }
    )
    configuration.allowLoopbackHTTP = true
    configuration.requestTimeout = 5
    configuration.resourceTimeout = 60
    configure(&configuration)
    return BloodDownloadAdapter(configuration: configuration)
  }

  private func makeResolver(
    url: String,
    mime: String = "audio/mpeg",
    expiresAtMs: UInt64? = nil
  ) -> FakeDownloadResolver {
    FakeDownloadResolver { _, _, _ in
      .success(BloodResolvedStream(url: url, mime: mime, expiresAtMs: expiresAtMs, headers: [:]))
    }
  }

  /// Deterministic synthetic payload (first byte is 7, never 0xFF).
  private func makeBody(_ count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
  }

  private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func downloadsDir() -> URL {
    BloodOfflineLayout.downloads(in: supportDir)
  }

  private func filesDir() -> URL {
    BloodOfflineLayout.files(in: supportDir)
  }

  private func writeSidecar(
    jobId: String,
    sourceId: String,
    state: String,
    bytes: Int64,
    totalBytes: Int64? = nil,
    sha256: String? = nil
  ) throws {
    let metadata = BloodDownloadSidecar.Metadata(
      jobId: jobId,
      sourceId: sourceId,
      pluginId: "org.example.plugin",
      providerId: "provider",
      state: state,
      bytes: bytes,
      totalBytes: totalBytes,
      sha256: sha256
    )
    try BloodDownloadSidecar.write(metadata, in: downloadsDir())
  }

  private func seedPartial(jobId: String, sourceId: String, data: Data) throws {
    try FileManager.default.createDirectory(at: downloadsDir(), withIntermediateDirectories: true)
    try data.write(to: BloodDownloadSidecar.partURL(jobId: jobId, in: downloadsDir()))
    try writeSidecar(jobId: jobId, sourceId: sourceId, state: "paused", bytes: Int64(data.count))
  }

  private func startJob(
    _ adapter: BloodDownloadAdapter,
    jobId: String = "1",
    attempt: String = "1",
    sourceId: String = "100",
    providerId: String = "provider"
  ) async -> Result<[String: Any], BloodDownloadError> {
    await adapter.startDownload(
      jobId: jobId,
      attempt: attempt,
      sourceId: sourceId,
      pluginId: "org.example.plugin",
      providerId: providerId,
      providerHandle: 42
    )
  }

  /// Serves the full body on plain requests and honors `Range: bytes=N-` with
  /// an exact Content-Range 206 slice.
  private func rangeAwareHandler(
    fullBody: Data, drip: Bool = false
  ) -> (BloodDownloadTestServer.Request) -> BloodDownloadTestServer.Response {
    { request in
      if let range = request.headers["range"], range.hasPrefix("bytes=") {
        let spec = range.dropFirst("bytes=".count)
        let start = Int(spec.split(separator: "-")[0]) ?? 0
        let slice = fullBody.subdata(in: start..<fullBody.count)
        return BloodDownloadTestServer.Response(
          status: 206,
          headers: [
            ("Content-Range", "bytes \(start)-\(fullBody.count - 1)/\(fullBody.count)"),
          ],
          body: slice
        )
      }
      var response = BloodDownloadTestServer.Response(status: 200, body: fullBody)
      if drip {
        response.serve = self.dripServe(fullBody)
      }
      return response
    }
  }

  private func dripServe(
    _ body: Data, chunk: Int = 16 * 1024, delayMicros: UInt32 = 20_000
  ) -> (Int32, BloodDownloadTestServer.Request) -> Void {
    { fd, _ in
      let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
      BloodDownloadTestServer.writeAll(fd: fd, data: Data(head.utf8))
      var offset = 0
      while offset < body.count {
        let end = min(offset + chunk, body.count)
        BloodDownloadTestServer.writeAll(fd: fd, data: body.subdata(in: offset..<end))
        offset = end
        usleep(delayMicros)
      }
    }
  }

  /// Waits on a semaphore on a GCD queue so async tests can block on
  /// worker-thread seams without starving the cooperative pool (DispatchSemaphore.wait
  /// is unavailable from asynchronous contexts); false on timeout.
  private func waitSemaphore(
    _ semaphore: DispatchSemaphore, timeout: TimeInterval = 15
  ) async -> Bool {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let acquired = semaphore.wait(timeout: .now() + timeout) == .success
        continuation.resume(returning: acquired)
      }
    }
  }

  // MARK: Full download, verification, publication

  func testFullDownloadPublishesVerifiedFile() async throws {
    let body = makeBody(256 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)

    let start = await startJob(adapter)
    guard case .success(let reply) = start else {
      return XCTFail("start failed: \(start)")
    }
    XCTAssertEqual(reply["jobId"] as? String, "1")
    XCTAssertEqual(reply["state"] as? String, "downloading")
    XCTAssertEqual(reply["bytes"] as? String, "0")
    XCTAssertTrue(Set(reply.keys).isSubset(of: ["jobId", "state", "bytes"]))

    let complete = await collector.waitFor(action: "complete", jobId: "1")
    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(complete)
    XCTAssertNotNil(verified)
    XCTAssertEqual(verified?["bytes"] as? String, String(body.count))
    XCTAssertEqual(verified?["totalBytes"] as? String, String(body.count))
    XCTAssertEqual(verified?["attempt"] as? String, "1")

    // complete fires before verified.
    let actions = collector.snapshot.compactMap { $0["action"] as? String }
    XCTAssertLessThan(
      actions.firstIndex(of: "complete") ?? Int.max,
      actions.firstIndex(of: "verified") ?? Int.max
    )

    // No URL, header or path crosses any event or reply map.
    let allowedEventKeys: Set<String> = [
      "jobId", "attempt", "action", "bytes", "totalBytes", "error", "retryAfterMs",
    ]
    for event in collector.snapshot {
      XCTAssertTrue(Set(event.keys).isSubset(of: allowedEventKeys), "unexpected keys: \(event)")
      for value in event.values {
        if let string = value as? String {
          XCTAssertFalse(string.contains("http"), "event leaked a URL: \(event)")
          XCTAssertFalse(string.contains("/"), "event leaked a path: \(event)")
        }
      }
    }

    // Atomic publication into files/<sourceId>.bin with matching digest.
    let published = filesDir().appendingPathComponent("100.bin")
    let publishedData = try Data(contentsOf: published)
    XCTAssertEqual(publishedData, body)
    XCTAssertEqual(sha256Hex(publishedData), sha256Hex(body))

    // Staging is gone; the sidecar records the published measurement.
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())))
    let sidecar = BloodDownloadSidecar.read(jobId: "1", in: downloadsDir())
    XCTAssertEqual(sidecar?.state, "published")
    XCTAssertEqual(sidecar?.sha256, sha256Hex(body))
    XCTAssertEqual(sidecar?.bytes, Int64(body.count))
    XCTAssertEqual(sidecar?.sourceId, "100")
  }

  // MARK: Range resume

  func testRangeResumeWithExactContentRange() async throws {
    let body = makeBody(128 * 1024)
    let half = body.count / 2
    try seedPartial(jobId: "1", sourceId: "100", data: body.subdata(in: 0..<half))

    let server = try makeServer(rangeAwareHandler(fullBody: body))
    let collector = BloodDownloadEventCollector()
    let resolver = makeResolver(url: server.url())
    // Cold start: a fresh adapter with an empty live registry.
    let adapter = makeAdapter(resolver: resolver, collector: collector)

    let resume = await adapter.resumeDownload(jobId: "1", attempt: "2", providerHandle: 42)
    guard case .success(let reply) = resume else {
      return XCTFail("resume failed: \(resume)")
    }
    XCTAssertEqual(reply["state"] as? String, "downloading")
    XCTAssertEqual(reply["bytes"] as? String, String(half))

    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)
    XCTAssertEqual(try Data(contentsOf: filesDir().appendingPathComponent("100.bin")), body)

    // Exactly one request, carrying the Range header from the partial size,
    // and one fresh resolution inside the resumed attempt.
    XCTAssertEqual(server.receivedRequests.count, 1)
    XCTAssertEqual(server.receivedRequests[0].headers["range"], "bytes=\(half)-")
    XCTAssertEqual(resolver.callCount, 1)

    let resumed = await collector.waitFor(action: "resumed", jobId: "1")
    XCTAssertEqual(resumed?["attempt"] as? String, "2")
    XCTAssertEqual(resumed?["bytes"] as? String, String(half))
  }

  func testRangeIgnoredRestartsFromZero() async throws {
    let body = makeBody(128 * 1024)
    let half = body.count / 2
    try seedPartial(jobId: "1", sourceId: "100", data: body.subdata(in: 0..<half))

    // The server ignores the Range header and answers 200 with the full body.
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)

    let resume = await adapter.resumeDownload(jobId: "1", attempt: "2", providerHandle: 42)
    guard case .success = resume else { return XCTFail("resume failed: \(resume)") }

    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)
    // The partial was discarded and the full object restarted from zero
    // within the same response.
    XCTAssertEqual(try Data(contentsOf: filesDir().appendingPathComponent("100.bin")), body)
    XCTAssertEqual(server.receivedRequests.count, 1)
    XCTAssertEqual(server.receivedRequests[0].headers["range"], "bytes=\(half)-")
  }

  func testContentRangeMismatchRestartsFromZero() async throws {
    let body = makeBody(128 * 1024)
    let half = body.count / 2
    try seedPartial(jobId: "1", sourceId: "100", data: body.subdata(in: 0..<half))

    // First request (with Range) gets a 206 whose Content-Range start does
    // NOT match the partial; the follow-up request without Range gets 200.
    let server = try makeServer { request in
      if request.headers["range"] != nil {
        return BloodDownloadTestServer.Response(
          status: 206,
          headers: [("Content-Range", "bytes 0-\(body.count - 1)/\(body.count)")],
          body: body
        )
      }
      return BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)

    let resume = await adapter.resumeDownload(jobId: "1", attempt: "2", providerHandle: 42)
    guard case .success = resume else { return XCTFail("resume failed: \(resume)") }

    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)
    XCTAssertEqual(try Data(contentsOf: filesDir().appendingPathComponent("100.bin")), body)
    XCTAssertEqual(server.receivedRequests.count, 2)
    XCTAssertEqual(server.receivedRequests[0].headers["range"], "bytes=\(half)-")
    XCTAssertNil(server.receivedRequests[1].headers["range"])
  }

  // MARK: Failure semantics

  func testTruncatedBodyFailsWithoutPublication() async throws {
    let body = makeBody(64 * 1024)
    let server = try makeServer { _ in
      var response = BloodDownloadTestServer.Response(status: 200)
      response.serve = { fd, _ in
        // Announce more bytes than are sent, then close the connection.
        let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count + 100)\r\nConnection: close\r\n\r\n"
        BloodDownloadTestServer.writeAll(fd: fd, data: Data(head.utf8))
        BloodDownloadTestServer.writeAll(fd: fd, data: body)
      }
      return response
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1")
    XCTAssertNotNil(failed)
    let error = failed?["error"] as? String
    XCTAssertTrue(error == "truncated" || error == "transfer_error", "unexpected error: \(error ?? "nil")")

    // No publication; the partial is kept for a same-object Range resume.
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    let partSize = BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir()))
    XCTAssertEqual(partSize, Int64(body.count))
    XCTAssertEqual(BloodDownloadSidecar.read(jobId: "1", in: downloadsDir())?.state, "paused")
  }

  func test403ReresolveOnceThenFails() async throws {
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 403)
    }
    let collector = BloodDownloadEventCollector()
    let resolver = makeResolver(url: server.url())
    let adapter = makeAdapter(resolver: resolver, collector: collector)

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1")
    XCTAssertEqual(failed?["error"] as? String, "access_denied")
    // One in-attempt re-resolve + retry, then failure: 2 resolves, 2 requests.
    XCTAssertEqual(resolver.callCount, 2)
    XCTAssertEqual(server.receivedRequests.count, 2)
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
  }

  func test403ReresolveThenSucceeds() async throws {
    let body = makeBody(32 * 1024)
    var requestCount = 0
    let lock = NSLock()
    let server = try makeServer { _ in
      lock.lock()
      requestCount += 1
      let current = requestCount
      lock.unlock()
      if current == 1 {
        return BloodDownloadTestServer.Response(status: 403)
      }
      return BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let resolver = makeResolver(url: server.url())
    let adapter = makeAdapter(resolver: resolver, collector: collector)

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)
    XCTAssertEqual(resolver.callCount, 2)
    XCTAssertEqual(server.receivedRequests.count, 2)
    XCTAssertEqual(try Data(contentsOf: filesDir().appendingPathComponent("100.bin")), body)
  }

  func test429PausesWithBoundedRetryAfter() async throws {
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(
        status: 429, headers: [("Retry-After", "2")]
      )
    }
    let clampServer = try makeServer { _ in
      BloodDownloadTestServer.Response(
        status: 429, headers: [("Retry-After", "999")]
      )
    }
    let collector = BloodDownloadEventCollector()
    // Route by providerId so one adapter serves both jobs.
    let resolver = FakeDownloadResolver { _, _, providerId in
      let url = providerId == "clamp" ? clampServer.url() : server.url()
      return .success(BloodResolvedStream(url: url, mime: "audio/mpeg", expiresAtMs: nil, headers: [:]))
    }
    let adapter = makeAdapter(resolver: resolver, collector: collector)

    let start = await startJob(adapter, jobId: "1", sourceId: "100", providerId: "normal")
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let paused = await collector.waitFor(action: "paused", jobId: "1")
    XCTAssertEqual(paused?["error"] as? String, "rate_limited")
    XCTAssertEqual(paused?["retryAfterMs"] as? NSNumber, NSNumber(value: 2000))

    // No automatic retry loop.
    try? await Task.sleep(nanoseconds: 400_000_000)
    XCTAssertEqual(server.receivedRequests.count, 1)

    // Retry-After is bounded to the configured maximum (60 s default).
    let clampStart = await startJob(adapter, jobId: "2", sourceId: "200", providerId: "clamp")
    guard case .success = clampStart else { return XCTFail("clamp start failed: \(clampStart)") }
    let clampPaused = await collector.waitFor(action: "paused", jobId: "2")
    XCTAssertEqual(clampPaused?["retryAfterMs"] as? NSNumber, NSNumber(value: 60_000))
  }

  func testExpiredURLRefusedBeforeBytes() async throws {
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: self.makeBody(1024))
    }
    let collector = BloodDownloadEventCollector()
    let expired = UInt64(Date().timeIntervalSince1970 * 1000) - 1_000
    let resolver = makeResolver(url: server.url(), expiresAtMs: expired)
    let adapter = makeAdapter(resolver: resolver, collector: collector)

    let start = await startJob(adapter)
    guard case .failure(.unsupportedStream) = start else {
      return XCTFail("expected unsupportedStream, got \(start)")
    }
    // One in-attempt re-resolve, then refusal; zero bytes, zero requests.
    XCTAssertEqual(resolver.callCount, 2)
    XCTAssertTrue(server.receivedRequests.isEmpty)
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())))
    XCTAssertTrue(collector.snapshot.isEmpty)
  }

  func testInvalidStreamVariantsRefused() async throws {
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: self.makeBody(1024))
    }
    let variants: [(url: String, mime: String)] = [
      ("http://example.com/stream", "audio/mpeg"),       // non-loopback plain HTTP
      ("ftp://127.0.0.1/stream", "audio/mpeg"),           // non-HTTP scheme
      (server.url(), "video/mp4"),                        // non-audio MIME
      (server.url(), "application/vnd.apple.mpegurl"),    // segmented playlist
      (server.url(), "audio/mpegurl"),                    // segmented playlist
    ]
    for (index, variant) in variants.enumerated() {
      let collector = BloodDownloadEventCollector()
      let resolver = makeResolver(url: variant.url, mime: variant.mime)
      let adapter = makeAdapter(resolver: resolver, collector: collector)
      let start = await startJob(adapter, jobId: String(index + 1), sourceId: String(100 + index))
      guard case .failure(.unsupportedStream) = start else {
        return XCTFail("variant \(variant) expected unsupportedStream, got \(start)")
      }
      XCTAssertEqual(resolver.callCount, 2, "variant \(variant)")
    }
    XCTAssertTrue(server.receivedRequests.isEmpty)
  }

  func testDigestMismatchDeletesStagingAndSkipsPublish() async throws {
    let body = makeBody(64 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.prePublishHook = { url in
        // Tamper with the staged bytes between transfer and verification.
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        try? handle.seek(toOffset: 0)
        try? handle.write(contentsOf: Data([0xFF]))
        try? handle.close()
      }
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1")
    XCTAssertEqual(failed?["error"] as? String, "digest_mismatch")
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())))
    XCTAssertNil(BloodDownloadSidecar.read(jobId: "1", in: downloadsDir()))
    XCTAssertTrue(collector.events(action: "complete").isEmpty)
    XCTAssertTrue(collector.events(action: "verified").isEmpty)
  }

  func testExclusivePublishCollisionKeepsExistingFile() async throws {
    let body = makeBody(64 * 1024)
    try FileManager.default.createDirectory(at: filesDir(), withIntermediateDirectories: true)
    let existing = Data("existing publisher".utf8)
    try existing.write(to: filesDir().appendingPathComponent("100.bin"))

    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1")
    XCTAssertEqual(failed?["error"] as? String, "publish_conflict")
    // The concurrent publisher keeps its file; the duplicate staging copy is
    // discarded instead of overwriting.
    XCTAssertEqual(try Data(contentsOf: filesDir().appendingPathComponent("100.bin")), existing)
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())))
  }

  func testPublishIOErrorFailsConsistentlyWithoutPausedState() async throws {
    let body = makeBody(64 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.prePublishHook = { _ in
        // Force the exclusive rename to fail with errno != EEXIST: replace
        // the files directory with a regular file so the target path's
        // parent is not a directory (ENOTDIR).
        let files = self.filesDir()
        try? FileManager.default.removeItem(at: files)
        FileManager.default.createFile(atPath: files.path, contents: Data([0x7F]))
      }
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1")
    XCTAssertEqual(failed?["error"] as? String, "publish_failed")
    XCTAssertTrue(collector.events(action: "complete", jobId: "1").isEmpty)
    XCTAssertTrue(collector.events(action: "verified", jobId: "1").isEmpty)
    XCTAssertTrue(collector.events(action: "paused", jobId: "1").isEmpty)
    // Nothing is published and the staging copy is discarded.
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    XCTAssertNil(
      BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir()))
    )
    // The sidecar records the failure, not a paused state.
    XCTAssertEqual(BloodDownloadSidecar.read(jobId: "1", in: downloadsDir())?.state, "failed")
    // The registry agrees: failed, not paused (pause on a terminal job is a
    // read-only state probe).
    let probe = await adapter.pauseDownload(jobId: "1", attempt: "1")
    guard case .success(let reply) = probe else { return XCTFail("probe failed: \(probe)") }
    XCTAssertEqual(reply["state"] as? String, "failed")
  }

  // MARK: Cancel, pause/resume, remove

  func testCancelDeletesStaging() async throws {
    let body = makeBody(512 * 1024)
    let server = try makeServer(rangeAwareHandler(fullBody: body, drip: true))
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.progressThrottleInterval = 0.01
      $0.progressThrottleBytes = 1
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    // Wait until at least one chunk has landed.
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      let progress = collector.events(action: "progress", jobId: "1")
      if progress.contains(where: { ($0["bytes"] as? String) != "0" }) { break }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }

    let cancel = await adapter.cancelDownload(jobId: "1", attempt: "1")
    guard case .success(let reply) = cancel else { return XCTFail("cancel failed: \(cancel)") }
    XCTAssertEqual(reply["state"] as? String, "cancelled")

    let cancelled = await collector.waitFor(action: "cancelled", jobId: "1")
    XCTAssertNotNil(cancelled)
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())))
    XCTAssertNil(BloodDownloadSidecar.read(jobId: "1", in: downloadsDir()))
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))

    // Idempotent: a second cancel still succeeds.
    let again = await adapter.cancelDownload(jobId: "1", attempt: "1")
    guard case .success = again else { return XCTFail("second cancel failed: \(again)") }
  }

  func testPauseResumeKeepsPartialAndReresolves() async throws {
    let body = makeBody(512 * 1024)
    let server = try makeServer(rangeAwareHandler(fullBody: body, drip: true))
    let collector = BloodDownloadEventCollector()
    let resolver = makeResolver(url: server.url())
    let adapter = makeAdapter(resolver: resolver, collector: collector) {
      $0.progressThrottleInterval = 0.01
      $0.progressThrottleBytes = 1
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      let progress = collector.events(action: "progress", jobId: "1")
      if progress.contains(where: { ($0["bytes"] as? String) != "0" }) { break }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }

    let pause = await adapter.pauseDownload(jobId: "1", attempt: "1")
    guard case .success(let reply) = pause else { return XCTFail("pause failed: \(pause)") }
    XCTAssertEqual(reply["state"] as? String, "paused")
    let pausedBytes = Int64(reply["bytes"] as? String ?? "0") ?? 0
    XCTAssertGreaterThan(pausedBytes, 0)
    XCTAssertLessThan(pausedBytes, Int64(body.count))

    let paused = await collector.waitFor(action: "paused", jobId: "1")
    XCTAssertNotNil(paused)
    // The partial is kept on disk with exactly the reported size.
    XCTAssertEqual(
      BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())),
      pausedBytes
    )
    XCTAssertEqual(resolver.callCount, 1)

    // Resume with a fresh attempt serial re-resolves and Range-resumes.
    let resume = await adapter.resumeDownload(jobId: "1", attempt: "2", providerHandle: nil)
    guard case .success = resume else { return XCTFail("resume failed: \(resume)") }

    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)
    XCTAssertEqual(try Data(contentsOf: filesDir().appendingPathComponent("100.bin")), body)
    XCTAssertEqual(resolver.callCount, 2)
    XCTAssertEqual(server.receivedRequests.count, 2)
    XCTAssertEqual(server.receivedRequests[1].headers["range"], "bytes=\(pausedBytes)-")
  }

  func testRemoveDeletesPublishedAndStaging() async throws {
    let body = makeBody(32 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)

    let start = await startJob(adapter, jobId: "1", sourceId: "100")
    guard case .success = start else { return XCTFail("start failed: \(start)") }
    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)

    let remove = await adapter.removeDownload(jobId: "1", sourceId: "100")
    guard case .success(let reply) = remove else { return XCTFail("remove failed: \(remove)") }
    XCTAssertEqual(reply["state"] as? String, "removed")
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    XCTAssertNil(BloodDownloadSidecar.read(jobId: "1", in: downloadsDir()))

    // Idempotent.
    let again = await adapter.removeDownload(jobId: "1", sourceId: "100")
    guard case .success = again else { return XCTFail("second remove failed: \(again)") }

    // Removing a cold paused job deletes its staging partial and sidecar.
    try seedPartial(jobId: "2", sourceId: "200", data: body.subdata(in: 0..<100))
    let coldAdapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)
    let coldRemove = await coldAdapter.removeDownload(jobId: "2", sourceId: "200")
    guard case .success = coldRemove else { return XCTFail("cold remove failed: \(coldRemove)") }
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "2", in: downloadsDir())))
    XCTAssertNil(BloodDownloadSidecar.read(jobId: "2", in: downloadsDir()))
  }

  func testRemovePreservesUnrelatedPublishedFileWithoutBinding() async throws {
    let body = makeBody(32 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector)

    // An unrelated valid file at files/<sourceId>.bin (e.g. a local import)
    // must survive a remove that no registry job or sidecar ties to it.
    try FileManager.default.createDirectory(at: filesDir(), withIntermediateDirectories: true)
    let unrelated = Data("local import bytes".utf8)
    let unrelatedURL = filesDir().appendingPathComponent("777.bin")
    try unrelated.write(to: unrelatedURL)

    // Unknown job with no sidecar: nothing ties jobId 999 to sourceId 777.
    let wrongRemove = await adapter.removeDownload(jobId: "999", sourceId: "777")
    guard case .success = wrongRemove else { return XCTFail("remove failed: \(wrongRemove)") }
    XCTAssertEqual(try Data(contentsOf: unrelatedURL), unrelated)

    // A live job tied to another source: an untied remove still preserves
    // the unrelated file (and the job's own published copy).
    let start = await startJob(adapter, jobId: "1", sourceId: "100")
    guard case .success = start else { return XCTFail("start failed: \(start)") }
    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)

    let mismatched = await adapter.removeDownload(jobId: "1", sourceId: "777")
    guard case .success = mismatched else { return XCTFail("remove failed: \(mismatched)") }
    XCTAssertEqual(try Data(contentsOf: unrelatedURL), unrelated)
    XCTAssertNotNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))

    // The tied remove deletes the job's own published copy and still
    // preserves the unrelated file.
    let tied = await adapter.removeDownload(jobId: "1", sourceId: "100")
    guard case .success = tied else { return XCTFail("remove failed: \(tied)") }
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    XCTAssertEqual(try Data(contentsOf: unrelatedURL), unrelated)
  }

  // MARK: Verify-window cancel/pause fencing

  func testCancelDuringVerifyWindowDoesNotPublish() async throws {
    let body = makeBody(64 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let hookEntered = DispatchSemaphore(value: 0)
    let releaseHook = DispatchSemaphore(value: 0)
    let cancelRecorded = DispatchSemaphore(value: 0)
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.prePublishHook = { _ in
        hookEntered.signal()
        releaseHook.wait()
      }
      $0.transferFlagsObserver = { cancelRecorded.signal() }
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    // Block until the worker is inside the verify window, then trigger the
    // cancel; the flags observer confirms the request was recorded before
    // the hook is released, so the cancel deterministically wins.
    let entered = await waitSemaphore(hookEntered)
    XCTAssertTrue(entered)
    let cancelTask = Task { await adapter.cancelDownload(jobId: "1", attempt: "1") }
    let recorded = await waitSemaphore(cancelRecorded)
    XCTAssertTrue(recorded)
    releaseHook.signal()

    let cancel = await cancelTask.value
    guard case .success(let reply) = cancel else { return XCTFail("cancel failed: \(cancel)") }
    XCTAssertEqual(reply["state"] as? String, "cancelled")

    let cancelled = await collector.waitFor(action: "cancelled", jobId: "1")
    XCTAssertNotNil(cancelled)
    XCTAssertTrue(collector.events(action: "complete", jobId: "1").isEmpty)
    XCTAssertTrue(collector.events(action: "verified", jobId: "1").isEmpty)
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    XCTAssertNil(
      BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir()))
    )
    XCTAssertNil(BloodDownloadSidecar.read(jobId: "1", in: downloadsDir()))
    // The registry reflects the cancellation, not a publication (pause on a
    // terminal job is a read-only state probe).
    let probe = await adapter.pauseDownload(jobId: "1", attempt: "1")
    guard case .success(let probeReply) = probe else { return XCTFail("probe failed: \(probe)") }
    XCTAssertEqual(probeReply["state"] as? String, "cancelled")
  }

  func testPauseDuringVerifyWindowKeepsStagedPartialWithoutPublishing() async throws {
    let body = makeBody(64 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let hookEntered = DispatchSemaphore(value: 0)
    let releaseHook = DispatchSemaphore(value: 0)
    let pauseRecorded = DispatchSemaphore(value: 0)
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.prePublishHook = { _ in
        hookEntered.signal()
        releaseHook.wait()
      }
      $0.transferFlagsObserver = { pauseRecorded.signal() }
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let entered = await waitSemaphore(hookEntered)
    XCTAssertTrue(entered)
    let pauseTask = Task { await adapter.pauseDownload(jobId: "1", attempt: "1") }
    let recorded = await waitSemaphore(pauseRecorded)
    XCTAssertTrue(recorded)
    releaseHook.signal()

    let pause = await pauseTask.value
    guard case .success(let reply) = pause else { return XCTFail("pause failed: \(pause)") }
    XCTAssertEqual(reply["state"] as? String, "paused")
    XCTAssertEqual(reply["bytes"] as? String, String(body.count))

    let paused = await collector.waitFor(action: "paused", jobId: "1")
    XCTAssertNotNil(paused)
    XCTAssertTrue(collector.events(action: "complete", jobId: "1").isEmpty)
    XCTAssertTrue(collector.events(action: "verified", jobId: "1").isEmpty)
    // Nothing is published; the staged partial is kept at the verified size.
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    XCTAssertEqual(
      BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())),
      Int64(body.count)
    )
    let sidecar = BloodDownloadSidecar.read(jobId: "1", in: downloadsDir())
    XCTAssertEqual(sidecar?.state, "paused")
    XCTAssertEqual(sidecar?.bytes, Int64(body.count))
  }

  // MARK: Cold-start reconciliation

  func testColdStartListDownloadsReconciles() async throws {
    let bodyA = makeBody(4096)
    let bodyB = makeBody(2048)
    let bodyC = makeBody(1024)
    let half = bodyA.count / 2

    // (a) Resumable paused partial with sidecar.
    try seedPartial(jobId: "1", sourceId: "100", data: bodyA.subdata(in: 0..<half))
    // (b) Intact published copy with sidecar.
    try FileManager.default.createDirectory(at: filesDir(), withIntermediateDirectories: true)
    try bodyB.write(to: filesDir().appendingPathComponent("200.bin"))
    try writeSidecar(
      jobId: "2", sourceId: "200", state: "published",
      bytes: Int64(bodyB.count), totalBytes: Int64(bodyB.count), sha256: sha256Hex(bodyB)
    )
    // (c) Tampered published copy: sidecar digest of the original bytes.
    try bodyC.write(to: filesDir().appendingPathComponent("300.bin"))
    try writeSidecar(
      jobId: "3", sourceId: "300", state: "published",
      bytes: Int64(bodyC.count), sha256: sha256Hex(bodyC)
    )
    do {
      let handle = try FileHandle(forWritingTo: filesDir().appendingPathComponent("300.bin"))
      try handle.seek(toOffset: 0)
      try handle.write(contentsOf: Data([0xFF]))
      try handle.close()
    }
    // (d) Published sidecar whose file is missing.
    try writeSidecar(
      jobId: "4", sourceId: "400", state: "published", bytes: 10, sha256: "deadbeef"
    )
    // (e) Orphaned partial without a sidecar.
    try Data([1, 2, 3]).write(to: BloodDownloadSidecar.partURL(jobId: "9", in: downloadsDir()))

    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: "http://127.0.0.1:1/unused"), collector: collector)
    let reply = await adapter.listDownloads()
    guard let rows = reply["downloads"] as? [[String: Any]] else {
      return XCTFail("listDownloads reply missing rows: \(reply)")
    }
    var byJob: [String: [String: Any]] = [:]
    for row in rows {
      if let jobId = row["jobId"] as? String { byJob[jobId] = row }
    }

    XCTAssertEqual(byJob["1"]?["state"] as? String, "paused")
    XCTAssertEqual(byJob["1"]?["sourceId"] as? String, "100")
    XCTAssertEqual(byJob["1"]?["bytes"] as? String, String(half))

    XCTAssertEqual(byJob["2"]?["state"] as? String, "published")
    XCTAssertEqual(byJob["2"]?["sha256"] as? String, sha256Hex(bodyB))
    XCTAssertEqual(byJob["2"]?["bytes"] as? String, String(bodyB.count))

    XCTAssertEqual(byJob["3"]?["state"] as? String, "revoked")
    XCTAssertEqual(byJob["3"]?["error"] as? String, "tampered")

    XCTAssertEqual(byJob["4"]?["state"] as? String, "revoked")
    XCTAssertEqual(byJob["4"]?["error"] as? String, "missing")

    // The orphaned partial of an unknown job is deleted and not reported.
    XCTAssertNil(byJob["9"])
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "9", in: downloadsDir())))
  }

  // MARK: Quota and caps

  func testQuotaExceededMidTransferKeepsPartial() async throws {
    let body = makeBody(2000)
    try FileManager.default.createDirectory(at: filesDir(), withIntermediateDirectories: true)
    try Data(repeating: 0xAB, count: 500).write(to: filesDir().appendingPathComponent("500.bin"))

    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.quotaBytes = 1000
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1")
    XCTAssertEqual(failed?["error"] as? String, "quota_exceeded")
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    // Quota failures keep the partial (space may be freed); cap failures do not.
    XCTAssertNotNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())))
    XCTAssertEqual(BloodDownloadSidecar.read(jobId: "1", in: downloadsDir())?.state, "paused")
  }

  func testQuotaExceededBeforeBytes() async throws {
    try FileManager.default.createDirectory(at: filesDir(), withIntermediateDirectories: true)
    try Data(repeating: 0xAB, count: 500).write(to: filesDir().appendingPathComponent("500.bin"))

    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: self.makeBody(100))
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.quotaBytes = 100
    }

    let start = await startJob(adapter)
    guard case .failure(.quotaExceeded) = start else {
      return XCTFail("expected quotaExceeded, got \(start)")
    }
    XCTAssertTrue(server.receivedRequests.isEmpty)
  }

  func testFileCapExceededDeletesPartial() async throws {
    let body = makeBody(5000)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.maxFileBytes = 1000
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1")
    XCTAssertEqual(failed?["error"] as? String, "quota_exceeded")
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
    // The object can never fit the cap: the partial is deleted.
    XCTAssertNil(BloodDownloadStorage.fileSize(BloodDownloadSidecar.partURL(jobId: "1", in: downloadsDir())))
  }

  // MARK: Argument validation

  func testInvalidArgumentsAndStaleAttempt() async throws {
    // Bridge-level parsing.
    XCTAssertTrue(BloodDownloadsBridge.parseStartArguments(nil).isFailure)
    var args: [String: Any] = [
      "jobId": "007", "attempt": "1", "sourceId": "100",
      "pluginId": "org.example.plugin", "providerId": "provider",
      "providerHandle": NSNumber(value: 42),
    ]
    XCTAssertTrue(BloodDownloadsBridge.parseStartArguments(args).isFailure)
    args["jobId"] = "1"
    args["providerHandle"] = NSNumber(value: 0)
    XCTAssertTrue(BloodDownloadsBridge.parseStartArguments(args).isFailure)
    args["providerHandle"] = "0"
    XCTAssertTrue(BloodDownloadsBridge.parseStartArguments(args).isFailure)
    args["providerHandle"] = NSNumber(value: 42)
    guard case .success(let parsed) = BloodDownloadsBridge.parseStartArguments(args) else {
      return XCTFail("valid start arguments rejected")
    }
    XCTAssertEqual(parsed.providerHandle, 42)
    args["providerHandle"] = "42"
    guard case .success(let parsedString) = BloodDownloadsBridge.parseStartArguments(args) else {
      return XCTFail("string providerHandle rejected")
    }
    XCTAssertEqual(parsedString.providerHandle, 42)
    args["pluginId"] = ""
    XCTAssertTrue(BloodDownloadsBridge.parseStartArguments(args).isFailure)

    XCTAssertTrue(
      BloodDownloadsBridge.parseJobAttemptArguments(["jobId": "1", "attempt": "1.0"]).isFailure
    )
    XCTAssertTrue(
      BloodDownloadsBridge.parseRemoveArguments(["jobId": "1", "sourceId": "../42"]).isFailure
    )
    XCTAssertTrue(BloodDownloadsBridge.parseProviderHandle(NSNumber(value: -5)) == nil)

    // Adapter-level validation.
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(
      resolver: makeResolver(url: "http://127.0.0.1:1/unused"), collector: collector
    )
    let badID = await adapter.startDownload(
      jobId: "007", attempt: "1", sourceId: "100",
      pluginId: "org.example.plugin", providerId: "provider", providerHandle: 42
    )
    XCTAssertTrue(badID.isFailure)

    // Stale attempt fencing on a live job.
    let body = makeBody(512 * 1024)
    let server = try makeServer(rangeAwareHandler(fullBody: body, drip: true))
    let liveCollector = BloodDownloadEventCollector()
    let liveAdapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: liveCollector) {
      $0.progressThrottleInterval = 0.01
      $0.progressThrottleBytes = 1
    }
    let start = await startJob(liveAdapter, jobId: "5", attempt: "1", sourceId: "500")
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let stalePause = await liveAdapter.pauseDownload(jobId: "5", attempt: "9")
    XCTAssertTrue(stalePause.isFailure)
    let staleCancel = await liveAdapter.cancelDownload(jobId: "5", attempt: "9")
    XCTAssertTrue(staleCancel.isFailure)

    // A second start on an active job is refused.
    let duplicate = await startJob(liveAdapter, jobId: "5", attempt: "2", sourceId: "500")
    XCTAssertTrue(duplicate.isFailure)

    let cancel = await liveAdapter.cancelDownload(jobId: "5", attempt: "1")
    XCTAssertTrue(cancel.isSuccess)
  }

  // MARK: Resolver integration seam

  func testResolverSeamUnavailableAndPayloadParsing() throws {
    // The production dylib is not staged in the test environment: the seam
    // must fail cleanly as `unavailable` rather than crash or hang.
    let resolver = BloodVCPDownloadResolver(
      libraryPath: "/nonexistent/libvehicoule_providers.dylib",
      searchFallbackPaths: false,
      environment: [:]
    )
    guard case .failure(.unavailable) = resolver.resolvePlaybackURL(
      handle: 1, pluginId: "org.example.plugin", providerId: "provider"
    ) else {
      return XCTFail("expected unavailable resolver")
    }
    guard case .failure(.invalidArguments) = resolver.resolvePlaybackURL(
      handle: 0, pluginId: "org.example.plugin", providerId: "provider"
    ) else {
      return XCTFail("expected invalidArguments for zero handle")
    }

    // Payload parsing at the seam boundary.
    let payload = Data(
      "{\"url\":\"https://cdn.example.com/x\",\"mime\":\"audio/mp4\",\"expires_at\":1893456000000,\"headers\":{\"Authorization\":\"Bearer t\"}}".utf8
    )
    guard case .success(let stream) = BloodVCPDownloadResolver.parseResolvePayload(payload) else {
      return XCTFail("valid payload rejected")
    }
    XCTAssertEqual(stream.url, "https://cdn.example.com/x")
    XCTAssertEqual(stream.mime, "audio/mp4")
    XCTAssertEqual(stream.expiresAtMs, 1_893_456_000_000)
    XCTAssertEqual(stream.headers["Authorization"], "Bearer t")

    XCTAssertTrue(BloodVCPDownloadResolver.parseResolvePayload(Data("not json".utf8)).isFailure)
    XCTAssertTrue(
      BloodVCPDownloadResolver.parseResolvePayload(Data("{\"mime\":\"audio/mp4\"}".utf8)).isFailure
    )

    // Library location: explicit path wins; missing paths are skipped.
    let existing = tempDir.appendingPathComponent("libvehicoule_providers.dylib")
    try Data([0x7F]).write(to: existing)
    XCTAssertEqual(
      BloodVCPDownloadResolver.locateLibrary(
        explicitPath: existing.path, searchFallbackPaths: false, environment: [:]
      ),
      existing.path
    )
    XCTAssertNil(
      BloodVCPDownloadResolver.locateLibrary(
        explicitPath: "/nonexistent.dylib", searchFallbackPaths: false, environment: [:]
      )
    )
  }

  // MARK: Timeouts and throttling

  func testStalledServerTimesOut() async throws {
    let server = try makeServer { _ in
      var response = BloodDownloadTestServer.Response(status: 200)
      response.serve = { _, _ in sleep(5) }  // accept, then never respond
      return response
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      $0.requestTimeout = 0.5
      $0.resourceTimeout = 10
    }

    let startedAt = Date()
    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }

    let failed = await collector.waitFor(action: "failed", jobId: "1", timeout: 10)
    XCTAssertNotNil(failed)
    XCTAssertEqual(failed?["error"] as? String, "transfer_error")
    XCTAssertLessThan(Date().timeIntervalSince(startedAt), 5.0)
    XCTAssertNil(BloodDownloadStorage.fileSize(filesDir().appendingPathComponent("100.bin")))
  }

  func testProgressThrottling() async throws {
    let body = makeBody(4 * 1024 * 1024)
    let server = try makeServer { _ in
      BloodDownloadTestServer.Response(status: 200, body: body)
    }
    let collector = BloodDownloadEventCollector()
    let adapter = makeAdapter(resolver: makeResolver(url: server.url()), collector: collector) {
      // Byte-delta throttle only: one event per MiB at most.
      $0.progressThrottleInterval = 3600
      $0.progressThrottleBytes = 1024 * 1024
    }

    let start = await startJob(adapter)
    guard case .success = start else { return XCTFail("start failed: \(start)") }
    let verified = await collector.waitFor(action: "verified", jobId: "1")
    XCTAssertNotNil(verified)

    let progress = collector.events(action: "progress", jobId: "1")
    XCTAssertGreaterThanOrEqual(progress.count, 1)
    XCTAssertLessThanOrEqual(progress.count, 8)
    XCTAssertEqual(progress.last?["bytes"] as? String, String(body.count))
  }
}

private extension Result {
  var isSuccess: Bool {
    if case .success = self { return true }
    return false
  }

  var isFailure: Bool {
    if case .failure = self { return true }
    return false
  }
}
