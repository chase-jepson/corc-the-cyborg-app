import AppKit
import SwiftUI
import XCTest

@testable import SnapshotCore

/// Vibrant sidebar text keeps a raw color that is dark gray in dark mode; capture draws it in the
/// plain label colors instead — and only the plain "lighten or darken" kind, only text.
@MainActor
final class VibrantTextTests: XCTestCase {
  // MARK: Which filters count

  /// Rows of red, green, blue, alpha; five columns each (the last is the bias).
  private func matrix(scale: Float = 1, bias: (Float, Float, Float) = (0.3, 0.3, 0.3), alphaBias: Float = 0) -> [Float] {
    [
      scale, 0, 0, 0, bias.0,
      0, scale, 0, 0, bias.1,
      0, 0, scale, 0, bias.2,
      0, 0, 0, 1, alphaBias,
    ]
  }

  func testTheLabelKindIsIdentityPlusOneBias() {
    XCTAssertEqual(VibrantText.labelStrength(ofMatrix: matrix()), 0.3)
    XCTAssertEqual(VibrantText.labelStrength(ofMatrix: matrix(bias: (-0.4, -0.4, -0.4))), 0.4)
  }

  func testOtherMatricesAreLeftAlone() {
    XCTAssertNil(VibrantText.labelStrength(ofMatrix: matrix(scale: 0.312)), "a highlight's matrix")
    XCTAssertNil(VibrantText.labelStrength(ofMatrix: matrix(bias: (0.3, 0.2, 0.3))), "a tint")
    XCTAssertNil(VibrantText.labelStrength(ofMatrix: matrix(bias: (0, 0, 0))), "no change")
    XCTAssertNil(VibrantText.labelStrength(ofMatrix: matrix(alphaBias: 0.1)), "a fill")
    XCTAssertNil(VibrantText.labelStrength(ofMatrix: Array(matrix().prefix(16))))
  }

  func testTheMatrixIsReadFromAValueOrData() throws {
    let floats = matrix()
    let data = floats.withUnsafeBytes { Data($0) }
    XCTAssertEqual(VibrantText.colorMatrix(data), floats)
    let value = floats.withUnsafeBytes { NSValue(bytes: $0.baseAddress!, objCType: "[20f]") }
    XCTAssertEqual(VibrantText.colorMatrix(value), floats)
    XCTAssertNil(VibrantText.colorMatrix("not a matrix"))
  }

  func testAMatrixIsAppliedToAColor() {
    // The light-mode matrix SwiftUI gave an orange dot in a sidebar.
    let orange: [Float] = [
      0.086, 0.124, 0.223, 0, 0.528,
      0.008, 0.172, 0.173, 0, 0.172,
      0.006, 0.072, 0.206, 0, -0.139,
      0, 0, 0, 1, 0,
    ]
    let result = VibrantText.apply(orange, to: [1, 1, 1, 1])
    XCTAssertEqual(result[0], 0.961, accuracy: 0.001)
    XCTAssertEqual(result[1], 0.525, accuracy: 0.001)
    XCTAssertEqual(result[2], 0.145, accuracy: 0.001)
    XCTAssertEqual(result[3], 1)
    XCTAssertEqual(VibrantText.apply(matrix(bias: (0.9, 0.9, 0.9)), to: [0.5, 0.5, 0.5, 1])[0], 1, "clamped")
  }

  /// A colored shape in a sidebar row (a status dot) came out white: its color lives in the filter.
  func testASidebarDotKeepsItsColor() throws {
    _ = NSApplication.shared
    let window = SnapshotWindow.hosting(
      DotSidebarFixture(), contentSize: NSSize(width: 600, height: 300), scale: 1,
      appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let rep = try XCTUnwrap(NSBitmapImageRep(data: SnapshotCapture.png(of: window).png))
    var orange = 0
    for x in 0..<min(250, rep.pixelsWide) {
      for y in 40..<min(260, rep.pixelsHigh) {
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        if color.redComponent > 0.7, color.blueComponent < 0.45, color.redComponent - color.blueComponent > 0.4 {
          orange += 1
        }
      }
    }
    XCTAssertGreaterThan(orange, 40, "the sidebar's orange dots came out white")
  }

  // MARK: Drawing

  /// The recolored drawing replaces the layer's contents, so it must keep the contents' orientation:
  /// a flipped text layer came out upside down before.
  func testTheRecoloredImageKeepsTheLayersOrientation() throws {
    for isFlipped in [false, true] {
      let layer = CALayer()
      layer.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
      layer.isGeometryFlipped = isFlipped
      layer.contentsScale = 1
      layer.contents = try topHalfImage()
      let image = try XCTUnwrap(VibrantText.image(of: layer, filledWith: .white))
      let rep = NSBitmapImageRep(cgImage: image)
      XCTAssertGreaterThan(rep.colorAt(x: 10, y: 3)?.alphaComponent ?? 0, 0.9, "flipped: \(isFlipped)")
      XCTAssertLessThan(rep.colorAt(x: 10, y: 16)?.alphaComponent ?? 1, 0.1, "flipped: \(isFlipped)")
    }
  }

  /// In dark mode the sidebar's rows must be readable: light text, not the raw dark gray.
  func testDarkSidebarRowsAreLight() throws {
    _ = NSApplication.shared
    let window = SnapshotWindow.hosting(
      DarkSidebarFixture(), contentSize: NSSize(width: 700, height: 420), scale: 1,
      appearance: NSAppearance(named: .darkAqua))
    defer { window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let rep = try XCTUnwrap(NSBitmapImageRep(data: SnapshotCapture.png(of: window).png))
    // The unselected rows, below the selected first row.
    var light = 0
    for x in stride(from: 40, to: 180, by: 2) {
      for y in stride(from: 110, to: 260, by: 2) {
        if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.brightnessComponent > 0.7 { light += 1 }
      }
    }
    XCTAssertGreaterThan(light, 40, "unselected sidebar rows are dark gray on dark gray")
  }

  /// A 20×20 image whose top half (first rows) is opaque white and bottom half clear.
  private func topHalfImage() throws -> CGImage {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(NSColor.white.cgColor)
    // CGContext's origin is bottom left: the top half is y 10...20.
    context.fill(CGRect(x: 0, y: 10, width: 20, height: 10))
    return try XCTUnwrap(context.makeImage())
  }
}

/// Sidebar rows with an orange dot at their trailing edge, like a Waiting mark.
private struct DotSidebarFixture: View {
  @State private var selection: String? = "alpha"

  var body: some View {
    NavigationSplitView {
      List(selection: $selection) {
        Section("Projects") {
          ForEach(["alpha", "beta", "gamma"], id: \.self) { name in
            HStack {
              Label(name, systemImage: "folder")
              Spacer()
              Circle().fill(Color.orange).frame(width: 8, height: 8)
            }
            .tag(name)
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
    } detail: {
      Text("Detail")
    }
  }
}

private struct DarkSidebarFixture: View {
  @State private var selection: String? = "alpha"

  var body: some View {
    NavigationSplitView {
      List(selection: $selection) {
        Section("Projects") {
          ForEach(["alpha", "beta", "gamma", "delta"], id: \.self) { name in
            Label(name, systemImage: "folder").tag(name)
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
    } detail: {
      Text("Detail")
    }
  }
}
