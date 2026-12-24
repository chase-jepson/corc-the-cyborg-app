import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F5 #1, #4: the target, Rotate To's explanations, and the move budget from the lineage.
final class FailoverTargetsTests: XCTestCase {
  private typealias F = FailoverFixtures
  private let accounts: [Subscription] = [.claudePersonal, .codexPersonal, .claudeWork]

  private func subject(_ account: Subscription, agent: AgentRef, folder: String = "/private/tmp/project") -> FailoverLaunchChecks.Subject {
    .init(agent: agent, folder: folder, target: .init(account: account, model: "model"))
  }

  private func roomEverywhere() -> [Subscription: LaunchQuota] {
    Dictionary(uniqueKeysWithValues: accounts.map { ($0, F.quota($0)) })
  }

  // MARK: Targets

  /// ⟲ Before C0b a Codex successor can't start (its launch needs writes), so Codex is never the target —
  /// another Claude account with room is, even when the Allocator would rank Codex first.
  func testCodexIsNeverTheTargetBeforeCodexWritesAreOn() {
    let before = FailoverTargets.choose(
      from: .claudePersonal, sessionModel: "opus", accounts: accounts, quotas: roomEverywhere(), isUsageOn: true,
      models: F.models, codexWritesEnabled: false)
    XCTAssertEqual(before.target?.subscription, .claudeWork)
    XCTAssertFalse(before.assessments.contains { $0.subscription.provider == .codex })

    let onlyCodex = FailoverTargets.choose(
      from: .claudePersonal, sessionModel: "opus", accounts: [.claudePersonal, .codexPersonal], quotas: roomEverywhere(),
      isUsageOn: true, models: F.models, codexWritesEnabled: false)
    XCTAssertNil(onlyCodex.target, "no target rather than one whose successor can't start")

    let after = FailoverTargets.choose(
      from: .claudePersonal, sessionModel: "opus", accounts: [.claudePersonal, .codexPersonal], quotas: roomEverywhere(),
      isUsageOn: true, models: F.models, codexWritesEnabled: true)
    XCTAssertEqual(after.target?.subscription, .codexPersonal)
    XCTAssertEqual(after.target?.model, "gpt-6-sol")
  }

  /// Rotate To lists every account: its own first, then each other one with the Allocator's word on it;
  /// Codex before C0b says why it is off.
  func testRotateToExplainsEveryAccount() {
    let options = RotateToOption.options(
      current: .claudePersonal, sessionModel: "opus", accounts: accounts, quotas: [:], isUsageOn: false,
      models: F.models, codexWritesEnabled: false)
    XCTAssertEqual(options.map(\.subscription), [.claudePersonal, .codexPersonal, .claudeWork])
    XCTAssertEqual(
      options.map(\.line),
      [
        "Claude Personal: this session's account", "Codex: can't take a session until Type into Codex sessions is on",
        "Claude Work: usage unknown — turn on usage",
      ])
    XCTAssertEqual(options.map { $0.unavailableReason != nil }, [false, true, false])
    XCTAssertEqual(options[1].model, "gpt-6-sol", "the session would run Settings' Codex model there")

    let withRoom = RotateToOption.options(
      current: .claudePersonal, sessionModel: "opus", accounts: [.claudePersonal, .codexPersonal],
      quotas: roomEverywhere(), isUsageOn: true, models: F.models, codexWritesEnabled: true)
    XCTAssertEqual(withRoom.map(\.line), ["Claude: this session's account", "Codex (gpt-6-sol): has room"])
  }

  func testNoAccountSaysWhyEachOneCant() {
    let options = RotateToOption.options(
      current: .claudePersonal, sessionModel: "opus", accounts: [.claudePersonal, .codexPersonal], quotas: [:],
      isUsageOn: false, models: F.models, codexWritesEnabled: true)
    XCTAssertEqual(
      FailoverTargets.whyNone(options), "No account can take this session now — Codex: usage unknown — turn on usage.")
    XCTAssertEqual(FailoverTargets.whyNone(Array(options.prefix(1))), "No other account is set up on this Mac.")
  }

