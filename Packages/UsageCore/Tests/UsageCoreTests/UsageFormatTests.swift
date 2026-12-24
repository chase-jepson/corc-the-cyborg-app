import SessionAllocation
import XCTest
@testable import UsageCore

/// S3.1 — the sidebar's number formatting: percent, reset countdown, colour level, clock time.
final class UsageFormatTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)

  private func countdown(_ seconds: TimeInterval) -> String? {
    UsageFormat.countdown(to: now.addingTimeInterval(seconds), now: now)
  }

  /// ⟲ Percent is floored, so the text never shows "75%" on a bar that is not yet amber.
  func testPercentIsFlooredWholeNumber() {
    XCTAssertEqual(UsageFormat.percent(42), "42%")
    XCTAssertEqual(UsageFormat.percent(74.9), "74%")
    XCTAssertEqual(UsageFormat.percent(0), "0%")
    XCTAssertEqual(UsageFormat.percent(-3), "0%")
  }

  /// ⟲ Countdown: minutes under an hour, hours and minutes under a day, then days and hours — never
  /// whole days alone while hours remain, or a weekly reset reads up to a day sooner than it is.
  func testCountdownFormats() {
    XCTAssertEqual(countdown(2 * 3_600 + 10 * 60), "2h10m")
    XCTAssertEqual(countdown(2 * 3_600 + 5 * 60 + 59), "2h05m")
    XCTAssertEqual(countdown(45 * 60), "45m")
    XCTAssertEqual(countdown(3 * 86_400 + 5 * 3_600), "3d5h")
    XCTAssertEqual(countdown(86_399), "23h59m")
    XCTAssertEqual(countdown(86_400), "1d")
    XCTAssertEqual(countdown(86_400 + 23 * 3_600 + 59 * 60), "1d23h")
    XCTAssertEqual(countdown(6 * 86_400 + 23 * 3_600 + 59 * 60), "6d23h")
    XCTAssertEqual(countdown(7 * 86_400), "7d")
  }

  /// ⟲ Under a minute, and a reset that has passed but not rolled over yet, never read as "0m".
  func testCountdownEdges() {
    XCTAssertEqual(countdown(30), "<1m")
    XCTAssertEqual(countdown(0), "now")
    XCTAssertEqual(countdown(-120), "now")
    XCTAssertNil(UsageFormat.countdown(to: nil, now: now))
  }

  /// ⟲ Amber at 75 %, red at 90 % — the same lines the threshold alerts use.
  func testLevelThresholds() {
    XCTAssertEqual(UsageLevel(usedPercent: 74.9), .normal)
    XCTAssertEqual(UsageLevel(usedPercent: 75), .warning)
    XCTAssertEqual(UsageLevel(usedPercent: 89.9), .warning)
    XCTAssertEqual(UsageLevel(usedPercent: 90), .critical)
    XCTAssertEqual(UsageLevel(usedPercent: 100), .critical)
  }

  /// The bar's fill is the consumed fraction, clamped to 0…1.
  func testBarFractionIsClamped() {
    XCTAssertEqual(UsageFormat.fraction(42), 0.42, accuracy: 0.0001)
    XCTAssertEqual(UsageFormat.fraction(130), 1)
    XCTAssertEqual(UsageFormat.fraction(-5), 0)
  }

  /// ⟲ "as of 12:56" / "updated 12:56": 24-hour local clock time.
  func testClockTimeIs24HourLocal() throws {
    let zone = try XCTUnwrap(TimeZone(identifier: "America/Mexico_City"))
    // 1_790_000_000 = 2026-09-21T14:13:20Z = 08:13 in Mexico City (UTC-6).
    XCTAssertEqual(UsageFormat.clockTime(now, timeZone: zone), "08:13")
    XCTAssertEqual(UsageFormat.clockTime(now.addingTimeInterval(9 * 3_600), timeZone: zone), "17:13")
  }

  /// ⟲ Plan names read as titles: "max" → "Max", "max_20x" → "Max 20x".
  func testPlanName() {
    XCTAssertEqual(UsageFormat.planName("max"), "Max")
    XCTAssertEqual(UsageFormat.planName("pro"), "Pro")
    XCTAssertEqual(UsageFormat.planName("max_20x"), "Max 20x")
    XCTAssertNil(UsageFormat.planName(nil))
    XCTAssertNil(UsageFormat.planName(""))
  }

  /// ⟲ A model bucket is named by its length; an unknown length gets the neutral "limit", never a
  /// guessed "weekly".
  func testBucketWindowName() {
    XCTAssertEqual(UsageFormat.bucketWindowName(minutes: nil), "limit")
    XCTAssertEqual(UsageFormat.bucketWindowName(minutes: 300), "5h")
    XCTAssertEqual(UsageFormat.bucketWindowName(minutes: 1_440), "24h")
    XCTAssertEqual(UsageFormat.bucketWindowName(minutes: 10_080), "weekly")
  }

  /// ⟲ Launch advice names a model bucket's window only when the provider reported its length, so
  /// its hint never guesses "weekly" either.
  func testBucketWindowNamesSkipBucketsOfUnknownLength() {
    let names = UsageFormat.bucketWindowNames([
      "fable": UsageWindow(usedPercent: 10, windowMinutes: 10_080),
      "spark": UsageWindow(usedPercent: 10, windowMinutes: 300),
      "mystery": UsageWindow(usedPercent: 10),
    ])
    XCTAssertEqual(names, ["fable": "weekly", "spark": "5h"])
  }

  /// Account titles use the provider and workspace names: "Claude · Personal".
  func testAccountTitle() {
    XCTAssertEqual(UsageFormat.accountTitle(.claudePersonal), "Claude · Personal")
    XCTAssertEqual(UsageFormat.accountTitle(.codexWork), "Codex · Work")
  }
}
