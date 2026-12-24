import Cocoa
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
