import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// Plan §3.10, A8, D7: what one tick plans, and the library rows built from a scan. Pure.
final class PlaybookSchedulePlannerTests: XCTestCase {
  private let clock = PlaybookScheduleClock(timeZone: ServiceFixture.timeZone)
  private let monday7 = ServiceFixture.monday7am
  private let key = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "security")
  private let daily8 = PlaybookSchedule.daily(TimeOfDay(hour: 8, minute: 0))

  private func plan(_ record: PlaybookRecord?, pauseAll: Bool = false, now: Date, since: Date? = nil) -> PlaybookSchedulePlan {
    let states = PlaybookStates(isPauseAll: pauseAll, entries: record.map { [.init(key: key, record: $0)] } ?? [])
    return PlaybookSchedulePlanner.plan(
      [SchedulablePlaybook(key: key, schedule: daily8)], states: states, now: now, watchingSince: since ?? monday7,
      clock: clock)
  }

  private var on: PlaybookRecord { PlaybookRecord.discovered.turningOn(now: monday7, spendHash: "h") }

  /// ⟲ Only an On playbook with Pause All off is ever planned: Off, Paused, Needs review, Missing,
  /// Invalid and Pause All plan nothing, so no slot is offered to the guard (and used up) for them.
  func testOnlyAnOnPlaybookIsPlanned() {
    let at = monday7.plus(hours: 1, seconds: 30)
    XCTAssertEqual(plan(on, now: at).actions, [.run(key, slot: monday7.plus(hours: 1))])
    let notPlanned: [PlaybookRecord?] = [
      nil, .discovered, on.pausing(), on.scanned(.missing, now: monday7), on.scanned(.invalid, now: monday7),
      PlaybookRecord(mode: .needsReview, watermark: monday7),
    ]
    for record in notPlanned {
      XCTAssertEqual(plan(record, now: at), PlaybookSchedulePlan(actions: [], nextRuns: [:]), "\(String(describing: record))")
    }
    XCTAssertEqual(plan(on, pauseAll: true, now: at), PlaybookSchedulePlan(actions: [], nextRuns: [:]))
  }

  func testCatchUpMissedAndClockErrorsAreActionsOrWaits() {
    // Launched at 09:00 after the 08:00 slot: wait until 09:10.
    let launch = monday7.plus(hours: 2)
    XCTAssertEqual(plan(on, now: launch, since: launch).actions, [])
    XCTAssertEqual(plan(on, now: launch, since: launch).nextRuns[key], launch.plus(minutes: 10))
    // Launched at 22:00: the next 08:00 is 10 h away, under half a day → missed.
    let late = monday7.plus(hours: 15)
    XCTAssertEqual(plan(on, now: late, since: late).actions, [.markMissed(key, slot: monday7.plus(hours: 1))])
    // A watermark days ahead of the clock: reset to now.
    let ahead = on.settingWatermark(to: monday7.plus(hours: 24 * 5))
    XCTAssertEqual(plan(ahead, now: monday7).actions, [.resetWatermark(key, to: monday7)])
  }

  func testARunningPlaybookIsNotPlannedAgain() {
    let running = on.takingSlot(monday7.plus(hours: 1), runID: "2026-09-28-080000-ab12", dayKey: "2026-09-28")
    let result = plan(running, now: monday7.plus(hours: 1, minutes: 5))
    XCTAssertEqual(result.actions, [])
    XCTAssertEqual(result.nextRuns[key], monday7.plus(hours: 25))
  }

  // MARK: Library rows

  private func scan(_ places: [ScannedProjectPlace], definition: PlaybookDefinition) -> PlaybookLibraryScan {
    PlaybookLibraryScan(
      projects: places.enumerated().map { index, place in
        let folder = URL(fileURLWithPath: "/private/tmp/commandos-test/p\(index)")
        return ScannedProject(
          folder: folder, place: place,
          playbooks: [ScannedPlaybook(key: key, fileURL: folder.appendingPathComponent("PLAYBOOK.md"), result: .valid(definition))],
          unreadable: nil)
      })
  }

  /// `state`: `state.json` as read; nil reads it as holding `record`.
  private func build(
    _ scan: PlaybookLibraryScan, record: PlaybookRecord, state: PlaybookStateReading? = nil, runs: [PlaybookRunRecord] = [],
    elsewhere: Bool = false
  ) -> PlaybookLibrarySnapshot {
    PlaybookLibraryBuilder.build(
      PlaybookLibraryBuilder.Input(
        scan: scan, state: state ?? .readable(PlaybookStates().setting(record, for: key)), runs: [key: runs], queued: [],
        inFlight: nil, nextRuns: [key: monday7.plus(hours: 1)], openedFolders: [:], isSchedulerElsewhere: elsewhere,
        isUsageOn: true,
        lastScanned: monday7))
  }

  /// A copy of a listed repository and another CommandOS's schedule show no next run; the listed row
  /// does. A self-paused playbook lights the toolbar dot.
  func testNextRunOnlyWhereThisCommandOSSchedulesAndTheDot() throws {
    let definition = try PlaybookParser.parse(id: "security", text: "---\nrole: R\nschedule: daily 08:00\n---\nJob.\n")
    let repository = ProjectRepository(repository: key.repository, projectSubpath: "", isLinkedWorktree: false)
    let places: [ScannedProjectPlace] = [
      .listed(repository), .copyOfListed(repository, listedFolder: URL(fileURLWithPath: "/private/tmp/commandos-test/p0")),
    ]
    let snapshot = build(scan(places, definition: definition), record: on)
    XCTAssertEqual(snapshot.projects.map { $0.rows.first?.nextRun }, [monday7.plus(hours: 1), nil])
    XCTAssertFalse(snapshot.hasUnread)
    XCTAssertNil(build(scan(places, definition: definition), record: on, elsewhere: true).projects[0].rows[0].nextRun)

    let paused = on.finishingRun(PlaybookRunOutcome(.failed(reason: "x"), isFenceBreach: true))
    XCTAssertTrue(build(scan(places, definition: definition), record: paused).hasUnread)
  }

  /// ⟲ QA11: while `state.json` can't be read, whether a playbook is On is unknown: its row shows
  /// Unknown, never Off. What its file alone decides still shows (Codex off).
  func testAnUnreadableStateShowsUnknownNotOff() throws {
    let claude = try PlaybookParser.parse(id: "security", text: "---\nrole: R\nschedule: daily 08:00\n---\nJob.\n")
    let codex = try PlaybookParser.parse(
      id: "security", text: "---\nrole: R\nschedule: daily 08:00\nprovider: codex\n---\nJob.\n")
    let listed: [ScannedProjectPlace] = [
      .listed(ProjectRepository(repository: key.repository, projectSubpath: "", isLinkedWorktree: false))
    ]
    let unreadable = PlaybookStateReading.unreadable("it is damaged")
    func chip(_ definition: PlaybookDefinition, state: PlaybookStateReading?) -> PlaybookChip? {
      build(scan(listed, definition: definition), record: .discovered, state: state).projects.first?.rows.first?.chip
    }

    XCTAssertEqual(chip(claude, state: unreadable), .unknown)
    XCTAssertEqual(chip(codex, state: unreadable), .codexOff)
    XCTAssertEqual(chip(claude, state: nil), .off, "a readable state with the playbook Off")
  }
}
