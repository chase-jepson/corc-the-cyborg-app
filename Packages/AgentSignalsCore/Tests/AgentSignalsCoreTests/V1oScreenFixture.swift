import Foundation
import XCTest
@testable import AgentSignalsCore

/// lane-v1o's Claude 2.1.302 fullscreen screens of a team session, read through real SwiftTerm and redacted
/// (`claude/v1o-screens.txt` for P1, `claude/v1o-screens-v-probes.txt` for the V-probes;
/// docs/evidence/v1o-claude-team-footer-2026-10-18.md). Each screen's header names its run, size, moment and 1-based
/// cursor (`===== C120 120x40 k04-yy t=9.11s before=notEmpty cursor=row 34 col 5 …`); its rows are `NN|text`,
/// 1-based, with empty rows left out. Claude was on its alternate screen throughout.
enum V1oScreenFixture {
  static let paths = ["claude/v1o-screens.txt", "claude/v1o-screens-v-probes.txt"]

  /// Every screen, by "run moment" (`"C120 k04-yy"`).
  static func screens(file: StaticString = #filePath, line: UInt = #line) throws -> [String: PaneScreen] {
    var screens: [String: PaneScreen] = [:]
    for path in paths {
      let text = String(decoding: try Fixture.data(path, file: file, line: line), as: UTF8.self)
      var current: (name: String, size: Int, row: Int, column: Int)?
      var rows: [String] = []
      func finish() {
        guard let current else { return }
        screens[current.name] = PaneScreen(
          rows: rows, cursorRow: current.row, cursorColumn: current.column, isCursorVisible: false, isAlternateScreen: true)
      }
      for row in text.components(separatedBy: "\n") {
        if row.hasPrefix("===== ") {
          finish()
          let words = row.dropFirst(6).split(separator: " ").map(String.init)
          let size = try XCTUnwrap(words[1].split(separator: "x").last.flatMap { Int($0) }, row, file: file, line: line)
          let at = try XCTUnwrap(words.firstIndex(of: "cursor=row"), row, file: file, line: line)
          let cursorRow = try XCTUnwrap(Int(words[at + 1]), row, file: file, line: line)
          let cursorColumn = try XCTUnwrap(Int(words[at + 3]), row, file: file, line: line)
          current = ("\(words[0]) \(words[2])", size, cursorRow - 1, cursorColumn - 1)
          rows = Array(repeating: "", count: size)
        } else if current != nil, let bar = row.firstIndex(of: "|"), let number = Int(row[..<bar]), rows.indices.contains(number - 1) {
          rows[number - 1] = String(row[row.index(after: bar)...])
        }
      }
      finish()
    }
    return screens
  }

  static func screen(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try XCTUnwrap(try screens(file: file, line: line)[name], "no screen \(name)", file: file, line: line)
  }
}

extension ClaudeViewReader {
  /// The reading of a screen of a team session on a proven layout: the shape the V1o screens come from (2.1.302, a
  /// teammate alive).
  static func read(_ screen: PaneScreen?) -> ClaudeViewReading {
    read(screen, hasAgents: true, isProvenLayout: true)
  }
}

/// lane-v1p's Claude 2.1.303 fullscreen screens of a lone lead (no team), read through a live SwiftTerm and redacted
/// (`claude/v1p-screens-2.1.303.txt`, a copy of docs/evidence/v1p-claude-scroll-inputs/screens.txt). Each header names
/// its run, size, moment and 1-based cursor (`===== Z6-120-r1 (120x40) z6-up1 t=6.245: cursor row=37 col=3, …`); its
/// rows are `NN|text`, 1-based, empty rows left out. Claude was on its alternate screen throughout.
enum V1pScreenFixture {
  static let path = "claude/v1p-screens-2.1.303.txt"

  /// Every screen, by "run moment" (`"Z6-120-r1 z6-up1"`).
  static func screens(file: StaticString = #filePath, line: UInt = #line) throws -> [String: PaneScreen] {
    let text = String(decoding: try Fixture.data(path, file: file, line: line), as: UTF8.self)
    var screens: [String: PaneScreen] = [:]
    var current: (name: String, row: Int, column: Int)?
    var rows: [String] = []
    func finish() {
      guard let current else { return }
      screens[current.name] = PaneScreen(
        rows: rows, cursorRow: current.row, cursorColumn: current.column, isCursorVisible: false, isAlternateScreen: true)
    }
    for row in text.components(separatedBy: "\n") {
      if row.hasPrefix("===== ") {
        finish()
        let words = row.dropFirst(6).split(separator: " ").map(String.init)
        let size = try XCTUnwrap(
          words[1].trimmingCharacters(in: CharacterSet(charactersIn: "()")).split(separator: "x").last.flatMap { Int($0) }, row,
          file: file, line: line)
        let at = try XCTUnwrap(words.firstIndex { $0.hasPrefix("row=") }, row, file: file, line: line)
        let cursorRow = try XCTUnwrap(Int(words[at].dropFirst(4)), row, file: file, line: line)
        let cursorColumn = try XCTUnwrap(Int(words[at + 1].dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: ","))), row, file: file, line: line)
        current = ("\(words[0]) \(words[2])", cursorRow - 1, cursorColumn - 1)
        rows = Array(repeating: "", count: size)
      } else if current != nil, let bar = row.firstIndex(of: "|"), let number = Int(row[..<bar]), rows.indices.contains(number - 1) {
        rows[number - 1] = String(row[row.index(after: bar)...])
      }
    }
    finish()
    return screens
  }

  static func screen(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try XCTUnwrap(try screens(file: file, line: line)[name], "no screen \(name)", file: file, line: line)
  }
}
