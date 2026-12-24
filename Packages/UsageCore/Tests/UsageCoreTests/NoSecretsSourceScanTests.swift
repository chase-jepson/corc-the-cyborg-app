import XCTest

/// ⟲ Plan §7 "no secrets, by source scan": the usage code never touches credentials itself.
final class NoSecretsSourceScanTests: XCTestCase {
  static let forbidden = [
    "SecItem", "security find-generic-password", "oauth/usage", "wham/usage", "auth.json",
    "access_token", "Authorization",
  ]
  /// Exact calls that contain a forbidden word but touch no credential. The usage notifier asks
  /// macOS for notification permission (`UNUserNotificationCenter.requestAuthorization`, S3.3). Since
  /// R16 the sign-in check no longer names Codex's sign-in file at all: any mention fails.
  static let allowed = ["requestAuthorization("]

  func testUsageSourcesNameNoCredentialAccess() throws {
    let packageRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let repoRoot = packageRoot.deletingLastPathComponent().deletingLastPathComponent()
    let roots = [packageRoot.appendingPathComponent("Sources"), repoRoot.appendingPathComponent("App/Sources/Usage")]
    var scanned = 0
    for root in roots {
      guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
      for case let file as URL in files where file.pathExtension == "swift" {
        let text = Self.allowed.reduce(try String(contentsOf: file, encoding: .utf8)) {
          $0.replacingOccurrences(of: $1, with: "")
        }
        scanned += 1
        for needle in Self.forbidden {
          XCTAssertFalse(text.contains(needle), "\(file.lastPathComponent) mentions \(needle)")
        }
      }
    }
    XCTAssertGreaterThan(scanned, 5, "the scan found no sources — the path is wrong")
  }
}
