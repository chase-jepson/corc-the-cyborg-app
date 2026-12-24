import PlaybookCore
import XCTest

/// Plan §3.10, A8, D7 — PB1 issue 3. The watermark is the last slot used; due = the latest slot after
/// it and at or before now. Times are wall-clock in an injected time zone with DST.
final class PlaybookScheduleClockTests: XCTestCase {
  private let clock = PlaybookScheduleClock(timeZone: TimeZone(identifier: "America/New_York")!)
  private let daily8 = PlaybookSchedule.daily(TimeOfDay(hour: 8, minute: 0))
  private let weeklyMon8 = PlaybookSchedule.weekly(.mon, TimeOfDay(hour: 8, minute: 0))
  private let weekdays8 = PlaybookSchedule.weekdays(TimeOfDay(hour: 8, minute: 0))

  /// A New York wall-clock time. 2026-10-05 is a Monday.
  private func at(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = clock.calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.date(from: text.count == 16 ? text + ":00" : text)!
  }

  private func utc(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
  }

  private func decide(
    _ schedule: PlaybookSchedule, watermark: String, now: String, watchingSince: String = "2026-09-01 00:00"
  ) -> SlotDecision {
    clock.decide(schedule: schedule, watermark: at(watermark), now: at(now), watchingSince: at(watchingSince))
  }

  // MARK: On time

  func testASlotIsDueAtItsTime() {
    XCTAssertEqual(decide(daily8, watermark: "2026-10-05 07:00", now: "2026-10-05 08:00:30"), .due(slot: at("2026-10-05 08:00")))
  }

  func testNothingIsDueBeforeTheSlot() {
    XCTAssertEqual(decide(daily8, watermark: "2026-10-05 07:00", now: "2026-10-05 07:59"), .idle(next: at("2026-10-05 08:00")))
  }

  /// ⟲ A8: Turn On (and Resume, Pause All off, approve) sets the watermark to now, so turning a playbook
  /// on after today's slot does not run that past slot at once — even `daily 00:01`.
  func testTurningOnAfterTheSlotDoesNotRunThePastSlot() {
    let early = PlaybookSchedule.daily(TimeOfDay(hour: 0, minute: 1))

    XCTAssertEqual(
      decide(early, watermark: "2026-10-05 09:00", now: "2026-10-05 09:00"), .idle(next: at("2026-10-06 00:01")))
  }

  /// ⟲ A8: a skip uses the slot like a run — no retry every 60 s.
  func testAUsedSlotIsNotDueAgain() {
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-05 08:00", now: "2026-10-05 08:01"), .idle(next: at("2026-10-06 08:00")))
  }

  func testManualIsNeverDue() {
    XCTAssertEqual(decide(.manual, watermark: "2026-01-01 00:00", now: "2026-10-05 08:00"), .idle(next: nil))
    XCTAssertNil(clock.nextSlot(of: .manual, after: at("2026-10-05 08:00")))
  }

  // MARK: Missed slots (D7)

  /// ⟲ Three missed weeks → one run: the latest slot, 10 minutes after the launch.
  func testMissedSlotsCollapseToOneAndWaitTenMinutes() {
    let launch = "2026-10-05 08:55"

    XCTAssertEqual(
      decide(weeklyMon8, watermark: "2026-09-14 08:00", now: "2026-10-05 08:56", watchingSince: launch),
      .catchUp(slot: at("2026-10-05 08:00"), at: at("2026-10-05 09:05")))
    XCTAssertEqual(
      decide(weeklyMon8, watermark: "2026-09-14 08:00", now: "2026-10-05 09:05", watchingSince: launch),
      .due(slot: at("2026-10-05 08:00")))
    XCTAssertEqual(
      decide(weeklyMon8, watermark: "2026-10-05 08:00", now: "2026-10-05 09:06", watchingSince: launch),
      .idle(next: at("2026-10-12 08:00")))
  }

  /// ⟲ D7: a weekly slot 6 days late with the next one hours away is recorded as missed.
  func testAMissedSlotCloserThanHalfAPeriodToTheNextIsSkipped() {
    XCTAssertEqual(
      decide(weeklyMon8, watermark: "2026-09-28 08:00", now: "2026-10-11 20:00", watchingSince: "2026-10-11 19:59"),
      .missed(slot: at("2026-10-05 08:00")))
    XCTAssertEqual(
      decide(weeklyMon8, watermark: "2026-09-28 08:00", now: "2026-10-06 09:00", watchingSince: "2026-10-06 08:58"),
      .catchUp(slot: at("2026-10-05 08:00"), at: at("2026-10-06 09:08")))
  }

