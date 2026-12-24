import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import SessionPaneCore
import XCTest

@testable import ProjectMoveCore

/// What the mode printed, in order: each line with its stream.
final class CollectedOutput: ProjectMoveOutput, @unchecked Sendable {
  private let lock = NSLock()
  private var collected: [(isRefusal: Bool, line: String)] = []

  func say(_ line: String) { lock.withLock { collected.append((false, line)) } }
  func refuse(_ line: String) { lock.withLock { collected.append((true, line)) } }

  var lines: [String] { lock.withLock { collected.map(\.line) } }
  var refusals: [String] { lock.withLock { collected.filter(\.isRefusal).map(\.line) } }
}

/// MV2's mode end to end on a synthetic data folder (a Debug run with `--commandos-data-folder`) and a test
/// defaults suite: the contract's first line, the saved plan, the record of a run and none for a refusal before
/// the first change, the nothing-to-change line, and the exit codes.
final class ProjectMoveHeadlessRunTests: XCTestCase {
  private var fixture: MoveFixture!
  private var suite: MoveTestDefaults!
  private var output: CollectedOutput!

  override func setUpWithError() throws {
    fixture = try MoveFixture()
    suite = try MoveTestDefaults()
    output = CollectedOutput()
  }

  override func tearDown() {
    suite.remove()
    fixture.remove()
  }

  private var old: String { fixture.oldRoot.path }
  private var new: String { fixture.newRoot.path }
  private var planFile: URL { fixture.planFile() }
  private var migration: URL { fixture.data.appendingPathComponent(ProjectMoveRecord.folderName, isDirectory: true) }

  private func mode(isDebugBuild: Bool = true) -> ProjectMoveHeadlessRun {
    ProjectMoveHeadlessRun(
      isDebugBuild: isDebugBuild, applicationSupport: fixture.root.appendingPathComponent("support", isDirectory: true),
      defaultsDomain: suite.suitePath, defaultsKeys: ProjectMoveAppDefaultsTests.keys, refusesPathDomains: false,
      identity: StubIdentity.same, output: output)
  }

  private func run(_ words: [String], isDebugBuild: Bool = true) async -> Int32 {
    await mode(isDebugBuild: isDebugBuild).run(["/private/tmp/Corc the Cyborg"] + [ProjectMoveHeadless.flag] + words)
  }

  private func dryRun() async -> Int32 {
    await run([old, new, "--save-plan", planFile.path, "--commandos-data-folder", fixture.data.path])
  }

  private func go() async -> Int32 {
    await run([old, new, "--go", planFile.path, "--commandos-data-folder", fixture.data.path])
  }

  /// A saved session and its messages in the old folder, and the App's recents naming it.
  private func storeState() throws {
    try fixture.saveSessions([fixture.session(project: old)])
    try fixture.messageFolder(for: old)
    suite.defaults.set([old], forKey: "recents")
    suite.defaults.set(old, forKey: "last")
  }

