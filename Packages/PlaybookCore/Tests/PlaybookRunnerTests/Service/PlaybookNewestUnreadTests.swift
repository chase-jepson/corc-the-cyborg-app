import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// Chase 2026-10-01 (QA-1): the toolbar's Playbooks button opens the window at the newest unread run.
/// With none, at the newest self-paused playbook (orchestrator, 2026-10-01). With neither, as it was.
/// The library names that run (`toolbarRun`); the app only reveals it. Pure: the builder.
final class PlaybookNewestUnreadTests: XCTestCase {
  private let monday7 = ServiceFixture.monday7am

  private func key(_ project: Int, _ id: String) -> PlaybookKey {
    PlaybookKey(repository: "/private/tmp/commandos-test/p\(project)", projectSubpath: "", id: id)
  }

  /// A listed project with these playbooks.
  private func project(_ index: Int, _ ids: [String]) throws -> ScannedProject {
    let folder = URL(fileURLWithPath: "/private/tmp/commandos-test/p\(index)")
    let definition = try PlaybookParser.parse(id: "a", text: "---\nrole: R\nschedule: manual\n---\nJob.\n")
    return ScannedProject(
      folder: folder,
      place: .listed(ProjectRepository(repository: folder.path, projectSubpath: "", isLinkedWorktree: false)),
      playbooks: ids.map { id in
        ScannedPlaybook(
          key: key(index, id), fileURL: folder.appendingPathComponent(".commandos/playbooks/\(id)/PLAYBOOK.md"),
          result: .valid(definition))
      },
      unreadable: nil)
  }

