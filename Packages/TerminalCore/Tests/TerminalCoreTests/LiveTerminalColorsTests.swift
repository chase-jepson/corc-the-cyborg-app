import Foundation
import TerminalCore
import XCTest

/// Themes plan §7: a pane started before a theme switch still answers color queries with the colors its
/// terminal shows NOW — the responder reads a live source when a query completes, not at launch.
final class LiveTerminalColorsTests: XCTestCase {
  private let dark = TerminalColors(
    foreground: .init(red: 0xE8E8, green: 0xE6E6, blue: 0xE3E3), background: .init(red: 0x1616, green: 0x1616, blue: 0x1A1A))
  private let light = TerminalColors(
    foreground: .init(red: 0x0F0F, green: 0x1A1A, blue: 0x3333), background: .init(red: 0xF7F7, green: 0xF8F8, blue: 0xFBFB))

  private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

  func testAnswersFollowTheSourceAfterASwitch() {
    let source = LiveTerminalColors(dark)
    var responder = TerminalColorQueryResponder(source: source)
    XCTAssertEqual(text(responder.replies(to: Data("\u{1B}]11;?\u{07}".utf8))), "\u{1B}]11;rgb:1616/1616/1a1a\u{07}")
    source.colors = light
    XCTAssertEqual(text(responder.replies(to: Data("\u{1B}]11;?\u{07}".utf8))), "\u{1B}]11;rgb:f7f7/f8f8/fbfb\u{07}")
  }

  /// A query split across reads is answered with the colors current when it completes.
  func testASplitQueryIsAnsweredWithTheColorsWhenItCompletes() {
    let source = LiveTerminalColors(dark)
    var responder = TerminalColorQueryResponder(source: source)
    XCTAssertEqual(responder.replies(to: Data("\u{1B}]10;".utf8)), Data())
    source.colors = light
    XCTAssertEqual(text(responder.replies(to: Data("?\u{1B}\\".utf8))), "\u{1B}]10;rgb:0f0f/1a1a/3333\u{1B}\\")
  }

  func testAFixedColorResponderStillAnswersItsColors() {
    var responder = TerminalColorQueryResponder(colors: dark)
    XCTAssertEqual(text(responder.replies(to: Data("\u{1B}]10;?\u{07}".utf8))), "\u{1B}]10;rgb:e8e8/e6e6/e3e3\u{07}")
  }

  func testTheSourceIsSafeAcrossThreads() {
    let source = LiveTerminalColors(dark)
    DispatchQueue.concurrentPerform(iterations: 1_000) { index in
      if index.isMultiple(of: 2) { source.colors = index.isMultiple(of: 4) ? light : dark } else { _ = source.colors }
    }
    XCTAssertTrue([dark, light].contains(source.colors))
  }
}