  /// ⟲ (mutant: the usage refusal printed before the first line) The first line comes first, a usage refusal
  /// included, and the words say nothing changed.
  func testTheFirstLineComesFirstEvenForAUsageRefusal() async throws {
    let code = await run([old])
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.usage)
    XCTAssertEqual(output.lines.first, "corc-move-project: format 2")
    XCTAssertEqual(output.refusals.last, "Nothing was changed.")
  }

  /// ⟲ (mutant: the dry run also writes the planned defaults) The dry run saves the plan and prints it; it writes
  /// no record and changes nothing stored, the defaults included.
  func testTheDryRunSavesThePlanAndChangesNothing() async throws {
    try storeState()
    let before = fixture.snapshot()
    let code = await dryRun()
    XCTAssertEqual(code, 0, output.lines.joined(separator: "\n"))
    XCTAssertEqual(output.lines.first, ProjectMoveHeadless.firstLine)
    let saved = try SavedProjectMovePlan.read(from: planFile)
    XCTAssertEqual(saved.plan.defaults.map(\.key), ["last", "recents"])
    XCTAssertEqual(output.lines.last, "The plan is saved in \(planFile.path) (SHA-256 \(saved.sha256)).")
    XCTAssertEqual(fixture.snapshot(), before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: migration.path))
    XCTAssertEqual(try suite.reopened().stringArray(forKey: "recents"), [old])
  }

  /// ⟲ (mutant: no defaults writer given to `go`) `--go` re-keys the stored state and the App's defaults, keeps a
  /// record that says done, and exits 0; a second `--go` finds it done and says there is nothing to change.
  func testGoReKeysThenASecondGoHasNothingToChange() async throws {
    try storeState()
    _ = await dryRun()
    try fixture.moveCodeFolder()
    let code = await go()
    XCTAssertEqual(code, 0, output.lines.joined(separator: "\n"))
    XCTAssertEqual(try fixture.record().result, .done)
    XCTAssertEqual(try fixture.record().planSHA256, try SavedProjectMovePlan.read(from: planFile).sha256)
    XCTAssertEqual(try suite.reopened().stringArray(forKey: "recents"), [new])
    XCTAssertEqual(try suite.reopened().string(forKey: "last"), new)
    let sessions = try AgentSessionDescriptorStore(fileURL: fixture.sources.sessionsFile).load()
    XCTAssertEqual(sessions.map(\.project.url.path), [new])

    let second = CollectedOutput()
    output = second
    let again = await go()
    XCTAssertEqual(again, 0, second.lines.joined(separator: "\n"))
    XCTAssertEqual(second.lines.first, ProjectMoveHeadless.firstLine)
    XCTAssertEqual(second.lines.last, ProjectMoveHeadless.nothingToChangeLine)
    XCTAssertEqual(fixture.names(in: migration).count, 1, "a second --go keeps no second record")
  }

  /// ⟲ (mutant: the nothing-to-change line left out) A saved plan of nothing: `--go` prints the line on its own,
  /// keeps no record, and exits 0.
  func testAPlanOfNothingPrintsTheLineAndKeepsNoRecord() async throws {
    _ = await dryRun()
    try fixture.moveCodeFolder()
    let code = await go()
    XCTAssertEqual(code, 0, output.lines.joined(separator: "\n"))
    XCTAssertTrue(output.lines.contains(ProjectMoveHeadless.nothingToChangeLine))
    XCTAssertFalse(FileManager.default.fileExists(atPath: migration.path))
  }

  /// ⟲ (mutant: the glue writes the defaults before the core's checks) A `--go` that refuses before its first
  /// change exits non-zero with the core's words, keeps no record and leaves the defaults: here the code folder
  /// has not moved yet.
  func testARefusalBeforeTheFirstChangeKeepsNoRecord() async throws {
    try storeState()
    _ = await dryRun()
    let before = fixture.snapshot()
    let code = await go()
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, [ProjectMoveError.oldFolderStillThere(old).description])
    XCTAssertEqual(fixture.snapshot(), before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: migration.path))
    XCTAssertEqual(try suite.reopened().stringArray(forKey: "recents"), [old])
  }

  private var domain: ProjectMoveDefaultsDomain {
    ProjectMoveDefaultsDomain(name: suite.suitePath, keys: ProjectMoveAppDefaultsTests.keys)
  }

  private func settingsLines(_ keys: [String], then: String) -> [String] {
    ProjectMoveWords.settingsNamingOldFolders(domain: suite.suitePath, keys: keys, owned: domain.ownedKeys, then: then)
  }

  /// ⟲ (mutant: no look ahead at the settings) A setting the re-key does not change that names the old folder
  /// would fail `--go`'s residue scan after the folders moved: the dry run refuses it now, saves no plan, and
  /// gives one `defaults delete` line per key (the planned keys are not named).
  func testTheDryRunRefusesASettingThatWouldFailTheLastCheck() async throws {
    try storeState()
    suite.defaults.set(old + "/Scripts", forKey: "other.folder")
    let code = await dryRun()
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, [
      "These settings of Corc the Cyborg name the old folders, and the re-key does not change them. "
        + "With Corc the Cyborg quit, run:",
      "  defaults delete \(suite.suitePath) \"other.folder\"",
      "Then run the dry run again.",
      "Nothing was changed.",
    ])
    XCTAssertFalse(FileManager.default.fileExists(atPath: planFile.path))
  }

  /// ⟲ (mutant: the dry run's look ahead without the plan's old keys) A setting that holds an old KEY (a message
  /// folder's hash), not a path, fails `--go`'s residue scan too: the dry run looks with the plan's old keys, as
  /// `--go` does, refuses, and takes back the plan it saved.
  func testTheDryRunLooksForTheOldKeysToo() async throws {
    try storeState()
    let key = ProjectKey(projectRoot: fixture.oldRoot).rawValue
    suite.defaults.set("ledger " + key, forKey: "other.ledger")
    let code = await dryRun()
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, settingsLines(["other.ledger"], then: "Then run the dry run again.") + ["Nothing was changed."])
    XCTAssertFalse(FileManager.default.fileExists(atPath: planFile.path))
  }

  /// ⟲ (mutant: an owned key gets a delete line) A setting the mode itself rewrites that would still name an old
  /// folder (here the last project stored as a list, which the rewrite leaves) gets no line to run: it is named.
  func testAnOwnedSettingIsNamedNeverDeleted() async throws {
    try storeState()
    suite.defaults.set([old], forKey: "last")
    let code = await dryRun()
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, [
      "The setting last names the old folders even after the re-key changes it; ask corc to look at it.",
      "Then run the dry run again.",
      "Nothing was changed.",
    ])
  }

  /// ⟲ (mutant: no look ahead on --go's first run) A setting added after the dry run is refused by `--go` before
  /// its first change: the same words, no record, nothing moved, the defaults as they were.
  func testGoRefusesASettingAddedAfterTheDryRun() async throws {
    try storeState()
    _ = await dryRun()
    try fixture.moveCodeFolder()
    suite.defaults.set(old + "/Scripts", forKey: "other.folder")
    let before = fixture.snapshot()
    let code = await go()
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, settingsLines(["other.folder"], then: "Then run --go again.") + ["Nothing was changed."])
    XCTAssertEqual(fixture.snapshot(), before)
    XCTAssertFalse(FileManager.default.fileExists(atPath: migration.path))
    XCTAssertEqual(try suite.reopened().stringArray(forKey: "recents"), [old])
  }

  /// ⟲ (mutant: the residue stop names no settings) When the residue scan stops a run that went on from a record
  /// (no look ahead there), the words name the settings in the same shape, and never say nothing was changed.
  func testTheResidueStopNamesTheSettings() async throws {
    try storeState()
    _ = await dryRun()
    try fixture.moveCodeFolder()
    let move = try fixture.move()
    _ = try? await fixture.run(stoppingAfter: "defaults").go(
      savedPlanAt: planFile, defaults: domain.plan(move), defaultsWriter: domain)
    XCTAssertEqual(try fixture.record().result, .failed)
    suite.defaults.set(old + "/Scripts", forKey: "other.folder")
    let code = await go()
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals.first, ProjectMoveError.residueFound(["The settings of Corc the Cyborg still name an old path or key."]).description)
    XCTAssertEqual(Array(output.refusals.dropFirst()), settingsLines(["other.folder"], then: "Then run --go again."))
  }

  /// ⟲ (mutant: no fence) A Debug build refuses the real apps' defaults domains before it reads anything. The test
  /// fences a fake id (never a real domain), and gives no test data folder, so even the mutant stops before a read.
  /// A Release build is not fenced: its domain is the real one.
  func testADebugBuildRefusesTheRealAppsDomains() async throws {
    let fake = "dev.example.mv2-fenced"
    func fenced(_ isDebugBuild: Bool) -> ProjectMoveHeadlessRun {
      ProjectMoveHeadlessRun(
        isDebugBuild: isDebugBuild, applicationSupport: fixture.root.appendingPathComponent("support"), defaultsDomain: fake,
        defaultsKeys: ProjectMoveAppDefaultsTests.keys, fencedDomains: [fake], identity: StubIdentity.same, output: output)
    }
    let words = ["/private/tmp/Corc the Cyborg", ProjectMoveHeadless.flag, old, new, "--save-plan", planFile.path]
    let code = await fenced(true).run(words)
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, ["A Debug build re-keys only a test copy with its own bundle id, never \(fake).", "Nothing was changed."])
    XCTAssertTrue(fenced(true).isFenced(fake.uppercased()), "a defaults domain ignores case")
    let release = CollectedOutput()
    output = release
    _ = await fenced(false).run(words + ["--commandos-data-folder", fixture.data.path])
    XCTAssertEqual(release.refusals.first, "--commandos-data-folder works only in Debug builds.")
  }

  /// ⟲ (mutant: the fence compares exactly) A real app's domain spelled in another case is fenced too: one plist
  /// serves both spellings. The run stops before any read (no test data folder either).
  func testTheFenceIgnoresCase() async throws {
    let other = "DEV.Example.MV2-Fenced"
    let mode = ProjectMoveHeadlessRun(
      isDebugBuild: true, applicationSupport: fixture.root.appendingPathComponent("support"), defaultsDomain: other,
      defaultsKeys: ProjectMoveAppDefaultsTests.keys, fencedDomains: ["dev.example.mv2-fenced"], identity: StubIdentity.same,
      output: output)
    let code = await mode.run(["/private/tmp/Corc the Cyborg", ProjectMoveHeadless.flag, old, new, "--save-plan", planFile.path])
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals.first, "A Debug build re-keys only a test copy with its own bundle id, never \(other).")
  }

  /// ⟲ (mutant: no refusal of a path domain) A Debug build refuses a domain that holds "/", a plist path, before
  /// any read (no test data folder either).
  func testADebugBuildRefusesAPathDomain() async throws {
    let path = fixture.root.appendingPathComponent("prefs/suite").path
    let mode = ProjectMoveHeadlessRun(
      isDebugBuild: true, applicationSupport: fixture.root.appendingPathComponent("support"), defaultsDomain: path,
      defaultsKeys: ProjectMoveAppDefaultsTests.keys, identity: StubIdentity.same, output: output)
    let code = await mode.run(["/private/tmp/Corc the Cyborg", ProjectMoveHeadless.flag, old, new, "--save-plan", planFile.path])
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, ["A Debug build re-keys only a test copy with its own bundle id, never \(path).", "Nothing was changed."])
  }

  /// ⟲ (mutant: an empty default fence) The fence is RN2's list of the real apps' bundle ids, by default, and
  /// refuses path domains.
  func testTheFenceIsRN2sBundleIdentifiers() {
    XCTAssertEqual(ProjectMoveHeadlessRun.realAppDomains, DataFolderOtherApp.bundleIdentifiers)
    let mode = ProjectMoveHeadlessRun(
      isDebugBuild: true, applicationSupport: fixture.root, defaultsDomain: nil, defaultsKeys: [])
    XCTAssertEqual(mode.fencedDomains, DataFolderOtherApp.bundleIdentifiers)
    XCTAssertEqual(mode.fencedDomains.count, 2)
    XCTAssertTrue(mode.refusesPathDomains)
  }

  func testAPlanForOtherFoldersRefuses() async throws {
    _ = await dryRun()
    let other = fixture.parent.appendingPathComponent("elsewhere").path
    let code = await run([old, other, "--go", planFile.path, "--commandos-data-folder", fixture.data.path])
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.refusals, [ProjectMoveError.planFileUnreadable(planFile.path, "it was made for other folders").description])
  }

  /// ⟲ (mutant: the Release build takes the test data folder) A Release run refuses the test data folder before it
  /// reads anything: no plan is saved.
  func testAReleaseRunRefusesTheTestDataFolder() async throws {
    let code = await run([old, new, "--save-plan", planFile.path, "--commandos-data-folder", fixture.data.path], isDebugBuild: false)
    XCTAssertEqual(code, ProjectMoveHeadlessRun.ExitCode.refused)
    XCTAssertEqual(output.lines.first, ProjectMoveHeadless.firstLine)
    XCTAssertEqual(output.refusals, ["--commandos-data-folder works only in Debug builds.", "Nothing was changed."])
    XCTAssertFalse(FileManager.default.fileExists(atPath: planFile.path))
  }

  /// ⟲ (mutant: SIGHUP left out) The mode ignores INT, HUP and TERM, and a closed reader's PIPE. The test puts
  /// each disposition back.
  func testTheStopSignalsAreIgnored() {
    let signals = [SIGINT, SIGHUP, SIGTERM, SIGPIPE]
    var saved: [Int32: sigaction] = [:]
    for number in signals {
      var action = sigaction()
      sigaction(number, nil, &action)
      saved[number] = action
    }
    defer {
      for number in signals {
        var action = saved[number]!
        sigaction(number, &action, nil)
      }
    }
    ProjectMoveHeadlessRun.ignoreStopSignals()
    for number in signals {
      var action = sigaction()
      sigaction(number, nil, &action)
      XCTAssertEqual(unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self), unsafeBitCast(SIG_IGN, to: Int.self), "signal \(number)")
    }
  }
}
