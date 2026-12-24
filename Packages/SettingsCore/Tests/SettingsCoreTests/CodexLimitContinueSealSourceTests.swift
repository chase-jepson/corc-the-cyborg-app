import Foundation
import XCTest

/// CX5, D1: the limit continue's switch is sealed as `codexWritesEnabled` is (`CodexWritesSealSourceTests`): a get-only property over internal storage, taken by no public init,
/// named on these lines only. `AutomationSettingsTests` is the read behavior. Line comments are removed first.
final class CodexLimitContinueSealSourceTests: XCTestCase {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SettingsCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SettingsCore
    .appendingPathComponent("Sources/SettingsCore")

  /// Each SettingsCore code line that names the switch, trimmed, as "<file>: <line>".
  private static func lines() throws -> [String] {
    let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "swift" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.flatMap { url -> [String] in
      try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
        .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
        .filter { $0.lowercased().contains("codexlimitcontinue") }
        .map { "\(url.lastPathComponent): \($0.trimmingCharacters(in: .whitespaces))" }
    }
  }

  /// ⟲ A new writer (a setter, a public init that takes it, a key path, a defaults write) needs another line here.
  func testOnlyTheseLinesNameTheSwitch() throws {
    XCTAssertEqual(
      try Self.lines(),
      [
        "AutomationSettings.swift: public var codexLimitContinue: Bool { storedCodexLimitContinue }",
        "AutomationSettings.swift: var storedCodexLimitContinue: Bool",
        "AutomationSettings.swift: self.storedCodexLimitContinue = false",
        "AutomationSettings.swift: next.storedCodexLimitContinue = current.storedCodexLimitContinue",
        "SettingKey.swift: case automationCodexLimitContinue = \"commandos.settings.automation.codexLimitContinue\"",
        "SettingsStore.swift: if key == .automationCodexLimitContinue,",
        "SettingsStore.swift: case .automationCodexLimitContinue:",
        "SettingsValues.swift: case .automationCodexLimitContinue:",
        "SettingsValues.swift: storedCodexLimitContinue = reader.flag(.automationCodexLimitContinue) ?? standard.codexLimitContinue",
        "SettingsValues.swift: case .automationCodexLimitContinue: .bool(codexLimitContinue)",
      ])
  }
}
