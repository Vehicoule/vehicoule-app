import Cocoa
import CommonCrypto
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
