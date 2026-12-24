import Foundation
import XCTest

/// Pin that `App/project.yml` gives the app's Debug configuration its own bundle id.
/// Debug and Release used to share `dev.commandos.app`, so every lane Debug build registered itself with
/// Launch Services under the installed app's id and wrote the same defaults domain. YAML comment lines are
/// removed first, so a comment can't satisfy a pin.
final class DebugBundleIdentifierSourceTests: XCTestCase {
  private static let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  /// The app target's `settings:` block, ending before the separate lifecycle test target.
  private static func targetSettings() throws -> String {
    let yaml = try String(contentsOf: repository.appendingPathComponent("App/project.yml"), encoding: .utf8)
      .components(separatedBy: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
      .joined(separator: "\n")
    let start = try XCTUnwrap(yaml.range(of: "\n    settings:\n      base:\n"), "no target settings block")
    let rest = yaml[start.upperBound...]
    let end = try XCTUnwrap(rest.range(of: "\n  CommandOSLifecycleTests:"), "no end of the app settings block")
    return String(rest[..<end.lowerBound])
  }

  /// The configuration names right under `configs:` (the 8-space keys, up to the block's end). XcodeGen
  /// matches each name to a configuration without case and by substring (`release:` or `Rel:` reaches
  /// Release), so Release inherits the base id only if this list is exactly ["Debug"] (review-rn1a
  /// SHOULD-1). That alone is not enough: see the duplicate-key checks below.
  private static func configNames(in settings: String) throws -> [String] {
    let start = try XCTUnwrap(settings.range(of: "\n      configs:\n"), "no configs block")
    var names: [String] = []
    for line in settings[start.upperBound...].components(separatedBy: "\n") {
      let indent = line.prefix { $0 == " " }.count
      if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
      if indent < 8 { break }
      if indent == 8 { names.append(String(line.dropFirst(8).prefix { $0 != ":" })) }
    }
    return names
  }

  /// ⟲ Release (the base) keeps the installed app's id.
  func testReleaseKeepsTheInstalledBundleId() throws {
    let settings = try Self.targetSettings()
    let baseEnd = settings.range(of: "\n      configs:\n")?.lowerBound ?? settings.endIndex
    let base = String(settings[..<baseEnd])
    XCTAssertTrue(base.contains("\n        PRODUCT_BUNDLE_IDENTIFIER: dev.commandos.app\n"), "the base id changed")
    XCTAssertEqual(try Self.configNames(in: settings), ["Debug"], "Release must inherit the base id")
    // XcodeGen keeps the LAST of two equal YAML keys without a word, so a second `configs:` block, or a
    // second id line, would win over the pinned ones (review-rn1a SHOULD-D1).
    XCTAssertEqual(settings.components(separatedBy: "\n      configs:").count - 1, 1, "one configs block only")
    let idLines = settings.components(separatedBy: "\n").filter { $0.contains("PRODUCT_BUNDLE_IDENTIFIER:") }
    XCTAssertEqual(idLines.count, 2, "one id line in base and one under Debug")
  }

  /// ⟲ Debug overrides the id with its own, so a Debug build never registers under the Release id.
  func testDebugHasItsOwnBundleId() throws {
    let settings = try Self.targetSettings()
    XCTAssertTrue(
      settings.contains("\n      configs:\n        Debug:\n          PRODUCT_BUNDLE_IDENTIFIER: dev.commandos.app.debug\n"),
      "the Debug configuration has no bundle id override")
  }
}
