import Foundation
import XCTest

/// review-cxw M1: `launchRefusal` has no default. With one, a wrapper launcher (the App's
/// `PlainSuccessorLauncher`) that forgot to forward it compiled and answered "no refusal", and a Codex
/// successor in an untrusted folder got its handoff request typed first. Without one, every conformer
/// must answer it.
final class SuccessorLauncherContractTests: XCTestCase {
  /// ⟲ No extension of the protocol in this package supplies `launchRefusal` or, for the same reason,
  /// `launchesWithMessageTools` (review-cx D2: a wrapper that forgot to forward it would say "tools").
  func testLaunchRefusalHasNoDefault() throws {
    let sources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()  // SessionRotationTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // SessionRotation
      .appendingPathComponent("Sources/SessionRotation")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    XCTAssertFalse(files.isEmpty)
    for file in files {
      let code = try String(contentsOf: file, encoding: .utf8)
      var rest = code[...]
      while let found = rest.range(of: "extension SuccessorLauncher") {
        let body = rest[found.upperBound...].prefix { $0 != "}" }
        XCTAssertFalse(body.contains("func launchRefusal"), "\(file.lastPathComponent) gives launchRefusal a default")
        XCTAssertFalse(
          body.contains("func launchesWithMessageTools"), "\(file.lastPathComponent) gives launchesWithMessageTools a default")
        rest = rest[found.upperBound...]
      }
    }
  }
}
