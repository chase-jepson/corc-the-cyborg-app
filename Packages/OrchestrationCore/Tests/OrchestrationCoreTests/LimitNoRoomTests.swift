import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// CT-269 (Chase 11-11, "Say why"): at a usage limit where other accounts exist and none has room, the limit banner's
/// own words say why. The case is headed-1107f: a Codex pane at its limit, Claude Personal at 92 % weekly.
final class LimitNoRoomTests: XCTestCase {
  private typealias Harness = LimitWatchHarness
  private typealias F = FailoverFixtures
  private let sentence = "No other account has room for a Hand Off now."

  private func choice(
    from blocked: Subscription, accounts: [Subscription], quotas: [Subscription: LaunchQuota], codexWrites: Bool
  ) -> FailoverTargetChoice {
    FailoverTargets.choose(
      from: blocked, sessionModel: "opus", accounts: accounts, quotas: quotas, isUsageOn: true, models: F.models,
      codexWritesEnabled: codexWrites)
  }

  /// A Codex pane at its weekly limit; `claudeWeekly` is the only other account's weekly use.
  private func codexPane(policy: LimitPolicy, claudeWeekly: Double) -> Harness {
    let accounts: [Subscription] = [.codexPersonal, .claudePersonal]
    let pane = Harness(.codexPersonal)
    pane.codexWritesEnabled = true
    pane.policy = policy
    pane.isUsageOn = true
    pane.accounts = accounts
    pane.choice = choice(
      from: .codexPersonal, accounts: accounts, quotas: [.claudePersonal: F.quota(.claudePersonal, weekly: claudeWeekly)],
      codexWrites: true)
    pane.target = pane.choice?.target
    pane.ranOneTurn()
    pane.hitsTheLimit(window: .weekly, resetsAt: Harness.weeklyResetAt)
    return pane
  }

  func testExpiredResetReflectsCurrentHandOffAvailabilityAndRoom() throws {
    let pane = codexPane(policy: .ask, claudeWeekly: 0.30)
    let carried = try XCTUnwrap(pane.watch.carriedWait)
    let expiry = Harness.weeklyResetAt.addingTimeInterval(LimitWatchWaits.keptPastReset)
    pane.exits()
    pane.relaunch(carrying: carried, at: expiry.addingTimeInterval(-1))
    XCTAssertEqual(pane.banner?.buttons.contains { $0.action == .handOffNow }, true)
    pane.tick(at: expiry)
    XCTAssertEqual(pane.banner?.buttons.contains { $0.action == .handOffNow }, true, "a current target is still offered")
    pane.choice = choice(from: .codexPersonal, accounts: pane.accounts,
      quotas: [.claudePersonal: F.quota(.claudePersonal, weekly: 0.92)], codexWrites: true)
    pane.tick(at: expiry.addingTimeInterval(1))
    let noRoom = try XCTUnwrap(pane.banner, "the new no-room explanation is still visible")
    XCTAssertTrue(noRoom.text.contains(sentence))
    XCTAssertFalse(noRoom.buttons.contains { $0.action == .handOffNow })
    pane.accounts = [.codexPersonal]
    pane.choice = choice(from: .codexPersonal, accounts: pane.accounts, quotas: [:], codexWrites: true)
    pane.tick(at: expiry.addingTimeInterval(2))
    XCTAssertNil(pane.banner, "only the expired reset announcement is left")
    XCTAssertTrue(pane.handOffs.isEmpty)
    XCTAssertEqual(pane.typedContinues, 0)
  }

  /// ⟲ The live case: the other account is at 92 %, a target needs below 90 %. Every policy says why.
  func testTheOnlyOtherAccountOverTheBoundSaysNoRoom() throws {
    for policy in [LimitPolicy.waitAndResume, .ask, .keepWorking] {
      let banner = try XCTUnwrap(codexPane(policy: policy, claudeWeekly: 0.92).banner, "\(policy)")
      XCTAssertTrue(banner.text.hasSuffix(" \(sentence)"), banner.text)
      XCTAssertEqual(banner.detail.numbers.notes, [.noRoom(why: sentence)])
      XCTAssertFalse(banner.buttons.contains { $0.action == .handOffNow })
    }
  }

