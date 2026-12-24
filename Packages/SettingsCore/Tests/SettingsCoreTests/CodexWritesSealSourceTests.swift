import Foundation
import XCTest

/// A20, CX7: only the stored setting turns Codex writes on, and only `SettingsStore.typesIntoCodexSessions` (the toggle) stores it.
/// On `AutomationSettings`, `codexWritesEnabled` has no setter and no init takes it, so App code that writes it — a binding, an
/// assignment, a whole value built with the flag, a writable key path, `toggle()`, an `inout` pass — does not compile, and a key
/// path to it is read-only even when cast at run time. A test can't assert that code does not compile, so these pin the source
/// that makes it so: a setter, public storage, a public init that takes the flag, or a new writer inside SettingsCore goes red
/// here. `AutomationSettingsTests` is the read behavior. Line comments are removed first.
final class CodexWritesSealSourceTests: XCTestCase {
  private static let sources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SettingsCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SettingsCore
    .appendingPathComponent("Sources/SettingsCore")

  /// Every SettingsCore source by file name, with line comments removed.
  private static func code() throws -> [(file: String, code: String)] {
    let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "swift" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { url in
      let code = try String(contentsOf: url, encoding: .utf8)
        .components(separatedBy: "\n")
        .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
        .joined(separator: "\n")
      return (url.lastPathComponent, code)
    }
  }

  /// Each SettingsCore code line that `isPicked`, trimmed, as "<file>: <line>".
  private static func lines(where isPicked: (String) -> Bool) throws -> [String] {
    try code().flatMap { file in
      file.code.components(separatedBy: "\n").filter(isPicked)
        .map { "\(file.file): \($0.trimmingCharacters(in: .whitespaces))" }
    }
  }

  private static func namesTheFlag(_ line: String) -> Bool {
    line.lowercased().contains("codexwritesenabled")
  }

  /// The parameter list of each `public init(` in `code`, up to its matching parenthesis.
  private static func publicInitParameters(in code: String) -> [String] {
    var lists: [String] = []
    var rest = code[...]
    while let start = rest.range(of: "public init(") {
      var depth = 1
      var index = start.upperBound
      while index < rest.endIndex, depth > 0 {
        if rest[index] == "(" { depth += 1 }
        if rest[index] == ")" { depth -= 1 }
        index = rest.index(after: index)
      }
      lists.append(String(rest[start.upperBound..<index]))
      rest = rest[index...]
    }
    return lists
  }

  /// ⟲ The flag is a get-only property over internal storage, and no public init in SettingsCore takes it:
  /// the App can read Codex writes, never set them.
  func testTheFlagIsGetOnlyOverInternalStorageAndNoPublicInitTakesIt() throws {
    let sources = try Self.code()
    XCTAssertGreaterThan(sources.count, 10, "the SettingsCore sources were not found")
    XCTAssertEqual(
      try Self.lines { $0.contains("var ") && Self.namesTheFlag($0) },
      [
        "AutomationSettings.swift: public var codexWritesEnabled: Bool { storedCodexWritesEnabled }",
        "AutomationSettings.swift: var storedCodexWritesEnabled: Bool",
      ])
    let inits = sources.flatMap { Self.publicInitParameters(in: $0.code) }
    XCTAssertTrue(inits.contains { $0.contains("allowedVersions: AllowedVersions") }, "AutomationSettings' public init")
    for parameters in inits {
      XCTAssertFalse(Self.namesTheFlag(parameters), "a public init takes the flag: \(parameters)")
    }
  }

  /// ⟲ SettingsCore names the flag (any case) on these lines only: its property and storage, the public
  /// init's off, the store's own flag kept on a whole-value write, the toggle's one setter, the read of the stored setting (never
  /// from the launch arguments) and its write-back, its key, and the Versions row's words.
  /// A new writer — a public method or a store call that sets it, a key path, a defaults write — needs
  /// another line.
  func testOnlyTheseLinesNameTheFlag() throws {
    XCTAssertEqual(
      try Self.lines(where: Self.namesTheFlag),
      [
        "AutomationSettings.swift: public var codexWritesEnabled: Bool { storedCodexWritesEnabled }",
        "AutomationSettings.swift: var storedCodexWritesEnabled: Bool",
        "AutomationSettings.swift: self.storedCodexWritesEnabled = false",
        "AutomationSettings.swift: next.storedCodexWritesEnabled = current.storedCodexWritesEnabled",
        "AutomationSettingsText.swift: public static func versionsRow(for provider: Provider, codexWritesEnabled: Bool) -> String {",
        "AutomationSettingsText.swift: if provider == .codex, !codexWritesEnabled { return \"Off\" }",
        "SettingKey.swift: case automationCodexWritesEnabled = \"commandos.settings.automation.typeIntoCodexSessions\"",
        "SettingsStore.swift: get { read(\\.automation).automation.codexWritesEnabled }",
        "SettingsStore.swift: set { update { $0.automation.storedCodexWritesEnabled = newValue } }",
        "SettingsStore.swift: if key == .automationCodexWritesEnabled,",
        "SettingsStore.swift: .automationAllowedVersions, .automationCodexWritesEnabled:",
        "SettingsValues.swift: .automationAllowedVersions, .automationCodexWritesEnabled:",
        "SettingsValues.swift: storedCodexWritesEnabled = reader.flag(.automationCodexWritesEnabled) ?? "
          + "standard.codexWritesEnabled",
        "SettingsValues.swift: case .automationCodexWritesEnabled: .bool(codexWritesEnabled)",
      ])
  }
}
