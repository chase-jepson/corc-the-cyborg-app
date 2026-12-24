import XCTest

/// ⟲ PB1 issue 10: the Playbooks package never touches credentials itself. A run gets its account
/// only through the CLI's own config home; nothing here reads the Keychain or an auth file.
final class NoCredentialAccessSourceScanTests: XCTestCase {
  /// Matched exactly.
  static let forbidden = ["SecItem", "Authorization"]
  /// Matched in any case: `OAuth`, `Auth.json`, `keychain`, `.Credentials.json`.
  static let forbiddenAnyCase = ["oauth", "auth.json", "keychain", "find-generic-password", ".credentials.json"]

  func testPlaybookSourcesNameNoCredentialAccess() throws {
    let packageRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let sources = packageRoot.appendingPathComponent("Sources")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var scanned = 0
    for case let file as URL in files where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      scanned += 1
      for needle in Self.forbidden {
        XCTAssertFalse(text.contains(needle), "\(file.lastPathComponent) mentions \(needle)")
      }
      for needle in Self.forbiddenAnyCase {
        XCTAssertFalse(text.lowercased().contains(needle), "\(file.lastPathComponent) mentions \(needle)")
      }
    }
    XCTAssertGreaterThan(scanned, 10, "the scan found too few sources — the path is wrong")
  }
}
