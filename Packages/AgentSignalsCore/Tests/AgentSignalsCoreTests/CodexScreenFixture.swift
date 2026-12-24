import Foundation
import XCTest
@testable import AgentSignalsCore

/// The live Codex 0.161.0 screens of lane-cx9's zero-spend capture (`codex/cx9-subagent-screens.txt`,
/// docs/evidence/codex-0161-subagent-screen-2026-10-10.md): the main conversation and a sub-agent's, at
/// 120, 80, 60 and 40 columns, under the `/subagents` picker, the shortcut overlay, the esc hint and a
/// draft. Each screen is every row as `NN|text` and a 1-based `cursor:` line; Codex was on its alternate
/// screen throughout.
enum CodexScreenFixture {
  static let path = "codex/cx9-subagent-screens.txt"
  /// lane-cx10's capture of Codex's effort-tier animation, in the same form (review-cx9 DELTA 4).
  static let effortAnimationPath = "codex/cx10-effort-animation-screens.txt"

  /// Every screen by name.
  static func screens(
    in path: String = path, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String: PaneScreen] {
    let text = String(decoding: try Fixture.data(path, file: file, line: line), as: UTF8.self)
    var screens: [String: PaneScreen] = [:]
    var name: String?
    var rows: [String] = []
    for row in text.components(separatedBy: "\n") {
      if row.hasPrefix("===== ") {
        name = String(row.dropFirst(6).prefix { $0 != ":" })
        rows = []
      } else if let current = name, row.hasPrefix("cursor: ") {
        screens[current] = try screen(rows: rows, cursor: row, file: file, line: line)
        name = nil
      } else if name != nil, row.count >= 3, row.dropFirst(2).first == "|" {
        rows.append(String(row.dropFirst(3)))
      }
    }
    return screens
  }

  static func screen(
    _ name: String, in path: String = path, file: StaticString = #filePath, line: UInt = #line
  ) throws -> PaneScreen {
    try XCTUnwrap(try screens(in: path, file: file, line: line)[name], "no screen \(name)", file: file, line: line)
  }

  /// `cursor: row=37 col=3 hidden=False size=120x40`, 1-based, to a zero-based screen.
  private static func screen(rows: [String], cursor: String, file: StaticString, line: UInt) throws -> PaneScreen {
    var fields: [String: String] = [:]
    for pair in cursor.dropFirst(8).split(separator: " ") {
      let parts = pair.split(separator: "=", maxSplits: 1)
      if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
    }
    let row = try XCTUnwrap(fields["row"].flatMap { Int($0) }, cursor, file: file, line: line)
    let column = try XCTUnwrap(fields["col"].flatMap { Int($0) }, cursor, file: file, line: line)
    return PaneScreen(
      rows: rows, cursorRow: row - 1, cursorColumn: column - 1, isCursorVisible: fields["hidden"] == "False",
      isAlternateScreen: true)
  }
}

extension PaneScreen {
  /// The same screen with `rows` replaced at their indexes, the cursor moved to `cursorRow` when given.
  func replacing(_ replaced: [Int: String], cursorRow: Int? = nil) -> PaneScreen {
    var next = rows
    for (index, text) in replaced { next[index] = text }
    return PaneScreen(
      rows: next, cursorRow: cursorRow ?? self.cursorRow, cursorColumn: cursorColumn, isCursorVisible: isCursorVisible,
      isAlternateScreen: isAlternateScreen)
  }

  /// The same screen with its cursor shown or hidden, on the alternate screen or not.
  func with(cursorVisible: Bool? = nil, alternateScreen: Bool? = nil) -> PaneScreen {
    PaneScreen(
      rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn, isCursorVisible: cursorVisible ?? isCursorVisible,
      isAlternateScreen: alternateScreen ?? isAlternateScreen)
  }
}
