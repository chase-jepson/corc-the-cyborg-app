import AppKit
import XCTest

@testable import SnapshotCore

/// A capture that failed silently is one flat color; the run must be able to tell.
final class CaptureDetailTests: XCTestCase {
  /// A `size`×`size` white image with a black `mark`×`mark` square in a corner.
  private func image(size: Int, mark: Int) throws -> NSBitmapImageRep {
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: size, height: size).fill()
    NSColor.black.setFill()
    NSRect(x: 0, y: 0, width: mark, height: mark).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
  }

  func testAFlatImageHasNoDetail() throws {
    XCTAssertEqual(CaptureDetail.share(of: try image(size: 90, mark: 0)), 0)
  }

  func testTheShareIsWhatIsNotTheMostCommonColor() throws {
    XCTAssertEqual(CaptureDetail.share(of: try image(size: 90, mark: 45), step: 1), 0.25, accuracy: 0.01)
  }

  func testATinyMarkIsStillBlankAndARealWindowIsNot() throws {
    // One small icon on a flat window, as a blanked capture looks.
    XCTAssertLessThan(CaptureDetail.share(of: try image(size: 300, mark: 12), step: 1), CaptureDetail.blankThreshold)
    // The emptiest real shot measured 0.015.
    XCTAssertGreaterThan(CaptureDetail.share(of: try image(size: 300, mark: 40), step: 1), CaptureDetail.blankThreshold)
  }
}
