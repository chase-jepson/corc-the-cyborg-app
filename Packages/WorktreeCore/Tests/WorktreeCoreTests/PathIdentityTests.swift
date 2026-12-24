import XCTest
@testable import WorktreeCore

final class PathIdentityTests: XCTestCase {
  private var scratch: URL!

  override func setUpWithError() throws {
    scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pathidentity-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: scratch)
  }

  /// /tmp is a symlink to /private/tmp on macOS. `URL.resolvingSymlinksInPath` would give back
  /// "/tmp" (it strips /private); the canonical form must be the real on-disk one.
  func testTmpCanonicalizesToPrivateTmp() {
    XCTAssertEqual(PathIdentity.canonical("/tmp"), "/private/tmp")
  }

  func testTemporaryDirectoryUnderVarCanonicalizesToPrivateVar() {
    let canonical = PathIdentity.canonical(scratch.path)
    XCTAssertTrue(canonical.hasPrefix("/private/var/"), canonical)
  }

  func testTmpAndPrivateTmpAreTheSamePath() {
    XCTAssertTrue(PathIdentity.same("/tmp", "/private/tmp"))
  }

  func testMissingPathCanonicalizesNearestExistingAncestorAndKeepsTheRest() {
    let missing = "/tmp/pathidentity-missing-\(UUID().uuidString)/a/b c"
    XCTAssertEqual(
      PathIdentity.canonical(missing),
      "/private" + missing)
  }

  func testMissingTailDotDotAndDotAreResolvedLexically() {
    let base = "/tmp/pathidentity-missing-\(UUID().uuidString)"
    XCTAssertEqual(PathIdentity.canonical(base + "/a/./b/../c/"), "/private" + base + "/a/c")
  }

  func testTrailingSlashDoesNotChangeIdentity() {
    XCTAssertTrue(PathIdentity.same(scratch.path + "/", scratch.path))
  }

  func testDifferentPathsAreNotTheSame() {
    XCTAssertFalse(PathIdentity.same("/private/tmp/a", "/private/tmp/b"))
  }

  func testMixedCaseIsTheSamePathOnACaseInsensitiveVolume() throws {
    try XCTSkipUnless(PathIdentity.isCaseInsensitiveVolume(at: scratch.path), "volume is case-sensitive")
    let folder = scratch.appendingPathComponent("MixedCase")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    XCTAssertTrue(PathIdentity.same(folder.path, scratch.appendingPathComponent("mixedcase").path))
    XCTAssertTrue(PathIdentity.same(folder.path + "/not-yet", scratch.appendingPathComponent("MIXEDCASE/NOT-YET").path))
  }

  func testMixedCaseIsDifferentOnACaseSensitiveVolume() throws {
    try XCTSkipIf(PathIdentity.isCaseInsensitiveVolume(at: scratch.path), "volume is case-insensitive")
    XCTAssertFalse(PathIdentity.same(scratch.path + "/Abc", scratch.path + "/abc"))
  }

  func testContainsIsTrueForDescendantAndSelfOnly() {
    XCTAssertTrue(PathIdentity.contains("/tmp", "/private/tmp/x/y"))
    XCTAssertTrue(PathIdentity.contains("/private/tmp/x", "/tmp/x"))
    XCTAssertFalse(PathIdentity.contains("/private/tmp/x", "/private/tmp/xy"))
    XCTAssertFalse(PathIdentity.contains("/private/tmp/x/y", "/private/tmp/x"))
  }

  func testRelativePathIsResolvedAgainstTheCurrentDirectory() {
    let current = PathIdentity.canonical(FileManager.default.currentDirectoryPath)
    XCTAssertEqual(PathIdentity.canonical("."), current)
  }
}