  /// ⟲ A target with room: nothing new, and Hand Off stays.
  func testATargetWithRoomAddsNothing() throws {
    let banner = try XCTUnwrap(codexPane(policy: .ask, claudeWeekly: 0.5).banner)
    XCTAssertFalse(banner.text.contains("Hand Off now"), banner.text)
    XCTAssertEqual(banner.detail.numbers.notes, [])
    XCTAssertTrue(banner.buttons.contains { $0.action == .handOffNow })
  }

  /// A Claude pane at its limit on a Mac with these accounts, the choice made for real (Codex writes off).
  private func claudePane(policy: LimitPolicy, accounts: [Subscription], quotas: [Subscription: LaunchQuota]) -> Harness {
    let pane = Harness()
    pane.policy = policy
    pane.isUsageOn = true
    pane.accounts = accounts
    pane.choice = choice(from: .claudePersonal, accounts: accounts, quotas: quotas, codexWrites: false)
    pane.ranOneTurn()
    pane.hitsTheLimit()
    return pane
  }

  private let claudeLine = "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM."
  private let codexWhy = "No account can take this session now — Codex: can't take a session until Type into Codex sessions is on."

  /// ⟲ Out for another reason (Codex writes are off): Wait and resume and Ask say nothing new; Keep working says the old detail.
  func testAnotherReasonAddsNothingExceptUnderKeepWorking() throws {
    let accounts: [Subscription] = [.claudePersonal, .codexPersonal]
    for policy in [LimitPolicy.waitAndResume, .ask] {
      let banner = try XCTUnwrap(claudePane(policy: policy, accounts: accounts, quotas: [:]).banner)
      XCTAssertEqual(banner.text, claudeLine)
      XCTAssertEqual(banner.detail.numbers.notes, [])
    }
    let keep = try XCTUnwrap(claudePane(policy: .keepWorking, accounts: accounts, quotas: [:]).banner)
    XCTAssertEqual(keep.text, "\(claudeLine) \(codexWhy)")
    XCTAssertEqual(keep.detail.numbers.notes, [.noTarget(why: codexWhy)])
  }

  /// ⟲ Mixed: one account over the bound, Codex writes off. Not "no room" alone, so Wait and resume says nothing and Keep working says the detail.
  func testMixedReasonsAreNotTheNoRoomSentence() throws {
    let accounts: [Subscription] = [.claudePersonal, .claudeWork, .codexPersonal]
    let quotas = [Subscription.claudeWork: F.quota(.claudeWork, weekly: 0.92)]
    let waiting = try XCTUnwrap(claudePane(policy: .waitAndResume, accounts: accounts, quotas: quotas).banner)
    XCTAssertEqual(waiting.text, "Claude Personal 5-hour limit reached. Claude Personal should continue on its own at 3:10 PM.")
    XCTAssertEqual(waiting.detail.numbers.notes, [])
    let keep = try XCTUnwrap(claudePane(policy: .keepWorking, accounts: accounts, quotas: quotas).banner)
    XCTAssertTrue(keep.text.contains("Claude Work: weekly usage 92% — needs below 90%; Codex: can't take"), keep.text)
    XCTAssertFalse(keep.text.contains(sentence), keep.text)
  }

  /// ⟲ No other account set up: a single-account owner gets no extra sentence at a limit (Keep working keeps its own).
  func testNoOtherAccountChangesNothing() throws {
    let pane = Harness()
    pane.isUsageOn = true
    pane.accounts = [.claudePersonal]
    pane.choice = choice(from: .claudePersonal, accounts: [.claudePersonal], quotas: [:], codexWrites: false)
    pane.ranOneTurn()
    pane.hitsTheLimit()
    let banner = try XCTUnwrap(pane.banner)
    XCTAssertEqual(banner.text, "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.")
    XCTAssertEqual(banner.detail.numbers.notes, [])
  }
}
