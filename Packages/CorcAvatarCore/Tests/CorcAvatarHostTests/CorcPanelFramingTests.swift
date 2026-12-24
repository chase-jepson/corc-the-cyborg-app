import AppKit
import WebKit
import XCTest

@testable import CorcAvatarHost

/// The WKWebView framing check of plan §4.6 in the panel's REAL sizes (Small 64, Medium 100, Large 150 points
/// high, at the page's 1664:1199): the host sits in a real `CorcPanelContentView` inside a real `CorcPanelWindow`,
/// off screen, and no frame of the three reaching animations touches the web view's edge.
///
/// The snapshot is taken at four times the view's pixel density: at Small (89 by 64 points) tiny-hop's headroom
/// is under one pixel (3 px of 400 at the design size is 0.5 pt at 64), so a 1x snapshot cannot tell "not clipped"
/// from "paints the edge pixel".
@MainActor
final class CorcPanelFramingTests: CorcWebHostTestCase {
  private static let density = 4

  private func dense(_ view: WKWebView) async throws -> CorcPixels {
    let configuration = WKSnapshotConfiguration()
    configuration.snapshotWidth = NSNumber(value: Double(view.bounds.width) * Double(Self.density))
    let image = try await view.takeSnapshot(configuration: configuration)
    return try CorcPixels(image: image, width: Int(view.bounds.width) * Self.density, height: Int(view.bounds.height) * Self.density)
  }

  func testNoFrameOfWaveArmStretchOrTinyHopClipsAtTheThreePanelSizes() async throws {
    for height in [64, 100, 150] {
      let size = CorcPanelLayout.avatarSize(height: height)
      let host = CorcWebHost(assets: .load(), frame: CGRect(origin: .zero, size: size), testScripts: [Self.framePump]) { [unowned self] in
        self.events.append($0)
      }
      let content = CorcPanelContentView(avatarView: host.webView, bubbleView: NSView(), avatarHeight: height)
      let panel = CorcPanelWindow(contentView: content)
      panel.setFrame(CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: content.preferredSize), display: false)
      content.layoutSubtreeIfNeeded()
      XCTAssertEqual(host.webView.frame.size, size, "\(height) pt: the web view has the panel's avatar size")
      host.load()
      try await waitUntil("\(height) pt: ready") { self.events.contains { if case .ready = $0 { true } else { false } } }
      var thinnest = Int.max
      for name in ["wave", "arm-stretch", "tiny-hop"] {
        _ = try await host.evaluateForResult("CorcBridge.play('\(name)')")
        let duration = try await number(host, "CorcBridge.state().duration")
        var ms = 0.0
        while ms <= duration {
          _ = try await host.evaluateForResult("CorcBridge.seek(\(ms))")
          let margin = try await dense(host.webView).thinnestTransparentMargin()
          thinnest = min(thinnest, margin)
          XCTAssertGreaterThan(margin, 0, "\(name) @\(ms) ms at \(height) pt paints on the edge of the web view, so it clips")
          ms += 100
        }
      }
      let neutral = try await dense(host.webView)
      XCTAssertGreaterThan(neutral.opaqueCount(), 100 * Self.density, "\(height) pt: the avatar is drawn")
      print("CORC-MEASURE panel framing at \(Int(size.width))x\(height): thinnest transparent margin \(thinnest) px at \(Self.density)x = \(Double(thinnest) / Double(Self.density)) pt")
      await host.shutdown()
      panel.orderOut(nil)
      events = []
    }
  }
}
