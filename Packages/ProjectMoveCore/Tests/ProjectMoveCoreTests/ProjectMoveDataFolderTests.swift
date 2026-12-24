import CommandOSShell
import Darwin
import Foundation
import ProjectMoveCore
import XCTest

/// Which data folder MV2's mode re-keys: R1's read of the disk, on a fake Application Support folder under
/// `/private/tmp` (never this Mac's), and only when exactly one real data folder holds the data.
final class ProjectMoveDataFolderTests: XCTestCase {
  private var support: URL!
  private var old: URL { CommandOSDataFolder.url(inApplicationSupport: support) }
  private var new: URL { CommandOSDataFolder.renamedURL(inApplicationSupport: support) }

  override func setUpWithError() throws {
    support = URL(fileURLWithPath: "/private/tmp/pmc-support-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: support)
  }

  private func release() -> Result<URL, ProjectMoveDataFolderProblem> {
    ProjectMoveDataFolder.resolve(isDebugBuild: false, override: nil, applicationSupport: support)
  }

  private func makeFolder(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func testTheOldFolderAloneIsTheDataFolder() throws {
    try makeFolder(old)
    XCTAssertEqual(try release().get(), old)
  }

  func testTheNewFolderIsTheDataFolderWithOrWithoutOurLink() throws {
    try makeFolder(new)
    XCTAssertEqual(try release().get(), new)
    XCTAssertEqual(symlink(CommandOSDataFolder.renamedFolderName, old.path), 0)
    XCTAssertEqual(try release().get(), new)
  }

  /// ⟲ (mutant: the old folder used whatever is at the new name) Two real folders refuse: neither is re-keyed.
  func testTwoFoldersRefuse() throws {
    try makeFolder(old)
    try makeFolder(new)
    XCTAssertEqual(release(), .failure(.bothPresent(old.path, new.path)))
  }

  /// ⟲ (mutant: a link followed to its target) A link this app did not make refuses, wherever it points.
  func testAForeignLinkRefuses() throws {
    try makeFolder(new)
    let elsewhere = support.appendingPathComponent("elsewhere", isDirectory: true)
    try makeFolder(elsewhere)
    XCTAssertEqual(symlink(elsewhere.path, old.path), 0)
    XCTAssertEqual(release(), .failure(.foreignLink(old.path, elsewhere.path)))
  }

  func testOurLinkWithNoFolderBehindItRefuses() throws {
    XCTAssertEqual(symlink(CommandOSDataFolder.renamedFolderName, old.path), 0)
    XCTAssertEqual(release(), .failure(.linkWithoutNewFolder(old.path, new.path)))
  }

  func testNoDataFolderRefuses() {
    XCTAssertEqual(release(), .failure(.noDataFolder(support.path)))
  }

  func testAFileAtANameRefuses() throws {
    XCTAssertTrue(FileManager.default.createFile(atPath: new.path, contents: Data()))
    XCTAssertEqual(release(), .failure(.notAFolder(new.path)))
  }

  /// ⟲ (mutant: a Debug build without the flag reads this Mac's folder) A Debug build re-keys only a folder it is
  /// given: without `--commandos-data-folder` it refuses, even when a data folder is there.
  func testADebugBuildNeedsTheTestDataFolder() throws {
    try makeFolder(old)
    XCTAssertEqual(
      ProjectMoveDataFolder.resolve(isDebugBuild: true, override: nil, applicationSupport: support),
      .failure(.debugNeedsOverride))
    let given = support.appendingPathComponent("synthetic", isDirectory: true)
    try makeFolder(given)
    XCTAssertEqual(
      try ProjectMoveDataFolder.resolve(isDebugBuild: true, override: given.path, applicationSupport: support).get().path,
      given.path)
  }

  /// ⟲ (mutant: a Release build takes the flag) A Release build refuses the test data folder.
  func testAReleaseBuildRefusesTheTestDataFolder() throws {
    let given = support.appendingPathComponent("synthetic", isDirectory: true)
    try makeFolder(given)
    XCTAssertEqual(
      ProjectMoveDataFolder.resolve(isDebugBuild: false, override: given.path, applicationSupport: support),
      .failure(.overrideInRelease))
  }

  func testTheTestDataFolderIsAFullPathToARealFolder() throws {
    let link = support.appendingPathComponent("link")
    try makeFolder(new)
    XCTAssertEqual(symlink(new.path, link.path), 0)
    for (path, problem) in [
      ("relative/data", ProjectMoveDataFolderProblem.overrideNotAFullPath("relative/data")),
      ("/private/tmp/../tmp", .overrideNotAFullPath("/private/tmp/../tmp")),
      (support.appendingPathComponent("missing").path, .overrideNotAFolder(support.appendingPathComponent("missing").path)),
      (link.path, .overrideNotAFolder(link.path)),
    ] {
      XCTAssertEqual(ProjectMoveDataFolder.resolve(isDebugBuild: true, override: path, applicationSupport: support), .failure(problem))
    }
  }
}