  /// The half period is the gap between the missed slot and the next one: 12 h for daily, 36 h for
  /// Friday → Monday.
  func testHalfAPeriodIsMeasuredOnTheActualGap() {
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-04 08:00", now: "2026-10-05 19:00", watchingSince: "2026-10-05 18:59"),
      .catchUp(slot: at("2026-10-05 08:00"), at: at("2026-10-05 19:09")))
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-04 08:00", now: "2026-10-05 21:00", watchingSince: "2026-10-05 20:59"),
      .missed(slot: at("2026-10-05 08:00")))
    XCTAssertEqual(
      decide(weekdays8, watermark: "2026-10-08 08:00", now: "2026-10-09 18:00", watchingSince: "2026-10-09 17:59"),
      .catchUp(slot: at("2026-10-09 08:00"), at: at("2026-10-09 18:09")))
    XCTAssertEqual(
      decide(weekdays8, watermark: "2026-10-08 08:00", now: "2026-10-11 20:00", watchingSince: "2026-10-11 19:59"),
      .missed(slot: at("2026-10-09 08:00")))
  }

  /// A slot that came due while the scheduler was watching runs at once, however late the tick.
  func testASlotAfterTheLaunchIsOnTime() {
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-04 08:00", now: "2026-10-05 08:03", watchingSince: "2026-10-05 07:30"),
      .due(slot: at("2026-10-05 08:00")))
  }

  // MARK: Clock errors

  /// ⟲ A8: a watermark more than one period ahead of now is a clock error: reset it to now.
  func testAWatermarkMoreThanAPeriodAheadIsReset() {
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-07 08:00", now: "2026-10-05 07:00"), .resetWatermark(to: at("2026-10-05 07:00")))
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-06 06:00", now: "2026-10-05 07:00"), .idle(next: at("2026-10-06 08:00")))
    XCTAssertEqual(
      decide(weeklyMon8, watermark: "2026-10-13 08:00", now: "2026-10-05 07:00"),
      .resetWatermark(to: at("2026-10-05 07:00")))
    XCTAssertEqual(
      decide(weekdays8, watermark: "2026-10-09 08:00", now: "2026-10-06 09:00"), .idle(next: at("2026-10-12 08:00")))
  }

  /// ⟲ A clock moved backwards never re-runs a used slot.
  func testABackwardClockNeverRerunsAUsedSlot() {
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-05 08:00", now: "2026-10-05 07:00"), .idle(next: at("2026-10-06 08:00")))
    XCTAssertEqual(
      decide(weekdays8, watermark: "2026-10-09 08:00", now: "2026-10-08 09:00"), .idle(next: at("2026-10-12 08:00")))
    // The clock reaches the used slot's time again: still not due.
    XCTAssertEqual(
      decide(daily8, watermark: "2026-10-05 08:00", now: "2026-10-05 08:00:30"), .idle(next: at("2026-10-06 08:00")))
  }

  // MARK: Slots

  func testWeekdaysSkipTheWeekend() {
    XCTAssertEqual(clock.nextSlot(of: weekdays8, after: at("2026-10-09 09:00")), at("2026-10-12 08:00"))
    XCTAssertEqual(clock.latestSlot(of: weekdays8, atOrBefore: at("2026-10-11 23:00")), at("2026-10-09 08:00"))
  }

  func testWeeklyFindsItsDay() {
    let sunday = PlaybookSchedule.weekly(.sun, TimeOfDay(hour: 23, minute: 30))

    XCTAssertEqual(clock.nextSlot(of: sunday, after: at("2026-10-05 08:00")), at("2026-10-11 23:30"))
    XCTAssertEqual(clock.latestSlot(of: sunday, atOrBefore: at("2026-10-05 08:00")), at("2026-10-04 23:30"))
  }

  // MARK: DST (America/New_York: 2026-03-08 02:00 → 03:00; 2026-11-01 02:00 → 01:00)

  /// ⟲ Slots keep their wall-clock time across a DST change.
  func testDailySlotsKeepTheirWallClockTimeAcrossDST() {
    XCTAssertEqual(clock.nextSlot(of: daily8, after: at("2026-03-07 09:00")), utc("2026-03-08T12:00:00Z"))
    XCTAssertEqual(clock.latestSlot(of: daily8, atOrBefore: at("2026-03-07 09:00")), utc("2026-03-07T13:00:00Z"))
  }

  /// A time in the spring-forward gap runs at the first moment after it.
  func testATimeInTheSpringForwardGapRunsRightAfterTheGap() {
    let gap = PlaybookSchedule.daily(TimeOfDay(hour: 2, minute: 30))

    XCTAssertEqual(clock.nextSlot(of: gap, after: utc("2026-03-08T05:00:00Z")), utc("2026-03-08T07:00:00Z"))
    XCTAssertEqual(clock.nextSlot(of: gap, after: utc("2026-03-08T07:00:00Z")), utc("2026-03-09T06:30:00Z"))
  }

  /// ⟲ A time in the repeated fall-back hour runs once, at its first occurrence.
  func testATimeInTheRepeatedHourRunsOnce() {
    let repeated = PlaybookSchedule.daily(TimeOfDay(hour: 1, minute: 30))

    XCTAssertEqual(clock.nextSlot(of: repeated, after: utc("2026-11-01T04:00:00Z")), utc("2026-11-01T05:30:00Z"))
    XCTAssertEqual(clock.nextSlot(of: repeated, after: utc("2026-11-01T05:30:00Z")), utc("2026-11-02T06:30:00Z"))
    XCTAssertEqual(
      clock.decide(
        schedule: repeated, watermark: utc("2026-11-01T05:30:00Z"), now: utc("2026-11-01T06:31:00Z"),
        watchingSince: utc("2026-10-31T00:00:00Z")),
      .idle(next: utc("2026-11-02T06:30:00Z")))
  }

  func testTheDayKeyIsTheLocalDay() {
    XCTAssertEqual(clock.dayKey(for: at("2026-10-05 23:30")), "2026-10-05")
    XCTAssertEqual(clock.dayKey(for: utc("2026-10-06T03:30:00Z")), "2026-10-05")
  }
}
