import AppKit
import XCTest

/// Asset-level checks for the head-only menu bar art. Its shape still needs inspection at native size.
final class MenuBarArtworkTests: XCTestCase {
  private static let assets = CorcPin.root.appendingPathComponent("App/Resources/Assets.xcassets")

  private func bitmap(_ set: String, _ file: String) throws -> NSBitmapImageRep {
    let url = Self.assets.appendingPathComponent("\(set).imageset/\(file)")
    return try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)), file)
  }

  private func colors(_ bitmap: NSBitmapImageRep) -> [NSColor] {
    (0..<bitmap.pixelsHigh).flatMap { y in
      (0..<bitmap.pixelsWide).compactMap { x in bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) }
    }
  }

  func testTheHeadHasTransparentCornersAndAllThreeStylesAtMenuBarSize() throws {
    for set in ["CorcMenuBarColoredHead", "CorcMenuBarBlack", "CorcMenuBarWhite"] {
      for scale in [1, 2] {
        let image = try bitmap(set, "\(set)@\(scale)x.png")
        let width = 24 * scale
        let height = 18 * scale
        XCTAssertEqual(image.pixelsWide, width, set)
        XCTAssertEqual(image.pixelsHigh, height, set)
        for (x, y) in [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)] {
          XCTAssertLessThan(try XCTUnwrap(image.colorAt(x: x, y: y)).alphaComponent, 0.05, "\(set): no plate")
        }
        let visible = colors(image).filter { $0.alphaComponent > 0.5 }
        XCTAssertGreaterThan(visible.count, 20 * scale * scale, "\(set): head is visible")
        if set == "CorcMenuBarColoredHead" {
          XCTAssertTrue(visible.contains {
            let channels = [$0.redComponent, $0.greenComponent, $0.blueComponent]
            return (channels.max() ?? 0) - (channels.min() ?? 0) > 0.18
          }, "head keeps its colors")
        } else {
          XCTAssertLessThan(visible.count, 230 * scale * scale, "\(set): an outline, not a filled silhouette")
          let white = set == "CorcMenuBarWhite"
          XCTAssertTrue(visible.allSatisfy { color in
            let channels = [color.redComponent, color.greenComponent, color.blueComponent]
            return white ? channels.allSatisfy { $0 > 0.85 } : channels.allSatisfy { $0 < 0.15 }
          }, "\(set): monochrome ink")
        }
      }
    }
  }

  func testTheShownIconUsesTheColoredHeadOnBothBarsAndWaitingKeepsItsCue() throws {
    for appearance in ["light", "dark"] {
      for scale in [1, 2] {
        let shown = try bitmap("CorcMenuBar", "CorcMenuBar-\(appearance)@\(scale)x.png")
        let expected = try bitmap("CorcMenuBarColoredHead", "CorcMenuBarColoredHead@\(scale)x.png")
        XCTAssertEqual(shown.representation(using: .png, properties: [:]),
                       expected.representation(using: .png, properties: [:]))
        let waiting = try bitmap("CorcMenuBarWaiting", "CorcMenuBarWaiting-\(appearance)@\(scale)x.png")
        XCTAssertTrue(colors(waiting).contains { $0.alphaComponent > 0.6
          && (0.5...0.75).contains($0.redComponent) && (0.5...0.75).contains($0.greenComponent)
          && (0.25...0.45).contains($0.blueComponent) },
          "colored head on \(appearance) bar")
        XCTAssertTrue(colors(waiting).contains { $0.alphaComponent > 0.6 && $0.redComponent > 0.7
          && $0.greenComponent > 0.3 && $0.greenComponent < 0.75 && $0.blueComponent < 0.3 },
          "waiting cue on \(appearance) bar")
      }
    }
  }
}
