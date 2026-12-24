import Foundation
import HelpCore
import XCTest

/// Step 6 (RN1c, SHOULD-D): the theme lines in Help say what the Theme menu shows. The label and the default
/// come from the source text of ThemeCore and SettingsCore (HelpCore has no dependency on them), and each
/// Help line is found by its content, never by its line number.
final class HelpThemeLinesTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HelpCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // HelpCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static func source(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  private static func topic(_ id: String) throws -> String {
    try XCTUnwrap(HelpCatalog.bundledTopics().first { $0.id == id }, "no topic \(id)").markdown
  }

  /// The Theme menu's label for a case, read from `ThemeID.displayName`.
  private static func label(_ themeCase: String) throws -> String {
    let text = try source("Packages/ThemeCore/Sources/ThemeCore/ThemeID.swift")
    let match = try XCTUnwrap(
      text.range(of: #"case \.\#(themeCase): "[^"]+""#, options: .regularExpression), "no label for \(themeCase)")
    let quoted = text[match].drop { $0 != "\"" }.dropFirst().dropLast()
    return String(quoted)
  }

  /// ⟲ The default is Corc, and its label says so.
  func testTheDefaultThemeIsCorcAndItsLabelSaysDefault() throws {
    XCTAssertTrue(
      try Self.source("Packages/SettingsCore/Sources/SettingsCore/AppThemeSetting.swift")
        .contains("public static let appTheme = ThemeID.corc"), "the default theme moved: check settings.md, sessions.md, terminal-tips.md")
    XCTAssertEqual(try Self.label("corc"), "Corc (default)")
    XCTAssertFalse(try Self.label("system").contains("default"))
  }

  /// ⟲ settings.md lists the label first, and Reset Settings puts the theme back to it.
  func testSettingsTopicNamesTheLabelAndTheResetTarget() throws {
    let label = try Self.label("corc")
    let settings = try Self.topic("settings")
    XCTAssertTrue(settings.contains("Theme sets how Corc looks: **\(label)**, **System**, **Coral Dark**"))
    XCTAssertTrue(settings.contains("**Reset Settings…** puts the theme back to \(label)."))
    XCTAssertFalse(settings.contains("**System** (the default)"))
  }

  /// ⟲ sessions.md and terminal-tips.md describe the default theme by its label.
  func testSessionsAndTerminalTipsDescribeTheDefaultTheme() throws {
    let label = try Self.label("corc")
    XCTAssertTrue(try Self.topic("sessions").contains("\(label) is the default theme."))
    let tips = try Self.topic("terminal-tips")
    XCTAssertTrue(tips.contains("With \(label), terminals use Corc's dark colors"))
    XCTAssertTrue(tips.contains("and in \(label) and System in light mode"))
  }

  /// ⟲ The settings bullet and the editor line describe Corc by its label, apart from System.
  func testSettingsBulletAndEditorLineDescribeCorcByLabel() throws {
    let label = try Self.label("corc")
    XCTAssertTrue(try Self.topic("settings").contains("- \(label) uses Corc's own colors, in a light set and a dark set."))
    XCTAssertTrue(try Self.topic("files-and-editor").contains("with \(label) it uses Corc's own light or dark colors"))
  }
}
