import AppKit
import SwiftTerm
import TerminalCore
import TerminalTheming
import ThemeCore
import XCTest

/// A Codex pane's color queries are answered before its view exists (`TerminalColorQueryResponder`),
/// and codex keeps the FIRST answer. That answer must be what the pane's real view would have said —
/// the app's `TerminalView` exactly as `TerminalViewStore` builds it — under System: in dark mode an
/// untouched view (SwiftTerm's colors), in light mode the System Light palette applied (themes plan
/// A1). Named themes are covered by TerminalTheming's tests.
@MainActor
final class PaneColorAnswerTests: XCTestCase {
  private final class Capture: NSObject, TerminalViewDelegate {
    var sent = Data()
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  /// codex-cli 0.157.1's start-up queries, as captured from a live PTY.
  private let queries = Array("\u{1B}]10;?\u{1B}\\\u{1B}]11;?\u{1B}\\".utf8)

  private func viewAnswer(appearance: NSAppearance.Name) -> Data {
    let capture = Capture()
    var answer = Data()
    NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
      let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
      view.appearance = NSAppearance(named: appearance)
      // As the store builds it under System: configured only in light mode.
      let palette = ThemeResolution.resolve(
        theme: .system, systemIsDark: appearance == .darkAqua, editorOverride: .automatic
      ).terminal
      if palette != nil {
        TerminalThemeApplier.apply(palette, to: view, defaults: TerminalViewDefaults(capturingFrom: TerminalView(frame: .zero)))
      }
      view.terminalDelegate = capture
      view.feed(byteArray: queries[...])
      answer = capture.sent
    }
    return answer
  }

  /// What the app's read loop answers: the live colors the theme sets (`TerminalThemeState`).
  private func responderAnswer(systemIsDark: Bool) -> Data {
    let palette = ThemeResolution.resolve(theme: .system, systemIsDark: systemIsDark, editorOverride: .automatic).terminal
    var responder = TerminalColorQueryResponder(colors: TerminalThemeApplier.reportedColors(for: palette))
    return responder.replies(to: Data(queries))
  }

  func testAnswerMatchesTheRealViewInLightAppearance() {
    let view = viewAnswer(appearance: .aqua)
    XCTAssertFalse(view.isEmpty, "the real view answered nothing")
    XCTAssertEqual(
      String(decoding: responderAnswer(systemIsDark: false), as: UTF8.self), String(decoding: view, as: UTF8.self))
    XCTAssertTrue(String(decoding: view, as: UTF8.self).contains("rgb:ffff/ffff/ffff"), "System Light's white")
  }

  func testAnswerMatchesTheRealViewInDarkAppearance() {
    let view = viewAnswer(appearance: .darkAqua)
    XCTAssertFalse(view.isEmpty, "the real view answered nothing")
    XCTAssertEqual(
      String(decoding: responderAnswer(systemIsDark: true), as: UTF8.self), String(decoding: view, as: UTF8.self))
    XCTAssertEqual(TerminalThemeApplier.reportedColors(for: nil), .swiftTermDefaults, "untouched: SwiftTerm's colors")
  }
}
