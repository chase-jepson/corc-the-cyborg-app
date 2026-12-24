import Foundation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// Folder identity for the Codex match. Codex records its `getcwd` (the on-disk spelling), while a
/// project may be opened by another spelling (`~/projects` for an on-disk `Projects`) or through a
/// symlink (`/tmp` → `/private/tmp`). Fixtures live under `/private/tmp` only.
final class CanonicalFolderTests: XCTestCase {
  private var root: String!

  override func setUpWithError() throws {
    root = "/private/tmp/canonical-folder-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: root + "/Mixed/Inner", withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(atPath: root)
    super.tearDown()
  }

  /// True when `root/mixed` (wrong case) reaches the `Mixed` folder — a case-insensitive volume.
  private var isCaseInsensitive: Bool {
    FileManager.default.fileExists(atPath: root + "/mixed")
  }

  func testAWrongCaseSpellingCanonicalizesToTheOnDiskName() throws {
    try XCTSkipUnless(isCaseInsensitive, "this volume is case-sensitive, so a wrong-case path is another folder")
    XCTAssertEqual(CanonicalFolder.path(root + "/mixed/inner"), root + "/Mixed/Inner")
  }

  func testASymlinkedPrefixResolvesToItsTarget() {
    let viaTmp = root.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
    XCTAssertEqual(CanonicalFolder.path(viaTmp + "/Mixed"), root + "/Mixed")
  }

  func testTheRealPathIsKeptAsIs() {
    XCTAssertEqual(CanonicalFolder.path(root + "/Mixed/"), root + "/Mixed")
    XCTAssertEqual(CanonicalFolder.path(root + "/Mixed/./Inner/.."), root + "/Mixed")
  }

  func testAMissingFolderCanonicalizesItsNearestExistingParent() throws {
    try XCTSkipUnless(isCaseInsensitive, "this volume is case-sensitive, so a wrong-case path is another folder")
    XCTAssertEqual(CanonicalFolder.path(root + "/mixed/Gone/Deeper"), root + "/Mixed/Gone/Deeper")
  }

  // L-e: `..` in the missing tail must not survive into the canonical form.
  func testDotDotInTheMissingTailIsResolved() {
    XCTAssertEqual(CanonicalFolder.path(root + "/missing/../x"), root + "/x")
    XCTAssertEqual(CanonicalFolder.path(root + "/Mixed/gone/../../other"), root + "/other")
    XCTAssertEqual(CanonicalFolder.path(root + "/gone/./x"), root + "/gone/x")
  }

  func testCodexMatchFindsARolloutWhoseCwdIsTheOnDiskSpelling() throws {
    try XCTSkipUnless(isCaseInsensitive, "this volume is case-sensitive, so a wrong-case path is another folder")
    let start = Date(timeIntervalSince1970: 1_000_000)
    let meta = CodexSessionMeta(
      id: "mine", cwd: root + "/Mixed", startedAt: start.addingTimeInterval(10), source: "cli", threadSource: "user")
    XCTAssertEqual(
      CodexConversationLocator.match(
        [meta], projectDirectory: root + "/mixed", from: start, until: start.addingTimeInterval(60), claims: .empty),
      .found("mine"))
  }

  func testCompetingWindowsMatchAcrossSpellings() throws {
    try XCTSkipUnless(isCaseInsensitive, "this volume is case-sensitive, so a wrong-case path is another folder")
    let start = Date(timeIntervalSince1970: 1_000_000)
    let other = CodexClaimSource(
      paneID: UUID(), subscription: .codexPersonal, projectDirectory: root + "/Mixed",
      conversation: AgentConversation(sessionID: nil, startedAt: start), endedAt: nil)
    let claims = CodexClaims.gather(
      for: UUID(), subscription: .codexPersonal, projectDirectory: root + "/mixed", tracked: [other], saved: [],
      now: start.addingTimeInterval(60))
    XCTAssertEqual(claims.competingWindows.count, 1)
  }
}
