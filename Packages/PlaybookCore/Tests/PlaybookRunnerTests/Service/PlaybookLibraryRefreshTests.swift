import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// QA pass 3 B2: an edit to a `PLAYBOOK.md` (target, model, time limit, schedule) stayed out of the
/// Playbooks window for minutes, and an On playbook's Needs review only showed after the window was
/// reopened. The library was scanned at launch, on wake, when the window opened and every 15 minutes,
/// so a tick never saw an edit. A cheap look at the playbook files (no git, no parsing) now runs each
/// tick and whenever the window asks, and a change scans again.
@MainActor
final class PlaybookLibraryRefreshTests: XCTestCase {
  private var fixture: ServiceFixture!
  private let monday7 = ServiceFixture.monday7am

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    fixture?.remove()
  }

  private func row(_ engine: PlaybookEngine, _ key: PlaybookKey) -> PlaybookRowSnapshot? {
    engine.snapshot.projects.flatMap(\.rows).first { $0.key == key }
  }

  private func tick(_ engine: PlaybookEngine, at date: Date) async {
    fixture.clock.set(date)
    await engine.tick()
  }

  /// ⟲ A saved edit shows at the next tick, minutes before the 15-minute scan: the row's definition
  /// changes, and an On playbook whose spend lines changed turns Needs review.
  func testAnEditShowsAtTheNextTick() async throws {
    let project = try fixture.project("app", playbooks: ["a": "daily 08:00"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(key)
    let before = try XCTUnwrap(row(engine, key)?.definition)

    try fixture.writePlaybook("a", schedule: "daily 09:00", in: project, extra: "time-limit: 15m\n")
    await tick(engine, at: monday7.plus(minutes: 1))

    let after = try XCTUnwrap(row(engine, key))
    XCTAssertNotEqual(after.definition?.schedule, before.schedule, "the edit did not show at the next tick")
    XCTAssertEqual(after.definition?.timeLimitMinutes, 15)
    XCTAssertEqual(fixture.record(key)?.mode, .needsReview)
    XCTAssertEqual(after.chip, .needsReview)
  }

  /// ⟲ A new playbook folder and a deleted one show at the next tick too.
  func testAnAddedAndARemovedPlaybookShowAtTheNextTick() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual", "b": "manual"])
    let engine = fixture.makeEngine()
    await engine.start()

    try fixture.writePlaybook("c", schedule: "manual", in: project)
    try FileManager.default.removeItem(at: project.appendingPathComponent(".commandos/playbooks/b"))
    await tick(engine, at: monday7.plus(minutes: 1))

    XCTAssertEqual(row(engine, fixture.key("c", in: project))?.chip, .off)
    XCTAssertEqual(row(engine, fixture.key("b", in: project))?.chip, .missing)
  }

  /// ⟲ The look is cheap: with nothing changed, ticks do not scan again (a scan runs git for every
  /// recent) until the 15-minute scan is due.
  func testUnchangedFilesAreNotScannedAgainEachTick() async throws {
    try fixture.project("app", playbooks: ["a": "manual"])
    let engine = fixture.makeEngine()
    await engine.start()
    let scansAtLaunch = fixture.scans.count

    for minutes in [1.0, 2.0, 3.0, 14.0] { await tick(engine, at: monday7.plus(minutes: minutes)) }
    XCTAssertEqual(fixture.scans.count, scansAtLaunch)

    await tick(engine, at: monday7.plus(minutes: 15))
    XCTAssertEqual(fixture.scans.count, scansAtLaunch + 1, "the 15-minute scan did not run")
  }

  /// ⟲ The window's own check (every few seconds while it is open) scans only after a change, with
  /// no tick: Edit Playbook ▸ ⌘S shows in the open window within seconds.
  func testTheWindowsCheckScansOnlyAfterAChange() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    let scansAtLaunch = fixture.scans.count

    await engine.refreshIfFilesChanged()
    XCTAssertEqual(fixture.scans.count, scansAtLaunch)

    try fixture.writePlaybook("a", schedule: "manual", in: project, extra: "model: opus\n")
    await engine.refreshIfFilesChanged()
    XCTAssertEqual(fixture.scans.count, scansAtLaunch + 1)
    XCTAssertEqual(row(engine, key)?.definition?.model, .named("opus"))

    await engine.refreshIfFilesChanged()
    XCTAssertEqual(fixture.scans.count, scansAtLaunch + 1)
  }

  /// ⟲ An edit that keeps the file's size and inode (08:00 → 09:00, written in place) is seen too: the
  /// look compares modification times, not only sizes.
  func testASameSizeEditInPlaceIsSeen() async throws {
    let project = try fixture.project("app", playbooks: ["a": "daily 08:00"])
    let key = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    let file = project.appendingPathComponent(".commandos/playbooks/a/PLAYBOOK.md")
    let before = try FileManager.default.attributesOfItem(atPath: file.path)

    let handle = try FileHandle(forUpdating: file)
    let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "08:00", with: "09:00")
    try handle.write(contentsOf: Data(text.utf8))
    try handle.close()
    let after = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual(after[.size] as? Int, before[.size] as? Int)
    XCTAssertEqual(after[.systemFileNumber] as? Int, before[.systemFileNumber] as? Int)

    await engine.refreshIfFilesChanged()
    XCTAssertEqual(row(engine, key)?.definition?.schedule.displayText, "Every day at 09:00")
  }

  /// ⟲ review-pbfix LOW-1: a file saved, made or deleted in the project's root (an editor's save of
  /// README.md, a build output, .DS_Store) is not a playbook change, so it never costs a full scan.
  func testARootFileChangeDoesNotScan() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let engine = fixture.makeEngine()
    await engine.start()
    let base = fixture.scans.count

    let notes = project.appendingPathComponent("notes.txt")
    try Data("x".utf8).write(to: notes)
    await engine.refreshIfFilesChanged()
    try Data("y".utf8).write(to: notes, options: .atomic)
    await tick(engine, at: monday7.plus(minutes: 1))
    try FileManager.default.removeItem(at: notes)
    await engine.refreshIfFilesChanged()

    XCTAssertEqual(fixture.scans.count, base)
  }

  /// ⟲ review-pbfix LOW-1: one look or scan at a time. While a scan runs (a slow git), the window's
  /// next look and a tick neither look again nor queue a second scan.
  func testNoSecondLookOrScanWhileAScanRuns() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let engine = fixture.makeEngine()
    await engine.start()
    let base = fixture.scans.count
    let slowGit = Gate()
    defer { slowGit.open() }
    fixture.scanHold.gate = slowGit

    try fixture.writePlaybook("a", schedule: "manual", in: project, extra: "model: opus\n")
    let first = Task { await engine.refreshIfFilesChanged() }
    let deadline = Date().addingTimeInterval(5)
    while fixture.scans.count == base, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(fixture.scans.count, base + 1, "the first look did not start a scan")

    await engine.refreshIfFilesChanged()
    await tick(engine, at: monday7.plus(minutes: 1))
    slowGit.open()
    await first.value

    XCTAssertEqual(fixture.scans.count, base + 1)
  }

  /// ⟲ review-pbfix round 2 LOW-B: a look during a scan that something else started — the window
  /// opening (`scanNow`) or a tick's 15-minute scan — returns at once and queues no second scan.
  func testALookDuringAScanStartedElsewhereDoesNotScanAgain() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let engine = fixture.makeEngine()
    await engine.start()
    let starters: [(String, () async -> Void)] = [
      ("the window opening", { await engine.scanNow() }),
      ("a tick's 15-minute scan", { await self.tick(engine, at: self.monday7.plus(minutes: 15)) }),
    ]
    for (index, (what, startScan)) in starters.enumerated() {
      let base = fixture.scans.count
      let slowGit = Gate()
      defer { slowGit.open() }
      fixture.scanHold.gate = slowGit
      try fixture.writePlaybook("a", schedule: "manual", in: project, extra: "time-limit: \(10 + index)m\n")

      let scan = Task { await startScan() }
      let deadline = Date().addingTimeInterval(5)
      while fixture.scans.count == base, Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
      XCTAssertEqual(fixture.scans.count, base + 1, "\(what) did not start a scan")
      let look = Task { await engine.refreshIfFilesChanged() }
      try? await Task.sleep(for: .milliseconds(50))
      slowGit.open()
      await scan.value
      await look.value

      XCTAssertEqual(fixture.scans.count, base + 1, "a look during \(what)'s scan scanned again")
    }
  }

  /// A project added to the recents shows at the next look as well.
  func testANewRecentShowsAtTheNextLook() async throws {
    try fixture.project("one", playbooks: ["a": "manual"])
    let engine = fixture.makeEngine()
    await engine.start()

    let second = try fixture.project("two", playbooks: ["b": "manual"])
    await engine.refreshIfFilesChanged()

    XCTAssertEqual(row(engine, fixture.key("b", in: second))?.chip, .off)
  }
}
