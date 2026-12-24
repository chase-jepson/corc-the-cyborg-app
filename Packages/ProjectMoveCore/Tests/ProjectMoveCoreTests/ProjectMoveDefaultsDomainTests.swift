import FileWorkspaceCore
import Foundation
import XCTest

@testable import ProjectMoveCore

/// A `UserDefaults` suite for one test, kept in its own folder under `/private/tmp`: an absolute-path suite never
/// writes `~/Library/Preferences` (see the TestDefaults of SettingsCore).
struct MoveTestDefaults {
  let defaults: UserDefaults
  let suitePath: String
  private let folder: URL

  init() throws {
    folder = URL(fileURLWithPath: "/private/tmp/pmc-defaults-\(UUID().uuidString.prefix(8))", isDirectory: true)
    suitePath = folder.appendingPathComponent("ProjectMoveCoreTests").path
    defaults = try XCTUnwrap(UserDefaults(suiteName: suitePath))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// A new reader of the suite, as the App opens its defaults at its next launch.
  func reopened() throws -> UserDefaults { try XCTUnwrap(UserDefaults(suiteName: suitePath)) }

  func remove() {
    defaults.removePersistentDomain(forName: suitePath)
    try? FileManager.default.removeItem(at: folder)
  }
}

/// MV2's defaults writer on a test suite: the values the App reads back at its next launch, the same values when
/// written twice, a refusal when a value changed after the plan, and the export the residue scan reads.
final class ProjectMoveDefaultsDomainTests: XCTestCase {
  private var fixture: MoveFixture!
  private var suite: MoveTestDefaults!
  private var domain: ProjectMoveDefaultsDomain!

  override func setUpWithError() throws {
    fixture = try MoveFixture()
    suite = try MoveTestDefaults()
    domain = ProjectMoveDefaultsDomain(name: suite.suitePath, keys: ProjectMoveAppDefaultsTests.keys)
  }

  override func tearDown() {
    suite.remove()
    fixture.remove()
  }

  private var old: String { fixture.oldRoot.path }
  private var new: String { fixture.newRoot.path }

  /// The App's own writes: a string array, a string, and `RememberedTabs.encode`'s data.
  private func storeAsTheAppDoes() {
    suite.defaults.set([old, "/private/tmp/other"], forKey: "recents")
    suite.defaults.set(old + "/App", forKey: "last")
    suite.defaults.set(
      RememberedTabs.encode([old: RememberedTabs(paths: [old + "/a.swift"], activePath: old + "/a.swift")]), forKey: "tabs")
    suite.defaults.set("kept", forKey: "unrelated")
  }

  /// ⟲ (mutant: the writer sets the `before` text) The writer stores each planned value; the App reads the new
  /// paths back in its own forms, and a key the plan does not name is left.
  func testTheAppReadsTheNewPathsBack() throws {
    storeAsTheAppDoes()
    let planned = domain.plan(try fixture.move())
    XCTAssertEqual(planned.changes.map(\.key), ["recents", "last", "tabs"])
    _ = try domain.write(planned.changes)
    let reader = try suite.reopened()
    XCTAssertEqual(reader.stringArray(forKey: "recents"), [new, "/private/tmp/other"])
    XCTAssertEqual(reader.string(forKey: "last"), new + "/App")
    XCTAssertEqual(
      RememberedTabs.decode(reader.data(forKey: "tabs")),
      [new: RememberedTabs(paths: [new + "/a.swift"], activePath: new + "/a.swift")])
    XCTAssertEqual(reader.string(forKey: "unrelated"), "kept")
    XCTAssertEqual(domain.plan(try fixture.move()).changes, [], "a plan made after the write finds nothing old")
  }

  /// ⟲ (mutant: a second write refused because the values are already new) Writing the same changes twice
  /// leaves the same values: a run that goes on writes them again.
  func testWritingTwiceLeavesTheSameValues() throws {
    storeAsTheAppDoes()
    let changes = domain.plan(try fixture.move()).changes
    let first = try domain.write(changes)
    let values = changes.map { domain.value(forKey: $0.key) as? NSObject }
    let second = try domain.write(changes)
    XCTAssertEqual(changes.map { domain.value(forKey: $0.key) as? NSObject }, values)
    XCTAssertEqual(first, second)
  }

  /// ⟲ (mutant: no check of the value before the write) A value that is neither the plan's before nor its after
  /// refuses, and nothing is written.
  func testAValueChangedAfterThePlanRefuses() throws {
    storeAsTheAppDoes()
    let changes = domain.plan(try fixture.move()).changes
    suite.defaults.set(old + "/Other", forKey: "last")
    XCTAssertThrowsError(try domain.write(changes)) { error in
      XCTAssertEqual(error as? ProjectMoveDefaultsProblem, .changed("last"))
    }
    XCTAssertEqual(try suite.reopened().stringArray(forKey: "recents"), [old, "/private/tmp/other"])
  }

  /// The export names every key the domain stores, as `defaults export` prints it; after the write, no old path.
  func testTheExportHoldsTheDomainAfterTheWrite() throws {
    storeAsTheAppDoes()
    XCTAssertTrue(try domain.export().contains("<string>\(old)</string>"))
    let export = try domain.write(domain.plan(try fixture.move()).changes)
    XCTAssertTrue(export.contains("<key>unrelated</key>"))
    XCTAssertTrue(export.contains("<string>\(new)</string>"))
    XCTAssertFalse(export.contains("<string>\(old)"))
  }

  /// ⟲ (mutant: the tab lists scanned as base64) The keys that would still name an old folder after the planned
  /// write: not the planned ones, nor a path in the lanes' folder or elsewhere; with nothing planned, the tab lists
  /// too (their JSON text is scanned).
  func testTheKeysNamingOldFoldersLeaveOutThePlannedOnes() throws {
    storeAsTheAppDoes()
    suite.defaults.set([fixture.lanes.path + "/x", "/private/tmp/y"], forKey: "elsewhere")
    suite.defaults.set(["note": "see " + fixture.worktrees.path + "/fix-1"], forKey: "nested")
    let move = try fixture.move()
    XCTAssertEqual(try domain.keysNamingOldFolders(move, after: domain.plan(move).changes), ["nested"])
    XCTAssertEqual(try domain.keysNamingOldFolders(move, after: []), ["last", "nested", "recents", "tabs"])
  }

  /// ⟲ (mutant: the writer returns the plain export) What the writer returns for the residue scan holds the tab
  /// lists as their JSON text; the plain export holds them as base64 only.
  func testTheScanTextHoldsTheTabListsText() throws {
    storeAsTheAppDoes()
    let scan = try domain.write(domain.plan(try fixture.move()).changes)
    XCTAssertTrue(scan.contains(new + "/a.swift"))
    XCTAssertFalse(try domain.export().contains(new + "/a.swift"))
  }

  func testNoChangesWritesNothingAndExports() throws {
    suite.defaults.set("kept", forKey: "unrelated")
    XCTAssertTrue(try domain.write([]).contains("<key>unrelated</key>"))
  }
}
