import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// Which launch moves the data folder and switches the theme (plan §4.2's first rows, §4.9, RN2 #3, #4, #7):
/// only Release on this Mac's folder; in Debug only the rehearsal, on a fake Application Support folder, and the
/// theme only with a defaults suite of its own too. No folder here is read: the plans are pure.
final class DataFolderLaunchPlanTests: XCTestCase {
  private let thisMac = URL(fileURLWithPath: "/private/tmp/rn2-plan/this-mac/Application Support", isDirectory: true)
  private let fake = URL(fileURLWithPath: "/private/tmp/rn2-plan/rehearsal/Application Support", isDirectory: true)
  private let override = URL(fileURLWithPath: "/private/tmp/rn2-plan/override/data", isDirectory: true)

  private func debug(
    snapshot: Bool = false, override: URL? = nil, root: URL? = nil, ownDefaults: Bool = false
  ) -> Result<DataFolderLaunchPlan, DataFolderLaunchProblem> {
    DataFolderLaunchPlan.debug(
      thisMac: thisMac, isSnapshot: snapshot, override: override, migrationRoot: root, hasOwnDefaults: ownDefaults)
  }

  // MARK: Release

  /// ⟲ A Release launch moves this Mac's folder and switches the theme after it.
  func testReleaseMigratesThisMacsFolderAndSwitchesTheTheme() {
    XCTAssertEqual(
      DataFolderLaunchPlan.release(thisMac: thisMac, isSnapshot: false),
      DataFolderLaunchPlan(kind: .migrating, in: thisMac, switchesTheme: true))
  }

  /// ⟲ A snapshot run never moves and never switches, Release or Debug.
  func testASnapshotRunNeverMovesOrSwitches() throws {
    let release = DataFolderLaunchPlan.release(thisMac: thisMac, isSnapshot: true)
    let debug = try debug(snapshot: true, root: fake, ownDefaults: true).get()
    for plan in [release, debug] {
      guard case .snapshotRun = plan.kind else { return XCTFail("not a snapshot run: \(plan.kind)") }
      XCTAssertFalse(plan.switchesTheme)
    }
  }

  /// ⟲ A Release launch refuses the Debug data folder and every `--corc-` flag, by the flag as given; the
  /// executable's own path and the normal AppKit arguments pass.
  func testReleaseRefusesTheDebugFlags() {
    let app = "/Applications/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg"
    XCTAssertNil(DataFolderLaunchPlan.releaseRefusal(in: [app]))
    XCTAssertNil(DataFolderLaunchPlan.releaseRefusal(in: [app, "-NSDocumentRevisionsDebugMode", "YES"]))
    XCTAssertNil(DataFolderLaunchPlan.releaseRefusal(in: ["--corc-is-the-executable"]))
    for flag in [
      DataFolderRehearsalFlags.migrationRoot, DataFolderRehearsalFlags.defaultsSuite, "--corc-anything",
      CommandOSDataFolder.overrideArgument, "\(CommandOSDataFolder.overrideArgument)=/private/tmp/x",
    ] {
      XCTAssertEqual(
        DataFolderLaunchPlan.releaseRefusal(in: [app, flag, "/private/tmp/x"]), "\(flag) works only in Debug builds.",
        flag)
    }
  }

  // MARK: Debug

  /// ⟲ A Debug launch with neither rehearsal flag never moves and never switches the theme (RN2 #3, #7).
  func testADebugLaunchWithoutTheFlagsNeverMovesOrSwitches() throws {
    let plan = try debug().get()
    XCTAssertEqual(plan, DataFolderLaunchPlan(kind: .debugWithoutMigrationRoot, in: thisMac, switchesTheme: false))
  }

  /// ⟲ A defaults suite alone switches nothing: no move, no record, no theme.
  func testADefaultsSuiteAloneSwitchesNothing() throws {
    XCTAssertEqual(
      try debug(ownDefaults: true).get(),
      DataFolderLaunchPlan(kind: .debugWithoutMigrationRoot, in: thisMac, switchesTheme: false))
  }

  /// ⟲ The migration root alone moves the fake folder, and never switches the theme: the Debug build's own
  /// defaults domain is not the rehearsal's.
  func testTheMigrationRootAloneMovesTheFakeFolderOnly() throws {
    XCTAssertEqual(try debug(root: fake).get(), DataFolderLaunchPlan(kind: .migrating, in: fake, switchesTheme: false))
  }

  /// ⟲ Both rehearsal flags: the fake folder moves and the theme switches into the run's own defaults.
  func testBothRehearsalFlagsMoveAndSwitch() throws {
    XCTAssertEqual(
      try debug(root: fake, ownDefaults: true).get(),
      DataFolderLaunchPlan(kind: .migrating, in: fake, switchesTheme: true))
  }

