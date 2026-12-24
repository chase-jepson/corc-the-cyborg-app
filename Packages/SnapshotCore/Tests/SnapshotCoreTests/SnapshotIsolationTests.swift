import Foundation
import XCTest

@testable import SnapshotCore

/// The guard is what keeps a snapshot run away from Chase's real CommandOS state: each rule is pinned
/// on its own, so removing one fails exactly one test.
final class SnapshotIsolationTests: XCTestCase {
  private let run = SnapshotRun(root: URL(fileURLWithPath: "/private/tmp/commandos-snapshot/run-7", isDirectory: true))

  private func facts(
    bundleIdentifier: String? = "dev.commandos.app.snapshot",
    home: String = "/private/tmp/commandos-snapshot/run-7/home",
    applicationSupport: String = "/private/tmp/commandos-snapshot/run-7/home/Library/Application Support",
    defaultsSuite: String = "/private/tmp/commandos-snapshot/run-7/prefs/dev.commandos.snapshot",
    resolvedRunRoot: String? = nil, symlinks: [String] = [], homeEntries: [String] = [],
    preexisting: [String] = []
  ) -> SnapshotEnvironmentFacts {
    SnapshotEnvironmentFacts(
      bundleIdentifier: bundleIdentifier, homeDirectory: home, applicationSupportDirectory: applicationSupport,
      defaultsSuitePath: defaultsSuite, resolvedRunRoot: resolvedRunRoot, accountHome: accountHome,
      symlinks: symlinks, homeEntries: homeEntries, preexisting: preexisting)
  }

  /// A stand-in for the user's real home that is not a /Users path (the publication scan).
  private let accountHome = "/private/var/account-home"

  func testAnIsolatedRunIsAllowed() {
    XCTAssertEqual(SnapshotIsolation.refusals(run: run, facts: facts()), [])
  }

  func testTheTmpAliasIsTheSameFolder() {
    // NSHomeDirectory() reports /tmp/... for a home under /private/tmp.
    XCTAssertEqual(
      SnapshotIsolation.refusals(run: run, facts: facts(home: "/tmp/commandos-snapshot/run-7/home")), [])
  }

  func testTheRealAppsBundleIdentifierIsRefused() {
    let refusals = SnapshotIsolation.refusals(run: run, facts: facts(bundleIdentifier: "dev.commandos.app"))
    XCTAssertEqual(refusals.count, 1)
    XCTAssertTrue(refusals[0].contains("dev.commandos.app"), refusals[0])
  }

  func testAnUnknownBundleIdentifierIsRefused() {
    XCTAssertEqual(SnapshotIsolation.refusals(run: run, facts: facts(bundleIdentifier: nil)).count, 1)
  }

  func testTheRealHomeIsRefused() {
    let realHome = FileManager.default.homeDirectoryForCurrentUser.path
    let refusals = SnapshotIsolation.refusals(run: run, facts: facts(home: realHome))
    XCTAssertEqual(refusals.count, 1)
    XCTAssertTrue(refusals[0].contains("CFFIXED_USER_HOME"), refusals[0])
  }

  func testAHomeElsewhereInTheRunFolderIsRefused() {
    XCTAssertEqual(
      SnapshotIsolation.refusals(run: run, facts: facts(home: "/private/tmp/commandos-snapshot/run-7")).count, 1)
  }

  func testApplicationSupportOutsideTheRunIsRefused() {
    let realSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path
    XCTAssertEqual(SnapshotIsolation.refusals(run: run, facts: facts(applicationSupport: realSupport)).count, 1)
  }

  func testADefaultsSuiteOutsideTheRunIsRefused() {
    XCTAssertEqual(
      SnapshotIsolation.refusals(run: run, facts: facts(defaultsSuite: "dev.commandos.snapshot")).count, 1)
    XCTAssertEqual(
      SnapshotIsolation.refusals(
        run: run, facts: facts(defaultsSuite: "/private/tmp/commandos-snapshot/run-7/../run-8/prefs/x")
      ).count, 1)
  }

