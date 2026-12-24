import AppKit
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// F1 #3 — an agent cell's one automation banner (core-three §4–§6). Laid out headless in a window
/// that is never shown: every button stays inside the cell, from the narrowest (142 pt) to a wide one,
/// and a short banner keeps one row in a wide cell.
@MainActor
final class SessionCellBannerLayoutTests: XCTestCase {
  private static let narrowestCell: CGFloat = 142

  /// The plan's banners with the most text and the most or widest buttons.
  private static let banners: [SessionCellBannerContent] = [
    .init(
      text: "Context 72% — a fresh session takes over at the next pause (not before 3:12 PM).", tone: .info,
      buttons: ["Rotate Now", "Not Now"]),
    .init(text: "Waiting for 1 background process.", tone: .info, buttons: ["Rotate Anyway", "Cancel"]),
    .init(
      text: "Rotation didn't finish: the fresh session didn't confirm the handoff in 5 min. This session keeps working.",
      tone: .problem, buttons: ["Try Again", "Show Details"]),
    .init(text: "Automation paused: Claude updated to 2.1.294.", tone: .warning, buttons: ["Allow on This Version"]),
    .init(
      text: "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.", tone: .warning,
      buttons: ["Hand Off to Codex Now", "Do Nothing"]),
    .init(
      text: "Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.",
      tone: .problem, buttons: ["Start Fresh Session", "Show Handoff"]),
    .init(text: "Rotated. The fresh session confirmed the handoff.", tone: .info, buttons: ["Show Handoff"]),
    .init(
      text: "Input is locked while this session hands off to a fresh one. Your keys go nowhere until it finishes.",
      tone: .info, buttons: []),
  ]

  private final class Measured {
    var buttons: [CGRect] = []
    var size: CGSize?
  }

  private func measure(_ content: SessionCellBannerContent, width: CGFloat) -> Measured {
    _ = NSApplication.shared
    let measured = Measured()
    let root = SessionCellBanner(content) { _ in }
      .frame(width: width)
      .fixedSize(horizontal: false, vertical: true)
      .overlayPreferenceValue(SessionCellBannerButtonBoundsKey.self) { anchors in
        GeometryReader { proxy in
          let frames = anchors.map { proxy[$0] }
          Color.clear
            .onAppear {
              measured.buttons = frames
              measured.size = proxy.size
            }
            .onChange(of: frames) { _, newFrames in measured.buttons = newFrames }
        }
      }
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: width, height: 400), styleMask: .borderless,
      backing: .buffered, defer: false)
    let host = NSHostingView(rootView: root)
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: width, height: host.fittingSize.height)
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    host.layoutSubtreeIfNeeded()
    return measured
  }

  /// ⟲ Every button of every banner is inside the cell, whole, from the narrowest cell up.
  func testEveryButtonStaysInsideTheCell() {
    for width in [Self.narrowestCell, 180, 239, 360, 721] {
      for banner in Self.banners {
        let measured = measure(banner, width: width)
        XCTAssertEqual(measured.buttons.count, banner.buttons.count, "buttons shown at \(width) pt: \(banner.text)")
        for frame in measured.buttons {
          XCTAssertGreaterThanOrEqual(frame.minX, 0, "\(banner.buttons) at \(width) pt")
          XCTAssertLessThanOrEqual(frame.maxX, width + 0.5, "a button ends at \(frame.maxX) at \(width) pt: \(banner.buttons)")
        }
      }
    }
  }

  /// A short banner shares one row with its buttons in a wide cell: no taller than a button row.
  func testAShortBannerIsOneRowInAWideCell() throws {
    let banner = SessionCellBannerContent(
      text: "Automation paused: Claude updated to 2.1.294.", tone: .warning, buttons: ["Allow on This Version"])
    let wide = try XCTUnwrap(measure(banner, width: 721).size)
    let narrow = try XCTUnwrap(measure(banner, width: Self.narrowestCell).size)
    XCTAssertLessThan(wide.height, narrow.height, "the wide banner did not take one row")
    XCTAssertLessThanOrEqual(wide.height, 30)
  }

  /// ⟲ (review-f1 m9) A long banner wraps to at most `SessionCellBannerMetrics.lineLimit` lines, however
  /// long its words: four times the words draw no taller, and the tooltip holds the rest. Live: in the
  /// narrowest cell the words do wrap to the limit, well past one line.
  func testALongBannerWrapsToAtMostItsLineLimit() throws {
    let words = "Input is locked while this session hands off to a fresh one. Your keys go nowhere until it finishes."
    let banner = { (text: String) in SessionCellBannerContent(text: text, tone: .info, buttons: []) }
    let long = try XCTUnwrap(measure(banner(words), width: Self.narrowestCell).size).height
    let longer = try XCTUnwrap(
      measure(banner(Array(repeating: words, count: 4).joined(separator: " ")), width: Self.narrowestCell).size
    ).height
    let oneLine = try XCTUnwrap(measure(banner("Rotated."), width: Self.narrowestCell).size).height
    XCTAssertEqual(longer, long, accuracy: 0.5, "more words drew a taller banner")
    // Two more lines of caption text at least (each over 12 pt).
    XCTAssertGreaterThan(long - oneLine, CGFloat(SessionCellBannerMetrics.lineLimit - 1) * 12)
  }
}
