import XCTest
@testable import SessionAllocation

/// Plan S4 #2: a target needs an exact reading below 75 % of its 5-hour window and 90 % of its weekly
/// window (and its model's bucket below 90 %). Unknown, stale or off usage is never room; the blocked
/// account is never a target; each refusal has a plain reason; the accounts that pass are ranked by
/// `Allocator` unchanged.
final class FailoverTargetPickerTests: XCTestCase {
  private typealias F = LimitFixtures

  private func choose(
    blocked: Subscription = .claudePersonal, sessionModel: String = "opus", accounts: [Subscription] = F.twoAccounts,
    quotas: [LaunchQuota], isUsageOn: Bool = true, policy: AllocationPolicy = AllocationPolicy()
  ) -> FailoverTargetChoice {
    FailoverTargetPicker(policy: policy).choose(
      from: blocked, sessionModel: sessionModel, accounts: accounts,
      quotas: Dictionary(uniqueKeysWithValues: quotas.map { ($0.facts.subscription, $0) }), isUsageOn: isUsageOn,
      models: F.models)
  }

  private func refusal(_ choice: FailoverTargetChoice, _ sub: Subscription = .codexPersonal) -> TargetRefusal? {
    choice.assessments.first { $0.subscription == sub }?.refusal
  }

  /// ⟲ An account with an exact reading below both lines is the target, with its model and a reason.
  func testAnAccountWithRoomIsTheTarget() throws {
    let choice = choose(quotas: [F.quota(.codexPersonal, fiveHour: 0.12, weekly: 0.30)])
    let target = try XCTUnwrap(choice.target)
    XCTAssertEqual(target.subscription, .codexPersonal)
    XCTAssertEqual(target.model, "gpt-6-sol")
    XCTAssertEqual(target.reason, "Codex has room: 5-hour 12%, weekly 30%")
    XCTAssertEqual(choice.assessments.map(\.line), ["Codex (gpt-6-sol): has room"])
  }

  /// ⟲ The blocked account is never a target, even with the most room on paper.
  func testTheBlockedAccountIsNeverATarget() {
    let choice = choose(
      blocked: .codexPersonal, sessionModel: "gpt-6-sol",
      quotas: [F.quota(.codexPersonal, fiveHour: 0.01, weekly: 0.01), F.quota(.claudePersonal, fiveHour: 0.80)])
    XCTAssertNil(choice.target)
    XCTAssertEqual(choice.assessments.map(\.subscription), [.claudePersonal])
  }

  /// ⟲ Lines are strict: 75 % of 5 hours and 90 % of the week are already too busy.
  func testTheRoomLinesAreStrict() {
    XCTAssertEqual(
      refusal(choose(quotas: [F.quota(.codexPersonal, fiveHour: 0.75)])), .fiveHourBusy(percent: 75, needsBelow: 75))
    XCTAssertNotNil(choose(quotas: [F.quota(.codexPersonal, fiveHour: 0.749)]).target)
    XCTAssertEqual(
      refusal(choose(quotas: [F.quota(.codexPersonal, weekly: 0.90)])), .weeklyBusy(percent: 90, needsBelow: 90))
    XCTAssertNotNil(choose(quotas: [F.quota(.codexPersonal, weekly: 0.899)]).target)
  }

  /// ⟲ Only an exact reading is room: stale, unknown, missing and off each refuse, with a plain reason.
  func testUnknownStaleOrOffUsageIsNeverRoom() {
    let stale = choose(quotas: [F.quota(.codexPersonal, freshness: .stale)])
    XCTAssertNil(stale.target)
    XCTAssertEqual(refusal(stale), .usageStale)
    XCTAssertEqual(refusal(choose(quotas: [F.quota(.codexPersonal, freshness: .unknown)])), .usageUnknown)
    XCTAssertEqual(refusal(choose(quotas: [])), .usageUnknown)
    let off = choose(quotas: [F.quota(.codexPersonal)], isUsageOn: false)
    XCTAssertNil(off.target)
    XCTAssertEqual(off.refusalLines, ["Codex: usage unknown — turn on usage"])
  }

  /// A reading with no weekly window, or a broken number, is no reading.
  func testAnUnusableReadingIsUnknown() {
    XCTAssertEqual(refusal(choose(quotas: [F.quota(.codexPersonal, weekly: nil)])), .usageUnknown)
    XCTAssertEqual(refusal(choose(quotas: [F.quota(.codexPersonal, fiveHour: .nan)])), .usageUnknown)
  }

  /// ⟲ Codex Pro has no 5-hour window: it is judged on its weekly window alone (gate advisory 13).
  func testAPlanWithNoFiveHourWindowIsJudgedOnItsWeek() throws {
    let choice = choose(quotas: [F.quota(.codexPersonal, fiveHour: nil, weekly: 0.40)])
    XCTAssertEqual(try XCTUnwrap(choice.target).reason, "Codex has room: weekly 40%")
  }

  /// ⟲ The model the session would run there must have room in its own bucket too.
  func testTheTargetModelsBucketMustHaveRoom() {
    let choice = choose(
      blocked: .codexPersonal, sessionModel: "gpt-6-sol",
      quotas: [F.quota(.claudePersonal, perModel: ["opus": 0.92])])
    XCTAssertNil(choice.target)
    XCTAssertEqual(choice.refusalLines, ["Claude: Opus usage 92% — needs below 90%"])
  }

  /// An account the owner excluded from automation is never a target.
  func testAnExcludedAccountIsNeverATarget() {
    let choice = choose(
      quotas: [F.quota(.codexPersonal)], policy: AllocationPolicy(excluded: [.codexPersonal]))
    XCTAssertEqual(refusal(choice), .excluded)
    XCTAssertEqual(choice.refusalLines, ["Codex: excluded from automation"])
  }

  /// The accounts with room go through `Allocator`: Claude-preserve picks Claude while it is below
  /// 50 % of its 5-hour window, else Codex (P3-Q4: kept where CommandOS chooses).
  func testTheAllocatorRanksTheAccountsWithRoom() throws {
    let low = choose(
      blocked: .codexPersonal, sessionModel: "gpt-6-sol", accounts: F.fourAccounts,
      quotas: [F.quota(.claudePersonal, fiveHour: 0.30), F.quota(.codexWork, fiveHour: 0.05)])
    XCTAssertEqual(try XCTUnwrap(low.target).subscription, .claudePersonal)
    let high = choose(
      blocked: .codexPersonal, sessionModel: "gpt-6-sol", accounts: F.fourAccounts,
      quotas: [F.quota(.claudePersonal, fiveHour: 0.60), F.quota(.codexWork, fiveHour: 0.05)])
    let target = try XCTUnwrap(high.target)
    XCTAssertEqual(target.subscription, .codexWork)
    XCTAssertEqual(target.name, "Codex Work", "two Codex accounts: the workspace is named")
    XCTAssertEqual(target.model, "gpt-6-sol", "same provider: the session keeps its model")
  }

  /// Every account but the blocked one is listed, each with its own reason, in the order given.
  func testEveryOtherAccountIsListedWithItsReason() {
    let choice = choose(
      accounts: F.fourAccounts,
      quotas: [F.quota(.claudeWork, fiveHour: 0.80), F.quota(.codexPersonal, freshness: .stale)])
    XCTAssertEqual(choice.refusalLines, [
      "Claude Work: 5-hour usage 80% — needs below 75%",
      "Codex Personal: usage is out of date",
      "Codex Work: usage unknown",
    ])
  }
}