  func testARunFolderOutsideTheSnapshotParentIsRefused() {
    for root in [
      "/private/tmp/elsewhere/run-7", "/private/tmp/commandos-snapshot", "/private/tmp/commandos-snapshot/../run-7",
      "/private/tmp/commandos-snapshot-evil/run-7",
    ] {
      let other = SnapshotRun(root: URL(fileURLWithPath: root, isDirectory: true))
      let inside = "\(other.root.path)/home"
      let refusals = SnapshotIsolation.refusals(
        run: other,
        facts: facts(
          home: other.homeURL.path, applicationSupport: "\(inside)/Library/Application Support",
          defaultsSuite: other.defaultsSuitePath))
      XCTAssertEqual(refusals.count, 1, "\(root): \(refusals)")
    }
  }

  func testASymlinkedRunFolderOrHomeIsRefused() {
    let refusals = SnapshotIsolation.refusals(
      run: run, facts: facts(symlinks: ["/private/tmp/commandos-snapshot/run-7/home"]))
    XCTAssertEqual(refusals.count, 1)
    XCTAssertTrue(refusals[0].contains("symlink"), refusals[0])
  }

  /// A run folder that resolves elsewhere is judged where it resolves.
  func testTheRunFolderIsJudgedWhereItResolves() {
    let refusals = SnapshotIsolation.refusals(
      run: run, facts: facts(resolvedRunRoot: "/private/tmp/elsewhere/run-7"))
    XCTAssertTrue(refusals.contains { $0.contains("is not inside") }, "\(refusals)")
  }

  func testTheAccountsRealHomeIsRefusedEvenInsideTheRun() {
    let inside = "/private/tmp/commandos-snapshot/run-7/home"
    let facts = SnapshotEnvironmentFacts(
      bundleIdentifier: "dev.commandos.app.snapshot", homeDirectory: inside,
      applicationSupportDirectory: "\(inside)/Library/Application Support",
      defaultsSuitePath: "/private/tmp/commandos-snapshot/run-7/prefs/dev.commandos.snapshot", accountHome: inside)
    let refusals = SnapshotIsolation.refusals(run: run, facts: facts)
    XCTAssertEqual(refusals.count, 1)
    XCTAssertTrue(refusals[0].contains("real home"), refusals[0])
    let unknown = SnapshotEnvironmentFacts(
      bundleIdentifier: facts.bundleIdentifier, homeDirectory: facts.homeDirectory,
      applicationSupportDirectory: facts.applicationSupportDirectory, defaultsSuitePath: facts.defaultsSuitePath,
      accountHome: "")
    XCTAssertEqual(SnapshotIsolation.refusals(run: run, facts: unknown).count, 1, "an unknown account home")
  }

  /// The run writes into its home and its own folders; anything already there (a planted
  /// `.local` → the real `~/.local`) could redirect those writes.
  func testARunHomeThatIsNotEmptyIsRefused() {
    let refusals = SnapshotIsolation.refusals(run: run, facts: facts(homeEntries: [".local"]))
    XCTAssertEqual(refusals.count, 1)
    XCTAssertTrue(refusals[0].contains(".local"), refusals[0])
  }

  func testFoldersTheRunCreatesMustNotExistYet() {
    let refusals = SnapshotIsolation.refusals(run: run, facts: facts(preexisting: ["out", "prefs"]))
    XCTAssertEqual(refusals.count, 1)
    XCTAssertTrue(refusals[0].contains("out") && refusals[0].contains("prefs"), refusals[0])
  }

  func testCanonicalPathsNeverTouchTheDisk() {
    XCTAssertEqual(SnapshotIsolation.canonical("/tmp/a/./b/../c/"), "/private/tmp/a/c")
    XCTAssertEqual(SnapshotIsolation.canonical("/var/folders/x"), "/private/var/folders/x")
    XCTAssertEqual(SnapshotIsolation.canonical("/private/tmp"), "/private/tmp")
    XCTAssertEqual(SnapshotIsolation.canonical("/tmpfiles/x"), "/tmpfiles/x")
  }
}
