import PlaybookCore
import SessionAllocation
import XCTest

/// Plan §4, D4, D11 — PB1 issue 9. Each starter parses under its folder name, and each is Off by
/// construction: its file cannot say On, and the record a scan makes for it is Off, so a scheduled
/// run skips.
final class StarterPlaybooksTests: XCTestCase {
  /// ⟲ The 4 starters of §4, each valid, with the plan's role, target, schedule and provider.
  func testEachStarterParsesWithThePlannedHeader() throws {
    let starters = try StarterPlaybooks.bundled()
    XCTAssertEqual(starters.map(\.id), ["architecture-scalability", "security", "new-engineer-review", "docs-drift"])

    let expected: [(role: String, targets: [String], schedule: PlaybookSchedule)] = [
      ("Senior system-design architect", ["."], .weekly(.mon, TimeOfDay(hour: 8, minute: 0))),
      ("Application security reviewer", ["."], .weekly(.tue, TimeOfDay(hour: 8, minute: 0))),
      ("New engineer reading the code for the first time", ["."], .weekly(.wed, TimeOfDay(hour: 8, minute: 0))),
      ("Technical writer checking docs against code", ["docs/", "README.md"], .weekly(.thu, TimeOfDay(hour: 8, minute: 0))),
    ]
    for (starter, planned) in zip(starters, expected) {
      let playbook = try PlaybookParser.parse(id: starter.id, contents: starter.contents)
      XCTAssertEqual(playbook.role, planned.role, starter.id)
      XCTAssertEqual(playbook.targets, planned.targets, starter.id)
      XCTAssertEqual(playbook.schedule, planned.schedule, starter.id)
      XCTAssertEqual(playbook.provider, .claude, starter.id)
      XCTAssertEqual(playbook.account, .auto, starter.id)
      XCTAssertEqual(playbook.model, .auditDefault, starter.id)
      // Chase 2026-10-01 (plan §11 Q2): a new playbook runs Opus.
      XCTAssertEqual(playbook.resolvedModel, "opus", starter.id)
      XCTAssertEqual(playbook.timeLimitMinutes, 30, starter.id)
      XCTAssertTrue(playbook.body.contains("file:line"), "\(starter.id) asks for file:line")
    }
  }

  /// ⟲ D11: a starter just added is Off; a scheduled run skips until Chase turns it on.
  func testEachStarterIsOffByConstruction() throws {
    for starter in try StarterPlaybooks.bundled() {
      let playbook = try PlaybookParser.parse(id: starter.id, contents: starter.contents)
      let record = PlaybookRecord.discovered
      let quota = LaunchQuota(
        facts: QuotaFacts(subscription: .claudePersonal, fiveHourFraction: 0, weeklyFraction: 0, freshness: .exact),
        hasFiveHourWindow: true, hasWeeklyWindow: true)

      let decision = SpendGuard.decide(
        SpendGuardInput(
          trigger: .scheduled, playbook: playbook, scan: .valid(spendLinesHash: playbook.spendLinesHash),
          record: record, isPauseAll: false, isUsageOn: true, accounts: [.claudePersonal],
          quotas: [.claudePersonal: quota], scheduledRunsToday: 0, playbookScheduledRunsToday: 0))

      XCTAssertEqual(record.mode, .off, starter.id)
      XCTAssertEqual(decision, .skip(.notOn), starter.id)
    }
  }

  func testAMissingBundleIsAnErrorNotACrash() {
    XCTAssertThrowsError(try StarterPlaybooks.bundled(searching: [URL(fileURLWithPath: "/private/tmp")])) { error in
      XCTAssertEqual(error as? StarterPlaybooksError, .resourceBundleMissing)
    }
  }
}
