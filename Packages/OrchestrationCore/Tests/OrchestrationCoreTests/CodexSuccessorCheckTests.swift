import Foundation
@testable import OrchestrationCore
import XCTest

/// review-cxw S4 and C0b delta 9: a Codex successor starts unseen only in its own process
/// (`--no-daemon`) and in a folder Codex trusts.
final class CodexSuccessorCheckTests: XCTestCase {
  /// ⟲ Without `--no-daemon` it is refused, whatever the folder; in an untrusted folder too; else it may
  /// start.
  func testACodexSuccessorNeedsItsOwnProcessAndATrustedFolder() {
    let untrusted = CodexProjectTrust.notTrustedReason
    XCTAssertEqual(
      CodexSuccessorCheck.refusal(runsWithoutDaemon: false, folderRefusal: nil), CodexSuccessorCheck.cannotRunHidden)
    XCTAssertEqual(
      CodexSuccessorCheck.refusal(runsWithoutDaemon: false, folderRefusal: untrusted), CodexSuccessorCheck.cannotRunHidden)
    XCTAssertEqual(CodexSuccessorCheck.refusal(runsWithoutDaemon: true, folderRefusal: untrusted), untrusted)
    XCTAssertNil(CodexSuccessorCheck.refusal(runsWithoutDaemon: true, folderRefusal: nil))
  }
}