  /// A finished run: unread (a failure is news, D2) or read (a stop by Chase is quiet), or the failure
  /// that paused its playbook, already read.
  private func run(
    _ key: PlaybookKey, _ runID: String, minutes: Double, isUnread: Bool, pausedItself: Bool = false
  ) -> PlaybookRunRecord {
    let started = monday7.plus(minutes: minutes)
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: key.repository, trigger: .runNow, slot: nil, startedAt: started
    ).finished(
      PlaybookRunOutcome(isUnread || pausedItself ? .failed(reason: "x") : .stopped), at: started.plus(minutes: 1),
      pausedItself: pausedItself)
    record.isUnread = isUnread
    return record
  }

  private var selfPaused: PlaybookRecord {
    PlaybookRecord.discovered.turningOn(now: monday7, spendHash: "h")
      .finishingRun(PlaybookRunOutcome(.failed(reason: "x"), isFenceBreach: true))
  }

  private func build(
    _ projects: [ScannedProject], runs: [PlaybookKey: [PlaybookRunRecord]], states: PlaybookStates = PlaybookStates()
  ) -> PlaybookLibrarySnapshot {
    PlaybookLibraryBuilder.build(
      PlaybookLibraryBuilder.Input(
        scan: PlaybookLibraryScan(projects: projects), state: .readable(states), runs: runs, queued: [], inFlight: nil,
        nextRuns: [:], openedFolders: [:], isSchedulerElsewhere: false, isUsageOn: true, lastScanned: monday7))
  }

  /// ⟲ The newest unread run of every playbook of every project: not an older unread run, and not a
  /// newer run that was read. Here it is not its playbook's last run either.
  func testTheNewestUnreadRunAcrossEveryPlaybookAndProject() throws {
    let (a, b, c) = (key(0, "a"), key(0, "b"), key(1, "c"))
    let runs = [
      a: [run(a, "a2", minutes: 30, isUnread: false), run(a, "a1", minutes: 10, isUnread: true)],
      b: [run(b, "b1", minutes: 40, isUnread: false)],
      c: [run(c, "c2", minutes: 50, isUnread: false), run(c, "c1", minutes: 20, isUnread: true)],
    ]

    let snapshot = build([try project(0, ["a", "b"]), try project(1, ["c"])], runs: runs)

    XCTAssertEqual(snapshot.toolbarRun?.runID, "c1")
    XCTAssertTrue(snapshot.hasUnread)
    XCTAssertTrue(snapshot.hasUnreadRun)
    XCTAssertEqual(
      build([try project(0, ["a", "b"])], runs: runs).toolbarRun?.runID, "a1", "only project 0 is listed")
  }

  /// Two unread runs that started together: the run store's newest-first order (started, then run id).
  func testATieGoesToTheRunStoresNewestFirstOrder() throws {
    let (a, b) = (key(0, "a"), key(0, "b"))
    let runs = [
      a: [run(a, "2026-09-28-071000-zz99", minutes: 10, isUnread: true)],
      b: [run(b, "2026-09-28-071000-aa11", minutes: 10, isUnread: true)],
    ]

    XCTAssertEqual(build([try project(0, ["a", "b"])], runs: runs).toolbarRun?.runID, "2026-09-28-071000-zz99")
  }

  /// ⟲ No unread run but self-paused playbooks lighting the dot: the newest pause — the run that paused
  /// it, of every listed playbook — so the window opens with that playbook selected. A playbook Chase
  /// paused, with a newer run, is not one.
  func testWithNoUnreadRunTheNewestSelfPauseIsShown() throws {
    let (a, b, c) = (key(0, "a"), key(0, "b"), key(1, "c"))
    XCTAssertTrue(selfPaused.isSelfPaused)
    let states = PlaybookStates().setting(selfPaused, for: a).setting(selfPaused.resuming(now: monday7).pausing(), for: b)
      .setting(selfPaused, for: c)
    let runs = [
      a: [run(a, "a1", minutes: 10, isUnread: false, pausedItself: true)],
      b: [run(b, "b1", minutes: 40, isUnread: false)],
      c: [run(c, "c2", minutes: 30, isUnread: false), run(c, "c1", minutes: 20, isUnread: false, pausedItself: true)],
    ]

    let snapshot = build([try project(0, ["a", "b"]), try project(1, ["c"])], runs: runs, states: states)

    XCTAssertTrue(snapshot.hasUnread)
    XCTAssertFalse(snapshot.hasUnreadRun, "QA pass 5 B7: a self-pause alone is no new result")
    XCTAssertEqual(snapshot.toolbarRun?.runID, "c1", "c's pause is newest; its later Run Now is not the pause")
    XCTAssertEqual(
      build([try project(0, ["a", "b"])], runs: runs, states: states).toolbarRun?.runID, "a1", "b was paused by Chase")
  }

  /// ⟲ Review L1: a self-pause that a Needs review replaced (its spend lines changed since) still lights
  /// the dot and is still the button's target. One Chase paused is neither.
  func testASelfPauseHeldByNeedsReviewStillCounts() throws {
    let a = key(0, "a")
    let runs = [a: [run(a, "a1", minutes: 10, isUnread: false, pausedItself: true)]]
    let review = selfPaused.scanned(.valid(spendLinesHash: "changed"), now: monday7)
    XCTAssertEqual(review.mode, .needsReview)

    let snapshot = build([try project(0, ["a"])], runs: runs, states: PlaybookStates().setting(review, for: a))
    XCTAssertTrue(snapshot.hasUnread)
    XCTAssertEqual(snapshot.toolbarRun?.runID, "a1")

    let ownerReview = PlaybookRecord(mode: .paused(.byOwner), approvedSpendHash: "h")
      .scanned(.valid(spendLinesHash: "changed"), now: monday7)
    let quiet = build([try project(0, ["a"])], runs: runs, states: PlaybookStates().setting(ownerReview, for: a))
    XCTAssertFalse(quiet.hasUnread)
    XCTAssertNil(quiet.toolbarRun)
  }

  /// ⟲ An unread run anywhere wins over a newer self-pause.
  func testAnUnreadRunWinsOverASelfPause() throws {
    let (a, b) = (key(0, "a"), key(0, "b"))
    let runs = [
      a: [run(a, "a1", minutes: 50, isUnread: false, pausedItself: true)],
      b: [run(b, "b1", minutes: 10, isUnread: true)],
    ]

    let snapshot = build([try project(0, ["a", "b"])], runs: runs, states: PlaybookStates().setting(selfPaused, for: a))

    XCTAssertEqual(snapshot.toolbarRun?.runID, "b1")
  }

  /// A self-paused playbook whose pausing run is not listed (Chase ran it by hand since, and read both)
  /// still opens: at its newest run, so it is selected. With no run at all, or no dot, nothing is named.
  func testASelfPauseWithoutItsPausingRunOpensAtItsNewestRun() throws {
    let a = key(0, "a")
    let states = PlaybookStates().setting(selfPaused, for: a)

    XCTAssertEqual(
      build([try project(0, ["a"])], runs: [a: [run(a, "a2", minutes: 30, isUnread: false)]], states: states)
        .toolbarRun?.runID, "a2")
    XCTAssertNil(build([try project(0, ["a"])], runs: [:], states: states).toolbarRun)
    XCTAssertNil(build([try project(0, ["a"])], runs: [a: [run(a, "a2", minutes: 30, isUnread: false)]]).toolbarRun)
  }
}

