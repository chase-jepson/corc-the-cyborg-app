import Foundation
import XCTest

/// The App has no test target: pin that `App/project.yml` gives the app's Info.plist (xcodegen writes it
/// from these properties) a reason for each Files and Folders prompt (headed QA 2026-10-18). macOS counts an
/// agent, its tools and a shell started in Corc as Corc, so it asks Corc the Cyborg; without a reason the
/// prompt says nothing about why. YAML comment lines are removed first, so a comment can't satisfy a pin.
final class InfoPurposeStringsSourceTests: XCTestCase {
  private static let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  /// The target's `info: properties:` block: from `properties:` to the target's next key.
  private static func infoProperties() throws -> String {
    let yaml = try String(contentsOf: repository.appendingPathComponent("App/project.yml"), encoding: .utf8)
      .components(separatedBy: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
      .joined(separator: "\n")
    let info = try XCTUnwrap(yaml.range(of: "\n    info:\n      path: Info.plist\n      properties:\n"), "no info block")
    let rest = yaml[info.upperBound...]
    let end = try XCTUnwrap(rest.range(of: "\n    settings:"), "no end of the info block")
    return String(rest[..<end.lowerBound])
  }

  /// ⟲ Each Files and Folders key is an Info property with a one-sentence reason: the three folders say
  /// "this folder", the two volume kinds "this volume".
  func testEachFilesAndFoldersPromptHasAReason() throws {
    let properties = try Self.infoProperties()
    let reason = "Corc the Cyborg, or an agent or tool you started in it, wants to read or change files"
    for key in ["NSDownloadsFolderUsageDescription", "NSDocumentsFolderUsageDescription", "NSDesktopFolderUsageDescription"] {
      XCTAssertTrue(properties.contains("\n        \(key): \"\(reason) in this folder.\""), key)
    }
    for key in ["NSRemovableVolumesUsageDescription", "NSNetworkVolumesUsageDescription"] {
      XCTAssertTrue(properties.contains("\n        \(key): \"\(reason) on this volume.\""), key)
    }
  }
}
