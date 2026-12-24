import AppKit
import XCTest

@testable import FileWorkspaceCore

/// Measures the RENDERED pixels, not a computed y: the gutter and the text are each drawn by AppKit
/// into a bitmap, and the lowest inked row of line N's label must match the lowest inked row of line
/// N's text. The harness text is `line N` — no descenders on either side — so the lowest ink row is
/// the baseline.
@MainActor
final class LineNumberBaselineTests: XCTestCase {
  private var harness: GutterHarness!

  override func setUp() async throws {
    harness = GutterHarness(text: GutterHarness.numberedLines(200))
  }

  override func tearDown() async throws {
    harness = nil
  }

  /// Renders `view`'s `rect` and returns the bottom edge (in `view`'s own flipped points) of the
  /// lowest pixel row inside `band` that is at least half as dark as the band's darkest ink, or nil
  /// when the band is blank. Half-dark, not a fixed cutoff, so gray numbers and black text are
  /// measured the same way.
  private func lowestInk(in view: NSView, rect: NSRect, band: ClosedRange<CGFloat>) -> CGFloat? {
    guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
    view.cacheDisplay(in: rect, to: rep)
    let scale = CGFloat(rep.pixelsHigh) / rect.height
    let firstRow = max(0, Int(((band.lowerBound - rect.minY) * scale).rounded(.down)))
    let lastRow = min(
      rep.pixelsHigh - 1, Int(((band.upperBound - rect.minY) * scale).rounded(.up)) - 1)
    guard firstRow <= lastRow else { return nil }

    func luminance(_ column: Int, _ row: Int) -> CGFloat {
      guard let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { return 1 }
      return 0.299 * color.redComponent + 0.587 * color.greenComponent + 0.114 * color.blueComponent
    }
    let darkestPerRow = (firstRow...lastRow).map { row in
      (0..<rep.pixelsWide).map { luminance($0, row) }.min() ?? 1
    }
    guard let ink = darkestPerRow.min(), let paper = darkestPerRow.max(), paper - ink > 0.2 else {
      return nil
    }
    let cutoff = (ink + paper) / 2
    guard let lowest = darkestPerRow.lastIndex(where: { $0 < cutoff }) else { return nil }
    return rect.minY + CGFloat(firstRow + lowest + 1) / scale
  }

  private func assertBaselinesMatch(
    at scrollY: CGFloat, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    harness.scroll(toY: scrollY)
    let ruler = harness.ruler
    let textView = harness.textView
    let labels = harness.visibleLabels().filter {
      $0.lineTop >= 0 && $0.lineTop + $0.lineHeight <= ruler.bounds.maxY
    }
    XCTAssertGreaterThan(
      labels.count, 3, "precondition: several full lines on screen", file: file, line: line)

    let textRect = textView.visibleRect
    let gutterRect = NSRect(
      x: 0, y: 0, width: ruler.ruleThickness, height: ruler.bounds.height)
    for label in labels.prefix(4) {
      let band = label.lineTop...(label.lineTop + label.lineHeight)
      let gutterInk = try XCTUnwrap(
        lowestInk(in: ruler, rect: gutterRect, band: band), "line \(label.number) label drew nothing",
        file: file, line: line)
      let textBand = ruler.convert(
        NSRect(x: 0, y: band.lowerBound, width: 1, height: label.lineHeight), to: textView)
      let textInk = try XCTUnwrap(
        lowestInk(in: textView, rect: textRect, band: textBand.minY...textBand.maxY),
        "line \(label.number) text drew nothing", file: file, line: line)
      let textInkInRuler = ruler.convert(NSPoint(x: 0, y: textInk), from: textView).y
      XCTAssertEqual(
        gutterInk, textInkInRuler, accuracy: 0.5,
        "line \(label.number): the number's baseline must sit on the text's baseline",
        file: file, line: line)
    }
  }

  func testNumbersSitOnTheTextBaselineAtTheTop() throws {
    try assertBaselinesMatch(at: 0)
  }

  func testNumbersSitOnTheTextBaselineAfterAFractionalScroll() throws {
    try assertBaselinesMatch(at: harness.containerTop + 10 * harness.lineHeight + 5)
  }
}