  /// ⟲ Keep working at a limit with no target says why, account by account, from F5's own choice: a Codex
  /// account before Codex writes are on (which the choice leaves out), and each refusal the choice made.
  func testKeepWorkingWithNoTargetSaysWhyEachAccountCant() {
    func why(_ accounts: [Subscription], quotas: [Subscription: LaunchQuota], codexWritesEnabled: Bool) -> String {
      let choice = FailoverTargets.choose(
        from: .claudePersonal, sessionModel: "opus", accounts: accounts, quotas: quotas, isUsageOn: true,
        models: F.models, codexWritesEnabled: codexWritesEnabled)
      XCTAssertNil(choice.target)
      return FailoverTargets.whyNone(
        choice: choice, from: .claudePersonal, accounts: accounts, codexWritesEnabled: codexWritesEnabled)
    }
    XCTAssertEqual(
      why([.claudePersonal, .codexPersonal], quotas: roomEverywhere(), codexWritesEnabled: false),
      "No account can take this session now — Codex: can't take a session until Type into Codex sessions is on.",
      "this Mac before the Codex check")
    let busy = roomEverywhere().merging([.claudeWork: F.quota(.claudeWork, weekly: 0.95)]) { $1 }
    XCTAssertEqual(
      why(accounts, quotas: busy, codexWritesEnabled: false),
      "No account can take this session now — Codex: can't take a session until Type into Codex sessions is on; "
        + "Claude Work: weekly usage 95% — needs below 90%.")
    XCTAssertEqual(
      why([.claudePersonal], quotas: roomEverywhere(), codexWritesEnabled: false), "No other account is set up on this Mac.")
  }

  /// ⟲ CT-269: only when every other account is over the bound for room does the picker say Chase's sentence; any other
  /// reason, or no other account, says nothing.
  func testNoRoomWhySaysRoomOnlyWhenEveryOtherAccountIsOverTheBound() {
    func why(_ accounts: [Subscription], quotas: [Subscription: LaunchQuota]) -> String? {
      let choice = FailoverTargets.choose(
        from: .claudePersonal, sessionModel: "opus", accounts: accounts, quotas: quotas, isUsageOn: true,
        models: F.models, codexWritesEnabled: false)
      return FailoverTargets.noRoomWhy(choice: choice, from: .claudePersonal, accounts: accounts)
    }
    let busy = [Subscription.claudeWork: F.quota(.claudeWork, weekly: 0.92)]
    XCTAssertEqual(why([.claudePersonal, .claudeWork], quotas: busy), "No other account has room for a Hand Off now.")
    let fiveHour = [Subscription.claudeWork: F.quota(.claudeWork, fiveHour: 0.95)]
    XCTAssertEqual(why([.claudePersonal, .claudeWork], quotas: fiveHour), "No other account has room for a Hand Off now.")
    XCTAssertNil(why([.claudePersonal, .claudeWork, .codexPersonal], quotas: busy), "Codex writes off is another reason")
    XCTAssertNil(why([.claudePersonal, .claudeWork], quotas: [:]), "usage unknown is another reason")
    XCTAssertNil(why([.claudePersonal, .codexPersonal], quotas: [:]))
    XCTAssertNil(why([.claudePersonal], quotas: [:]))
  }

  // MARK: Hand Off Now's availability