/// The same through the engine and the real run store (its held-runs index names only each playbook's
/// newest run and newest unread run): reading the newest unread run moves the pick to the next one.
@MainActor
final class PlaybookNewestUnreadEngineTests: XCTestCase {
  private var fixture: ServiceFixture!
  private let monday7 = ServiceFixture.monday7am

  override func setUp() async throws {
    executionTimeAllowance = 60
    fixture = try ServiceFixture()
  }

  override func tearDown() async throws {
    fixture?.remove()
  }

  private func runNow(_ engine: PlaybookEngine, _ key: PlaybookKey, at minutes: Double, report: String) async throws {
    fixture.clock.set(monday7.plus(minutes: minutes))
    fixture.agent = .report(report)
    try await engine.runNow(key)
    await engine.waitUntilIdle()
  }

  /// ⟲ a's first run has news, its second is quiet; b's run has news. b's run first, then a's older
  /// run (not a's last), then none.
  func testReadingTheNewestUnreadRunMovesThePickToTheNextOne() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual", "b": "manual"])
    let (a, b) = (fixture.key("a", in: project), fixture.key("b", in: project))
    let engine = fixture.makeEngine()
    await engine.start()

    try await runNow(engine, a, at: 1, report: ServiceFixture.report(title: "Unbounded cache"))
    try await runNow(engine, a, at: 2, report: ServiceFixture.report(title: "Unbounded cache", id: "F-1"))
    try await runNow(engine, b, at: 3, report: ServiceFixture.report(title: "Slow query"))
    let aRuns = fixture.runs(a)
    let bRun = try XCTUnwrap(fixture.runs(b).first)
    XCTAssertEqual(aRuns.map(\.isUnread), [true, false], "a: news, then a quiet run")
    XCTAssertTrue(bRun.isUnread)

    XCTAssertEqual(engine.snapshot.toolbarRun?.runID, bRun.runID)
    try await engine.markRead(b, runID: bRun.runID)
    XCTAssertEqual(engine.snapshot.toolbarRun?.runID, aRuns[0].runID)
    try await engine.markRead(a, runID: aRuns[0].runID)
    XCTAssertNil(engine.snapshot.toolbarRun)
    XCTAssertFalse(engine.snapshot.hasUnread)
  }

  /// ⟲ Two unreadable runs in a row pause an On playbook (D9). With both read, the dot stays for the
  /// pause, and the button opens at the run that paused it; Resume clears both.
  func testWithEveryRunReadTheSelfPausedPlaybookIsShownAtItsPausingRun() async throws {
    let project = try fixture.project("app", playbooks: ["a": "manual"])
    let a = fixture.key("a", in: project)
    let engine = fixture.makeEngine()
    await engine.start()
    try await engine.turnOn(a)

    try await runNow(engine, a, at: 1, report: "No findings block.")
    try await runNow(engine, a, at: 2, report: "No findings block.")
    let runs = fixture.runs(a)
    XCTAssertEqual(runs.map(\.pausedItself), [false, true])
    XCTAssertEqual(fixture.record(a)?.mode, .paused(.failures))
    for run in runs { try await engine.markRead(a, runID: run.runID) }

    XCTAssertTrue(engine.snapshot.hasUnread)
    XCTAssertEqual(engine.snapshot.toolbarRun?.runID, runs[1].runID)
    try await engine.resume(a)
    XCTAssertNil(engine.snapshot.toolbarRun)
    XCTAssertFalse(engine.snapshot.hasUnread)
  }
}
