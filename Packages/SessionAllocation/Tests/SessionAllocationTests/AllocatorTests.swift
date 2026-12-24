import XCTest
@testable import SessionAllocation

/// AP-4 (smart allocation) + AP-8 (visible cross-provider failover). The four reviewed rules —
/// Claude-preserve at 50%, visible failover, never-interrupt, stale-facts handling — plus the AP-4
/// eligibility/explain/override/refuse acceptance points.
final class AllocatorTests: XCTestCase {
  private func facts(
    _ sub: Subscription, fiveHour: Double, weekly: Double = 0.0,
    freshness: QuotaFreshness = .exact, active: Bool = false, perModel: [String: Double] = [:]
  ) -> QuotaFacts {
    QuotaFacts(
      subscription: sub, fiveHourFraction: fiveHour, weeklyFraction: weekly,
      perModelFraction: perModel, freshness: freshness, hasActiveSession: active)
  }

  private func decision(_ outcome: AllocationOutcome) -> AllocationDecision? {
    if case .allocated(let d) = outcome { return d }
    return nil
  }

  private func isRefused(_ outcome: AllocationOutcome) -> Bool {
    if case .refused = outcome { return true }
    return false
  }

  // MARK: Rule 1 — Claude-preserve at 50%

  func testNewWorkPrefersClaudeBelowFiftyPercent() throws {
    let out = Allocator().allocate(
      task: AllocationTask(role: "lane"),
      facts: [facts(.claudePersonal, fiveHour: 0.40), facts(.codexPersonal, fiveHour: 0.10)])
    XCTAssertEqual(try XCTUnwrap(decision(out)).subscription, .claudePersonal)
  }

  func testNewWorkPrefersCodexAtOrAboveFiftyPercent() throws {
    let out = Allocator().allocate(
      task: AllocationTask(role: "lane"),
      facts: [facts(.claudePersonal, fiveHour: 0.60), facts(.codexPersonal, fiveHour: 0.10)])
    XCTAssertEqual(try XCTUnwrap(decision(out)).subscription, .codexPersonal)
  }

  // MARK: Rule 2 — visible failover (AP-8)

  func testExhaustedActiveLaneFailsOverVisibly() throws {
    let task = AllocationTask(role: "orchestrator", currentAssignment: .claudePersonal)
    let out = Allocator().allocate(
      task: task,
      facts: [facts(.claudePersonal, fiveHour: 1.0, active: true), facts(.codexPersonal, fiveHour: 0.10)])
    let d = try XCTUnwrap(decision(out))
    XCTAssertEqual(d.subscription, .codexPersonal)
    let f = try XCTUnwrap(d.failover)  // the identity change is surfaced, never silent
    XCTAssertEqual(f.from, .claudePersonal)
    XCTAssertEqual(f.to, .codexPersonal)
    XCTAssertEqual(f.reason, .fiveHourExhausted)
  }

  // MARK: Rule 3 — never interrupt an active session

  func testHealthyActiveLaneIsNeverInterruptedDespitePreference() throws {
    // Claude at 0.60 => new work would prefer Codex, but this session is active AND eligible.
    let task = AllocationTask(role: "orchestrator", currentAssignment: .claudePersonal)
    let out = Allocator().allocate(
      task: task,
      facts: [facts(.claudePersonal, fiveHour: 0.60, active: true), facts(.codexPersonal, fiveHour: 0.10)])
    let d = try XCTUnwrap(decision(out))
    XCTAssertEqual(d.subscription, .claudePersonal)  // kept, not moved
    XCTAssertNil(d.failover)
  }

  // MARK: Rule 4 — stale/unknown facts (fail closed)

  func testUnknownFreshnessSubscriptionIsNotSelected() throws {
    // Claude has the most headroom (0.30) but its quota is UNREADABLE — must not be chosen.
    let out = Allocator().allocate(
      task: AllocationTask(role: "lane"),
      facts: [facts(.claudePersonal, fiveHour: 0.30, freshness: .unknown), facts(.codexPersonal, fiveHour: 0.50)])
    XCTAssertEqual(try XCTUnwrap(decision(out)).subscription, .codexPersonal)
  }

  func testAllUnknownRefuses() {
    let out = Allocator().allocate(
      task: AllocationTask(role: "lane"),
      facts: [facts(.claudePersonal, fiveHour: 0.30, freshness: .unknown)])
    XCTAssertTrue(isRefused(out))
  }

  // MARK: AP-4 — eligibility / refuse / override / explain

  func testRefusesWhenNoEligibleResource() {
    let allocator = Allocator(policy: AllocationPolicy(excluded: [.codexPersonal]))
    let out = allocator.allocate(
      task: AllocationTask(role: "lane"),
      facts: [facts(.claudePersonal, fiveHour: 1.0), facts(.codexPersonal, fiveHour: 0.10)])
    XCTAssertTrue(isRefused(out))  // claude exhausted, codex excluded
  }

  func testManualOverrideHonoredWhenEligible() throws {
    let task = AllocationTask(role: "lane", manualOverride: .codexWork)
    let out = Allocator().allocate(
      task: task,
      facts: [facts(.claudePersonal, fiveHour: 0.10), facts(.codexWork, fiveHour: 0.50)])
    let d = try XCTUnwrap(decision(out))
    XCTAssertEqual(d.subscription, .codexWork)      // override wins over the Claude-preference
    XCTAssertTrue(d.rationale.contains("override"))
  }

  func testManualOverrideRefusedWhenIneligible() {
    let task = AllocationTask(role: "lane", manualOverride: .claudeWork)
    let out = Allocator().allocate(
      task: task,
      facts: [facts(.claudeWork, fiveHour: 1.0), facts(.codexPersonal, fiveHour: 0.10)])
    XCTAssertTrue(isRefused(out))  // honored-or-refused, never silently rerouted
  }

  func testEveryAllocationExplainsItself() throws {
    let out = Allocator().allocate(
      task: AllocationTask(role: "lane"), facts: [facts(.claudePersonal, fiveHour: 0.20)])
    XCTAssertFalse(try XCTUnwrap(decision(out)).rationale.isEmpty)
  }
}