  /// ⟲ Hand Off Now is on only when it can follow through: Rotate To's own refusal first (the replay seam,
  /// a Claude session before C0b, the active generation), then a move already asked, then a target with
  /// room — and off with every account's reason when there is none.
  func testHandOffNowIsOnOnlyWhenItCanFollowThrough() {
    let codex = F.target(.codexPersonal, name: "Codex", model: "gpt-6-sol")
    let options = RotateToOption.options(
      current: .claudePersonal, sessionModel: "opus", accounts: [.claudePersonal, .codexPersonal], quotas: [:],
      isUsageOn: true, models: F.models, codexWritesEnabled: false)
    func refusal(rotation: String? = nil, asked: Bool = false, target: FailoverTarget? = codex) -> String? {
      FailoverAvailability.refusal(
        FailoverAvailability.Facts(rotationRefusal: rotation, isMoveAsked: asked, target: target, options: options))
    }
    XCTAssertNil(refusal())
    XCTAssertEqual(refusal(rotation: RotationAvailability.noReplaySeam), RotationAvailability.noReplaySeam)
    XCTAssertEqual(refusal(asked: true), FailoverAvailability.alreadyAsked)
    XCTAssertEqual(
      refusal(target: nil), "No account can take this session now — Codex: can't take a session until Type into Codex sessions is on.")
  }