  /// The Debug override is the folder; it never moves and never switches.
  func testTheOverrideIsTheFolder() throws {
    XCTAssertEqual(
      try debug(override: override, ownDefaults: true).get(),
      DataFolderLaunchPlan(kind: .debugOverride(override), in: thisMac, switchesTheme: false))
  }

  /// ⟲ The override and the migration root together stop the launch.
  func testTheOverrideAndTheMigrationRootTogetherStop() {
    XCTAssertEqual(debug(override: override, root: fake), .failure(.overrideAndMigrationRoot))
    XCTAssertEqual(
      DataFolderLaunchProblem.overrideAndMigrationRoot.description,
      "Pass --commandos-data-folder or --corc-migration-root, not both.")
  }

  /// ⟲ A migration root that is this Mac's own Application Support folder — as written, in another case, or
  /// through a link — stops the launch: the rehearsal would move the real data folder.
  func testAMigrationRootThatIsThisMacsFolderStops() throws {
    let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("rn2-plan-\(UUID().uuidString.prefix(8))", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let real = base.appendingPathComponent("Application Support", isDirectory: true)
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    let link = base.appendingPathComponent("looks-fake")
    XCTAssertEqual(symlink(real.path, link.path), 0)
    let plan = { (root: URL) in
      DataFolderLaunchPlan.debug(
        thisMac: real, isSnapshot: false, override: nil, migrationRoot: root, hasOwnDefaults: true)
    }
    for root in [real, URL(fileURLWithPath: real.path.uppercased()), link, real.appendingPathComponent("x/..")] {
      XCTAssertEqual(plan(root), .failure(.migrationRootIsThisMac(root.path)), root.path)
    }
    let other = base.appendingPathComponent("rehearsal", isDirectory: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    XCTAssertEqual(try plan(other).get().kind, .migrating)
  }

  // MARK: The flags

  /// ⟲ The rehearsal flags read a full path, once, as the data folder override does.
  func testTheRehearsalFlagsReadAFullPathOnce() {
    let root = DataFolderRehearsalFlags.migrationRoot
    let suite = DataFolderRehearsalFlags.defaultsSuite
    XCTAssertEqual(DataFolderRehearsalFlags.migrationRoot(in: ["app"]), .success(nil))
    XCTAssertEqual(
      DataFolderRehearsalFlags.migrationRoot(in: ["app", root, fake.path], isFile: { _ in false }), .success(fake))
    XCTAssertEqual(DataFolderRehearsalFlags.migrationRoot(in: ["app", root, "rel"]), .failure(.notAbsolute("rel")))
    XCTAssertEqual(DataFolderRehearsalFlags.migrationRoot(in: ["app", root]), .failure(.missingPath))
    XCTAssertEqual(
      DataFolderRehearsalFlags.migrationRoot(in: ["app", root, "/a", root, "/b"]), .failure(.repeated))
    XCTAssertEqual(
      DataFolderRehearsalFlags.migrationRoot(in: ["app", "\(root)=/a"]), .failure(.malformed("\(root)=/a")))
    XCTAssertEqual(
      DataFolderRehearsalFlags.migrationRoot(in: ["app", root, "/private/tmp/../etc"]),
      .failure(.unsafePath("/private/tmp/../etc")))
    XCTAssertEqual(
      DataFolderRehearsalFlags.defaultsSuite(in: ["app", suite, "/private/tmp/rn2/prefs/suite"]),
      .success("/private/tmp/rn2/prefs/suite"))
    XCTAssertEqual(DataFolderRehearsalFlags.defaultsSuite(in: ["app", suite, "suite"]), .failure(.notAbsolute("suite")))
    XCTAssertEqual(DataFolderRehearsalFlags.defaultsSuite(in: ["app"]), .success(nil))
    XCTAssertEqual(
      CommandOSDataFolder.OverrideProblem.missingPath.description(for: suite),
      "--corc-defaults-suite needs a path. Pass --corc-defaults-suite followed by a full path, once.")
  }

  // MARK: The defaults suite (review-rn2 L3)

  /// A FAKE Preferences folder under /private/tmp that holds the Release domain's file (the Debug one is not made
  /// yet), and a folder of the rehearsal's own beside it. Never this Mac's Preferences folder.
  private func fakePreferences() throws -> (base: URL, preferences: URL, own: URL) {
    let base = URL(fileURLWithPath: "/private/tmp/rn2-suite-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let preferences = base.appendingPathComponent("Library/Preferences", isDirectory: true)
    let own = base.appendingPathComponent("rehearsal", isDirectory: true)
    for folder in [preferences, own] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    try Data("<plist/>".utf8).write(to: preferences.appendingPathComponent("dev.commandos.app.plist"))
    return (base, preferences, own)
  }

  /// ⟲ A suite that is the app's own Release or Debug domain in the Preferences folder is refused: by its suite
  /// path, its file's path, in another case, through a link to the file, or through a link to the folder — the
  /// Debug domain's file too, though it is not made yet.
  func testTheDefaultsSuiteRefusesThisMacsOwnDomain() throws {
    let (base, preferences, own) = try fakePreferences()
    defer { try? FileManager.default.removeItem(at: base) }
    let fileManager = FileManager.default
    try fileManager.createSymbolicLink(
      at: own.appendingPathComponent("linked.plist"),
      withDestinationURL: preferences.appendingPathComponent("dev.commandos.app.plist"))
    try fileManager.createSymbolicLink(at: own.appendingPathComponent("prefs"), withDestinationURL: preferences)
    let refused = [
      preferences.appendingPathComponent("dev.commandos.app").path,
      preferences.appendingPathComponent("dev.commandos.app.plist").path,
      preferences.appendingPathComponent("dev.commandos.app.debug").path,
      preferences.appendingPathComponent("DEV.CommandOS.App").path,
      own.appendingPathComponent("linked").path,
      own.appendingPathComponent("prefs/dev.commandos.app").path,
      own.appendingPathComponent("prefs/dev.commandos.app.debug").path,
    ]
    for suite in refused {
      XCTAssertEqual(
        DataFolderRehearsalFlags.refusal(ofDefaultsSuite: suite, preferences: [preferences]),
        .defaultsSuiteIsThisMac(suite), suite)
    }
    XCTAssertEqual(
      DataFolderLaunchProblem.defaultsSuiteIsThisMac("/private/tmp/x/dev.commandos.app").description,
      "/private/tmp/x/dev.commandos.app is this Mac's own Corc settings. Pass --corc-defaults-suite a fake one.")
  }

  /// ⟲ A suite of the rehearsal's own is used: another name in the Preferences folder, the app's name in another
  /// folder, a suite not made yet. The check reads nothing in the suite and writes nothing.
  func testTheDefaultsSuiteAcceptsASuiteOfItsOwn() throws {
    let (base, preferences, own) = try fakePreferences()
    defer { try? FileManager.default.removeItem(at: base) }
    let before = try FileManager.default.subpathsOfDirectory(atPath: base.path).sorted()
    let accepted = [
      own.appendingPathComponent("suite").path,
      own.appendingPathComponent("dev.commandos.app").path,
      preferences.appendingPathComponent("dev.commandos.app.snapshot").path,
      base.appendingPathComponent("not-made/dev.commandos.app").path,
    ]
    for suite in accepted {
      XCTAssertNil(DataFolderRehearsalFlags.refusal(ofDefaultsSuite: suite, preferences: [preferences]), suite)
    }
    XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: base.path).sorted(), before)
  }

  /// ⟲ (review-rn2b LOW-2) The App's Preferences folders are this run's home's AND the account's real home's: a
  /// source pin, since no test may call the real one (the scan bans its name in test code).
  func testThisMacsPreferencesAreTheRunsHomeAndTheAccountsHome() throws {
    let file = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/CommandOSShell/DataFolderRehearsal.swift")
    let code = ToolbarSourcePin.withoutComments(try String(contentsOf: file, encoding: .utf8))
    let start = try XCTUnwrap(code.range(of: "public static var thisMacPreferences: [URL] {\n"), "no thisMacPreferences")
    let end = try XCTUnwrap(code.range(of: "\n  }\n", range: start.upperBound..<code.endIndex))
    XCTAssertEqual(
      String(code[start.upperBound..<end.lowerBound]),
      """
          var homes = [NSHomeDirectory()]
          if let account = getpwuid(getuid()), let home = account.pointee.pw_dir { homes.append(String(cString: home)) }
          return homes.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent("Library/Preferences", isDirectory: true)
          }
      """)
  }

  // MARK: The running-app signal

  /// ⟲ (review-r1 L2) Another running app counts by EITHER bundle id, the Release or the Debug build; this
  /// process, other apps and an app with no id do not.
  func testAnotherAppCountsByEitherBundleId() {
    let me: Int32 = 100
    func running(_ apps: [(String?, Int32)]) -> Bool {
      DataFolderOtherApp.isRunning(
        in: apps.map { DataFolderOtherApp.RunningApp(bundleIdentifier: $0.0, processIdentifier: $0.1) },
        thisProcess: me)
    }
    XCTAssertTrue(running([("dev.commandos.app", 200)]))
    XCTAssertTrue(running([("dev.commandos.app.debug", 201)]))
    XCTAssertFalse(running([("dev.commandos.app", me), ("dev.commandos.app.debug", me)]))
    XCTAssertFalse(running([("dev.commandos.app.v1qa", 202), ("dev.commandos.app.snapshot", 203), (nil, 204)]))
    XCTAssertFalse(running([("com.apple.finder", 205)]))
  }
}