  /// ⟲ headed-1107d F1, F2: a target that can't start in this folder (Claude never trusted it) is known before any
  /// move. Hand Off Now is off with the launcher's own words, so no confirm and no move come first. A check that
  /// answers later with no refusal (the owner trusted the folder since) turns it on again.
  func testHandOffNowIsOffWhileTheTargetCantStartInThisFolder() {
    let pane = UUID()
    let checked = subject(.claudePersonal, agent: .init(agentID: AgentID(), generation: .first))
    let claude = F.target(.claudePersonal, name: "Claude", model: "haiku")
    let untrusted = ClaudeProjectTrust.notTrustedReason(account: "Claude")
    func refusal(_ checks: FailoverLaunchChecks) -> String? {
      FailoverAvailability.refusal(
        FailoverAvailability.Facts(
          rotationRefusal: nil, isMoveAsked: false, target: claude, options: [],
          launchRefusal: checks.offerRefusal(pane: pane, subject: checked)))
    }
    var checks = FailoverLaunchChecks()
    XCTAssertTrue(checks.isDue(pane: pane, subject: checked, uptime: F.uptime))
    let first = checks.starting(pane: pane, subject: checked)
    checks = first.checks
    XCTAssertFalse(checks.isDue(pane: pane, subject: checked, uptime: F.uptime), "one check at a time")
    checks = checks.answeredScheduled(first.ticket!, refusal: untrusted, startedAt: F.uptime)
    XCTAssertEqual(refusal(checks), "Open this folder once with Claude first.")
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: subject(.claudeWork, agent: checked.agent)), FailoverAvailability.checking)
    XCTAssertFalse(checks.isDue(pane: pane, subject: checked, uptime: F.uptime + 1))
    XCTAssertTrue(checks.isDue(pane: pane, subject: checked, uptime: F.uptime + FailoverLaunchChecks.maxAge))
    let next = checks.starting(pane: pane, subject: checked)
    checks = next.checks.answeredScheduled(next.ticket!, refusal: nil, startedAt: F.uptime + FailoverLaunchChecks.maxAge)
    XCTAssertNil(refusal(checks), "trusted since: the offer is on again")
  }

  /// ⟲ headed-1107f finding 2: before the FIRST answer for a pane and account, Hand Off is off (no say-why sentence).
  /// After an answer it is as before, and a re-check running keeps the last answer, so the offer never greys at each re-check.
  func testHandOffNowIsOffUntilTheFirstLaunchCheckAnswers() {
    let pane = UUID()
    let checked = subject(.claudePersonal, agent: .init(agentID: AgentID(), generation: .first))
    let claude = F.target(.claudePersonal, name: "Claude", model: "haiku")
    let untrusted = ClaudeProjectTrust.notTrustedReason(account: "Claude")
    func refusal(_ checks: FailoverLaunchChecks) -> String? {
      FailoverAvailability.refusal(
        FailoverAvailability.Facts(
          rotationRefusal: nil, isMoveAsked: false, target: claude, options: [],
          launchRefusal: checks.offerRefusal(pane: pane, subject: checked)))
    }
    var checks = FailoverLaunchChecks()
    XCTAssertEqual(refusal(checks), FailoverAvailability.checking, "no answer yet: off")
    XCTAssertFalse(FailoverAvailability.saysWhy(FailoverAvailability.checking), "and no can't-run sentence")
    let first = checks.starting(pane: pane, subject: checked)
    checks = first.checks
    XCTAssertEqual(refusal(checks), FailoverAvailability.checking, "the first check running is still no answer")
    XCTAssertEqual(
      checks.offerRefusal(pane: pane, subject: subject(.claudeWork, agent: checked.agent)), FailoverAvailability.checking, "another account has no answer")
    checks = checks.answeredScheduled(first.ticket!, refusal: nil, startedAt: F.uptime)
    XCTAssertNil(refusal(checks), "answered: may run")
    let second = checks.starting(pane: pane, subject: checked)
    checks = second.checks
    XCTAssertNil(refusal(checks), "a re-check running keeps the last answer")
    checks = checks.answeredScheduled(second.ticket!, refusal: untrusted, startedAt: F.uptime + 6)
    XCTAssertEqual(refusal(checks), "Open this folder once with Claude first.")
    XCTAssertTrue(FailoverAvailability.saysWhy(untrusted))
    checks = checks.starting(pane: pane, subject: checked).checks
    XCTAssertEqual(refusal(checks), "Open this folder once with Claude first.", "a re-check keeps a refusal too")
  }

  /// ⟲ Chase 11-07 ("Say why, in both"): a Codex limit banner whose Hand Off to Claude can't run adds why to its own
  /// words; a banner with no Hand Off adds nothing.
  func testABannerWhoseHandOffCantRunSaysWhy() throws {
    let harness = LimitWatchHarness(.codexPersonal)
    harness.policy = .ask
    harness.isUsageOn = true
    harness.target = LimitWatchHarness.claudeTarget
    harness.ranOneTurn()
    harness.hitsTheLimit(window: .unknown, resetsAt: nil)
    let banner = try XCTUnwrap(harness.banner)
    XCTAssertEqual(banner.text, "Codex usage limit reached. Resets: unknown.")
    XCTAssertEqual(
      FailoverText.handOffCantRun(on: banner, why: ClaudeProjectTrust.notTrustedReason(account: "Claude")),
      "Hand Off to Claude can't run: Open this folder once with Claude first.")
    XCTAssertNil(FailoverText.handOffCantRun(on: LimitWatchText.lastTurnFailedBanner(), why: "anything"))
  }

  /// ⟲ review-handoff2 M2: the sentence is for a Hand Off the owner can't start. While the pane's own move is asked, or
  /// its own rotation runs (the owner's own hand-off under way), the limit banner adds nothing. Any other reason it says.
  func testABannerSaysNoCantRunWhileThePanesOwnMoveIsUnderWay() throws {
    let harness = LimitWatchHarness(.codexPersonal)
    harness.policy = .ask
    harness.isUsageOn = true
    harness.target = LimitWatchHarness.claudeTarget
    harness.ranOneTurn()
    harness.hitsTheLimit(window: .unknown, resetsAt: nil)
    let banner = try XCTUnwrap(harness.banner)
    let asked = FailoverAvailability.refusal(.init(rotationRefusal: nil, isMoveAsked: true, target: nil, options: []))
    XCTAssertNil(FailoverText.handOffCantRun(on: banner, why: try XCTUnwrap(asked)), "the owner's own move is asked")
    XCTAssertNil(FailoverText.handOffCantRun(on: banner, why: RotationAvailability.running), "the pane's own rotation runs")
    XCTAssertEqual(
      FailoverText.handOffCantRun(on: banner, why: RotationAvailability.noReplaySeam),
      "Hand Off to Claude can't run: This build of Corc can't show a fresh session in the cell safely yet.")
  }

  /// ⟲ review-handoff F5: each account of a pane keeps its own answer — a Rotate To check of Claude Work never stands
  /// for Hand Off's Claude — and a slower check that started earlier never overwrites a newer answer.
  func testALaunchCheckAnswerIsPerAccountAndTheNewerCheckWins() {
    let pane = UUID()
    let agent = AgentRef(agentID: AgentID(), generation: .first)
    let personal = subject(.claudePersonal, agent: agent)
    let work = subject(.claudeWork, agent: agent)
    let untrusted = ClaudeProjectTrust.notTrustedReason(account: "Claude")
    var checks = FailoverLaunchChecks().answeredIndependent(pane: pane, subject: personal, refusal: untrusted, startedAt: F.uptime)
    checks = checks.answeredIndependent(pane: pane, subject: work, refusal: nil, startedAt: F.uptime + 1)
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: personal), untrusted, "Claude Work's answer took Claude's place")
    XCTAssertNil(checks.offerRefusal(pane: pane, subject: work))
    let due = checks.starting(pane: pane, subject: personal)
    checks = due.checks
    // The confirm's check started later and answered first; the due check's older answer lands after it.
    checks = checks.answeredIndependent(pane: pane, subject: personal, refusal: untrusted, startedAt: F.uptime + 3)
    checks = checks.answeredScheduled(due.ticket!, refusal: nil, startedAt: F.uptime + 2)
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: personal), untrusted, "an older check overwrote a newer answer")
    XCTAssertTrue(checks.isDue(pane: pane, subject: personal, uptime: F.uptime + 3 + FailoverLaunchChecks.maxAge))
  }

  /// ⟲ #64 L4: direct click and confirm answers can supersede a due answer without freeing its git job.
  func testALongScheduledCheckKeepsOwnershipThroughIndependentSuccessAndRefusal() {
    let pane = UUID()
    let checked = subject(.claudePersonal, agent: .init(agentID: AgentID(), generation: .first))
    let refused = "folder refused during independent check"
    let scheduled = FailoverLaunchChecks().starting(pane: pane, subject: checked)
    var checks = scheduled.checks
    let ticket = scheduled.ticket!
    checks = checks.answeredIndependent(pane: pane, subject: checked, refusal: nil, startedAt: 11)
    XCTAssertNil(checks.offerRefusal(pane: pane, subject: checked))
    XCTAssertFalse(checks.isDue(pane: pane, subject: checked, uptime: 11 + FailoverLaunchChecks.maxAge))
    checks = checks.answeredIndependent(pane: pane, subject: checked, refusal: refused, startedAt: 12)
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: checked), refused)
    XCTAssertFalse(checks.isDue(pane: pane, subject: checked, uptime: 12 + FailoverLaunchChecks.maxAge))
    checks = checks.answeredScheduled(ticket, refusal: nil, startedAt: 10)
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: checked), refused)
    XCTAssertTrue(checks.isDue(pane: pane, subject: checked, uptime: 12 + FailoverLaunchChecks.maxAge))
    let later = checks.starting(pane: pane, subject: checked)
    XCTAssertNotNil(later.ticket, "a later interval may schedule after release")
  }

  /// ⟲ #64 L4: two direct checks can finish in either order; the later-started answer owns the offer.
  func testConcurrentIndependentCompletionsKeepTheNewerStartedAnswer() {
    let pane = UUID()
    let checked = subject(.claudePersonal, agent: .init(agentID: AgentID(), generation: .first))
    let answers: [(String?, String?)] = [("old refusal", nil), (nil, "new refusal")]
    for (older, newer) in answers {
      var checks = FailoverLaunchChecks()
      checks = checks.answeredIndependent(pane: pane, subject: checked, refusal: newer, startedAt: 11)
      checks = checks.answeredIndependent(pane: pane, subject: checked, refusal: older, startedAt: 10)
      XCTAssertEqual(checks.offerRefusal(pane: pane, subject: checked), newer)
      XCTAssertFalse(checks.isDue(pane: pane, subject: checked, uptime: 11 + FailoverLaunchChecks.maxAge - 1))
    }
  }

  /// ⟲ #64 L4: another pane/account is independent; a copied, old, or wrong ticket cannot release a new job.
  func testScheduledTicketsCannotClearAnotherJobOrTheirReplacement() {
    let pane = UUID()
    let otherPane = UUID()
    let agent = AgentRef(agentID: AgentID(), generation: .first)
    let personal = subject(.claudePersonal, agent: agent)
    let work = subject(.claudeWork, agent: agent)
    let first = FailoverLaunchChecks().starting(pane: pane, subject: personal)
    let other = first.checks.starting(pane: otherPane, subject: personal)
    let account = other.checks.starting(pane: pane, subject: work)
    var checks = account.checks
    XCTAssertNotNil(other.ticket)
    XCTAssertNotNil(account.ticket)
    checks = checks.answeredScheduled(other.ticket!, refusal: nil, startedAt: 11)
    XCTAssertFalse(checks.isDue(pane: pane, subject: personal, uptime: 100))
    XCTAssertFalse(checks.isDue(pane: pane, subject: work, uptime: 100))
    checks = checks.answeredScheduled(first.ticket!, refusal: "first", startedAt: 10)
    let replacement = checks.starting(pane: pane, subject: personal)
    checks = replacement.checks.answeredScheduled(first.ticket!, refusal: nil, startedAt: 20)
    XCTAssertFalse(checks.isDue(pane: pane, subject: personal, uptime: 100), "duplicate old ticket released replacement")
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: personal), "first", "duplicate old ticket approved replacement")
    let wrongKey = checks.answeredScheduled(account.ticket!, refusal: nil, startedAt: 21)
    XCTAssertFalse(wrongKey.isDue(pane: pane, subject: personal, uptime: 100))
    checks = wrongKey.answeredScheduled(replacement.ticket!, refusal: "second", startedAt: 22)
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: personal), "second")
  }

  /// ⟲ #64 L4: an old nil answer cannot authorize a new generation, agent, folder, or target in the same pane.
  func testReplacementSubjectsCannotReadAnEarlierAllowedAnswer() throws {
    let pane = UUID()
    let agent = AgentRef(agentID: AgentID(), generation: .first)
    let original = subject(.claudePersonal, agent: agent)
    let allowed = FailoverLaunchChecks().answeredIndependent(pane: pane, subject: original, refusal: nil, startedAt: 10)
    let replacements = [
      subject(.claudePersonal, agent: .init(agentID: agent.agentID, generation: try agent.generation.next())),
      subject(.claudePersonal, agent: .init(agentID: AgentID(), generation: .first)),
      subject(.claudePersonal, agent: agent, folder: "/private/tmp/another"),
      FailoverLaunchChecks.Subject(agent: agent, folder: original.folder,
        target: .init(account: .claudePersonal, model: "another model")),
    ]
    for replacement in replacements {
      XCTAssertEqual(allowed.offerRefusal(pane: pane, subject: replacement), FailoverAvailability.checking)
      XCTAssertTrue(allowed.isDue(pane: pane, subject: replacement, uptime: 10))
    }
  }

  /// ⟲ #64 L4: a vanished subject frees its own scheduled slot without turning absence into approval.
  func testDisappearedScheduledSubjectPublishesNoAllowance() {
    let pane = UUID()
    let checked = subject(.claudePersonal, agent: .init(agentID: AgentID(), generation: .first))
    let started = FailoverLaunchChecks().starting(pane: pane, subject: checked)
    let checks = started.checks.abandonedScheduled(started.ticket!)
    XCTAssertEqual(checks.offerRefusal(pane: pane, subject: checked), FailoverAvailability.checking)
    XCTAssertTrue(checks.isDue(pane: pane, subject: checked, uptime: 100))
    let late = checks.answeredScheduled(started.ticket!, refusal: nil, startedAt: 10)
    XCTAssertEqual(late.offerRefusal(pane: pane, subject: checked), FailoverAvailability.checking)
  }

  /// History's move back names the account the latest move that took over left; a rolled-back move and a
  /// later rotation on the new account do not change it.
  func testTheMoveBackNamesTheAccountTheLatestMoveLeft() throws {
    let lineage = try F.lineage([
      (0, try F.start(1, .launch)),
      (10, try F.start(2, .failover, .codexPersonal)),
      (10, try F.cutover(1, 2)),
      (20, try F.start(3, .rotation, .codexPersonal)),
      (20, try F.cutover(2, 3)),
      (30, try F.start(4, .failover, .claudeWork)),
      (30, .rolledBack(from: try F.generation(3), successor: try F.generation(4), reason: "it exited")),
    ])
    XCTAssertEqual(FailoverTargets.movedFrom(in: lineage), .claudePersonal)
    XCTAssertNil(FailoverTargets.movedFrom(in: try F.lineage([(0, try F.start(1, .launch))])))
  }

  // MARK: The move budget (A15, PF8)

  /// ⟲ Two usage moves that took over in the last 24 hours stop a third automatic one (PF8); a move that
  /// rolled back never took over and does not count. The bound comes from the journal, so it outlives a
  /// restart.
  func testTwoMovesTodayStopAThirdAutomaticOne() throws {
    let hours: TimeInterval = 60 * 60
    let oneMove = try F.lineage([
      (-20 * hours, try F.start(1, .launch)),
      (-10 * hours, try F.start(2, .failover, .codexPersonal)),
      (-10 * hours, try F.cutover(1, 2)),
      (-5 * hours, try F.start(3, .failover)),
      (-5 * hours, .rolledBack(from: try F.generation(2), successor: try F.generation(3), reason: "it exited")),
    ])
    XCTAssertEqual(FailoverBudget.allowance(lineage: oneMove, dailyMoves: 2, now: F.now), .allowed)

    let secondStart = LineageEvent(at: F.now.addingTimeInterval(-4 * hours), change: try F.start(4, .failover))
    let secondCutover = LineageEvent(at: F.now.addingTimeInterval(-4 * hours), change: try F.cutover(2, 4))
    let twoMoves = try oneMove.applying(secondStart).applying(secondCutover)
    let refused = MoveAllowance.refused(.dailyBound(used: 2, limit: 2))
    XCTAssertEqual(FailoverBudget.allowance(lineage: twoMoves, dailyMoves: 2, now: F.now), refused)
    let later = F.now.addingTimeInterval(15 * hours)
    XCTAssertEqual(
      FailoverBudget.allowance(lineage: twoMoves, dailyMoves: 2, now: later), .allowed,
      "the window rolls: the first move is more than 24 hours old")
    XCTAssertEqual(FailoverBudget.allowance(lineage: twoMoves, dailyMoves: 3, now: F.now), .allowed, "Settings' number")
  }

  /// S1: a hold the caller names reads as the bound's sentence does.
  func testAHeldMoveSaysWhyItWaits() {
    XCTAssertEqual(
      MoveBudgetRefusal.held("Rotation is set to Ask first in Settings ▸ Automation").text,
      "Rotation is set to Ask first in Settings ▸ Automation, so this session waits.")
    XCTAssertEqual(MoveBudgetRefusal.held("Corc is still reading this agent's history.").text,
      "Corc is still reading this agent's history, so this session waits.")
  }

  /// ⟲ Three successor starts in the last hour — rotations count too (I16) — stop an automatic move.
  func testThreeStartsThisHourStopAnAutomaticMove() throws {
    let minutes: TimeInterval = 60
    var lineage = try F.lineage([(-50 * minutes, try F.start(1, .launch))])
    for raw in UInt64(2)...4 {
      let at = F.now.addingTimeInterval(-Double(40 - Int(raw) * 5) * minutes)
      lineage = try lineage.applying(LineageEvent(at: at, change: try F.start(raw, .rotation)))
      lineage = try lineage.applying(LineageEvent(at: at, change: try F.cutover(raw - 1, raw)))
    }
    XCTAssertEqual(
      FailoverBudget.allowance(lineage: lineage, dailyMoves: 2, now: F.now), .refused(.hourlyBound(used: 3, limit: 3)))
  }
}
