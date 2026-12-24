import AgentSignalsCore
import Foundation
import OrchestrationCore
import SessionRotation
import XCTest
@testable import CorcAsksCore

/// Step 6 A1 #1 (rotation, A1–A3): every rotation state that asks, and every reason a due rotation names, gets §4.4's
/// words, the banner's own buttons with Corc's verbs, a size and routes — from the detail, never the banner's text.
final class FeedRotationTests: XCTestCase {
  private func ask(_ status: RotationStatus, percent: Int? = 72, hasHandoff: Bool = false) throws -> CorcAsk {
    try XCTUnwrap(Ask.only(Ask.showing(Ask.rotation(status, percent: percent, hasHandoff: hasHandoff))))
  }

  private func yesNo(_ yes: String, _ yesRoute: CorcAskRoute, _ no: String, _ noRoute: CorcAskRoute) -> [CorcAskButton] {
    [Ask.button(.yes, yes, yesRoute), Ask.button(.no, no, noRoute)]
  }

  func testADueRotationNamesItsReasonAndOffersRotateAndNotNow() throws {
    let expected: [(RotationReason?, Int?, String)] = [
      (.context, 72, "Pane \"api\" is almost full (72%). Rotate it to a fresh session now?"),
      (.context, nil, "Pane \"api\" is almost full. Rotate it to a fresh session now?"),
      (nil, 72, "Pane \"api\" is almost full (72%). Rotate it to a fresh session now?"),
      (.tokens, 72, "Pane \"api\" passed its token cap. Rotate it to a fresh session now?"),
      (.budget, 72, "Pane \"api\" has run for a long time. Rotate it to a fresh session now?"),
      (.compaction, 72, "Pane \"api\" compacted its context on its own. Rotate it to a fresh session now?"),
      (.usageNear, 72, "Pane \"api\" is near its usage limit. Rotate it to a fresh session now?"),
      (.usageLimit, 72, "Pane \"api\" hit its usage limit. Rotate it to a fresh session now?"),
      (.owner, 72, "You asked for a fresh session in pane \"api\". Rotate it now?"),
      (.contextFull, 72, "Pane \"api\" is full. Rotate it to a fresh session now?"),
    ]
    XCTAssertEqual(Set(expected.compactMap(\.0)), Set(RotationReason.allCases), "every reason has its words")
    for (reason, percent, words) in expected {
      let due = try ask(Ask.pending(reason), percent: percent)
      XCTAssertEqual(due.words, words, "\(String(describing: reason)) \(String(describing: percent))")
      XCTAssertEqual(due.kind, .rotation)
      XCTAssertEqual(due.buttons, yesNo("Rotate", Ask.onBanner(.rotateNow), "Not now", Ask.onBanner(.notNow)))
      XCTAssertEqual(due.size, .small)
    }
  }

  /// A budget rotation's words never claim a percent (R22): "almost full (72%)" is false for it.
  func testOnlyAContextRotationNamesThePercent() throws {
    for reason in RotationReason.allCases where reason != .context {
      XCTAssertFalse(try ask(Ask.pending(reason), percent: 72).words.contains("72"), "\(reason)")
    }
  }

  func testAskFirstHasNoNotNowSoItsNoIsLater() throws {
    let askFirst = try ask(Ask.pending(.budget, wait: .askFirst))
    XCTAssertEqual(askFirst.words, "Pane \"api\" has run for a long time. Rotate it to a fresh session now?")
    XCTAssertEqual(askFirst.buttons, yesNo("Rotate", Ask.onBanner(.rotateNow), "Later", .later))
  }

  func testRotatingAtTheNextPauseOffersRotateNowAndLater() throws {
    let forced = try ask(Ask.pending(.context, isForced: true))
    XCTAssertEqual(forced.words, "Pane \"api\" rotates at the next pause. Rotate it now?")
    XCTAssertEqual(forced.buttons, yesNo("Rotate now", Ask.onBanner(.rotateNow), "Later", .later))
    XCTAssertEqual(forced.kind, .rotation)
  }

  func testAFullContextOffersStartFreshLaterAndShowHandoff() throws {
    let full = try ask(Ask.pending(.contextFull, isContextFull: true), hasHandoff: true)
    XCTAssertEqual(full.words, "Pane \"api\" is full. It can't take more input. Start a fresh session?")
    XCTAssertEqual(
      full.buttons,
      yesNo("Start fresh", Ask.onBanner(.startFreshSession), "Later", .later)
        + [Ask.button(.other, "Show handoff", Ask.onBanner(.showHandoff))])
    XCTAssertEqual(full.size, .large)
    XCTAssertEqual(full.kind, .contextFull)
    XCTAssertEqual(try ask(Ask.pending(.contextFull, isContextFull: true)).size, .small, "no handoff: ✓ and ✗ only")
  }

  /// The hold after two retried rollbacks keeps its own way out beside Start Fresh Session (review-proc MUST-1):
  /// ✓ is still Start fresh, and ✗ is the banner's own Not Now.
  func testAFullContextOnARetryHoldKeepsStartFreshAsYesAndNotNowAsNo() throws {
    let full = try ask(Ask.pending(.contextFull, wait: .goalKeepsWorking, isContextFull: true), hasHandoff: true)
    XCTAssertEqual(
      full.buttons,
      yesNo("Start fresh", Ask.onBanner(.startFreshSession), "Not now", Ask.onBanner(.notNow)) + [
        Ask.button(.other, "Try again", Ask.onBanner(.tryAgain)),
        Ask.button(.other, "Show handoff", Ask.onBanner(.showHandoff)),
      ])
  }

  func testTheDependentsHoldNamesTheWorkNotTheReason() throws {
    let expected = "Pane \"api\" has work running: 2 teammates and 1 sub-agent. Rotating ends it. Rotate anyway?"
    for reason in [RotationReason.context, .owner, .usageLimit, .usageNear] {
      let held = try ask(Ask.pending(reason, wait: .subAgentsRunning(Ask.deps)))
      XCTAssertEqual(held.words, expected, "\(reason): A1 brief line, never worded by reason")
      XCTAssertEqual(held.buttons, yesNo("Rotate anyway", Ask.onBanner(.rotateAnyway), "Not now", Ask.onBanner(.notNow)))
    }
    let full = try ask(Ask.pending(.usageLimit, wait: .subAgentsRunning(Ask.deps), isContextFull: true))
    XCTAssertEqual(
      full.words,
      "Pane \"api\" is full. It has work running: 2 teammates and 1 sub-agent. Rotating ends it. Rotate anyway?")
    XCTAssertEqual(full.kind, .contextFull)
  }

  func testBackgroundProcessesOfferRotateAnywayAndCancelRotation() throws {
    let status = RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([Ask.npm, Ask.node]))
    let held = try ask(status)
    XCTAssertEqual(held.words, "Pane \"api\" has background processes running: npm, node. Rotate anyway and stop them?")
    XCTAssertEqual(
      held.buttons, yesNo("Rotate anyway", Ask.onBanner(.rotateAnyway), "Cancel rotation", Ask.onBanner(.cancelRotation)))
  }

  /// ⟲ lane-mark10 item 8 (headed-mark2 M3), mutant "always plural": one process is named in the singular, with the same buttons.
  func testOneBackgroundProcessIsSingular() throws {
    let held = try ask(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([Ask.npm])))
    XCTAssertEqual(held.words, "Pane \"api\" has a background process running: npm. Rotate anyway and stop it?")
    XCTAssertEqual(
      held.buttons, yesNo("Rotate anyway", Ask.onBanner(.rotateAnyway), "Cancel rotation", Ask.onBanner(.cancelRotation)))
  }

  /// ⟲ lane-mark14 L1 (headed-mark5 R5: "…has a background process running: git. Rotate anyway and stop it?"), mutant "the ask names git": Rotate Anyway never stops git, so a hold
  /// of git alone asks nothing, and a hold of git with other processes asks to stop only those.
  func testTheAskNeverOffersToStopGit() throws {
    let git = ProtectedOperation(kind: .process, name: "git", pid: 4_401, parent: 1)
    let gitOnly = RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([git]))
    XCTAssertNil(Ask.only(Ask.showing(Ask.rotation(gitOnly, percent: 72, hasHandoff: false))), "an ask offered to stop git")
    let mixed = try ask(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([Ask.npm, git])))
    XCTAssertEqual(mixed.words, "Pane \"api\" has a background process running: npm. Rotate anyway and stop it?")
  }

  /// ⟲ lane-mark17 item 1 (headed-mark8 R5: "…running: . Rotate anyway and stop them?"), mutant "no names still asks": a banner that offers Rotate Anyway with only git to name asks
  /// nothing, whatever its detail says.
  func testAHoldWithNoProcessToNameAsksNothing() throws {
    let git = ProtectedOperation(kind: .process, name: "git", pid: 4_401, parent: 1)
    let banner = PaneAutomationBanner(
      source: .rotation, text: "Waiting for git to finish.",
      detail: PaneAutomationBannerDetail(
        .rotation(.backgroundProcesses(canRotateAnyway: true), reason: .context), numbers: PaneAutomationBannerNumbers(operations: [git])),
      buttons: [AutomationBannerButton("Rotate Anyway", action: .rotateAnyway), AutomationBannerButton("Cancel", action: .cancelRotation)])
    XCTAssertNil(Ask.only(Ask.showing(banner)), "an ask with no names was shown")
  }

  /// ⟲ lane-mark17 item 1 (headed-mark8 R5), mutant "a Bash job that runs git alone offers Rotate Anyway": the agent's `git cat-file` under its shell, at the pending mark, offers
  /// no ask.
  func testTheAgentsBashJobRunningGitAloneAsksNothing() throws {
    let shell = ProtectedOperation(kind: .process, name: "zsh", pid: 4_400, parent: 1)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 4_401, parent: 4_400)
    let status = RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([shell, git]))
    XCTAssertNil(Ask.only(Ask.showing(Ask.rotation(status, percent: 10))), "an ask offered to stop git's shell")
  }

  /// ⟲ lane-mark6 item 8b, mutant "one words for every hold": the bubble names the hold's reason as its banner does. Live (headed-mark), the banner said background processes keep starting
  /// (Python), and the bubble said the pane keeps working on its own.
  func testARetryHoldOffersTryAgainAndNotNow() throws {
    let waits: [(RotationWait, String)] = [
      (.goalKeepsWorking, "Codex keeps working on a goal in pane \"api\", so its rotation is paused. Try again?"),
      (.backgroundTasksKeepWorking, "Claude keeps starting turns on its own in pane \"api\", so its rotation is paused. Try again?"),
      (.keptWorkingAfterHandoff, "Pane \"api\" kept working after its handoff, so its rotation is paused. Try again?"),
      (.processesKeepStarting([Ask.npm]), "Background processes keep starting in pane \"api\" during the handoff (npm), so its rotation is paused. Try again?"),
      (.cliHelpersKeepRunning([Ask.node]), "The CLI in pane \"api\" kept running node past my wait, so its rotation is paused. Try again?"),
      (.dependentsKeepStarting(Ask.deps), "New work keeps starting in pane \"api\" during the handoff (\(Ask.deps.listText)), so its rotation is paused. Try again?"),
    ]
    for (wait, words) in waits {
      let held = try ask(Ask.pending(.context, wait: wait))
      XCTAssertEqual(held.words, words, "\(wait)")
      XCTAssertEqual(held.buttons, yesNo("Try again", Ask.onBanner(.tryAgain), "Not now", Ask.onBanner(.notNow)))
    }
    XCTAssertEqual(
      try ask(Ask.pending(.context, wait: .goalKeepsWorking, isLimitBlocked: true)).words,
      "Pane \"api\" hit its usage limit and keeps working on its own. Its rotation is paused. Try again?")
  }

  /// ⟲ CX8d: the owner's toggle stopped it. The pane says so, and Corc asks nothing: "did not finish… Try again?" was false, and the toggle coming back lets it go again.
  func testTheTogglesStopAsksNothing() {
    let stopped = RotationStatus(phase: .rolledBack, lastRollback: .typingTurnedOff)
    let banner = Ask.rotation(stopped)
    XCTAssertNotNil(banner, "the pane says it")
    XCTAssertTrue(CorcAskFeed.asks(from: Ask.showing(banner)).isEmpty)
  }

  /// ⟲ CX8d: a failed try, with the toggle off. The pane's banner lost Try Again, so Corc asks no "Try again?" over it. With the button it does.
  func testNoTryAgainOnTheBannerMeansNoTryAgainInTheBubble() throws {
    let failed = RotationStatus(phase: .rolledBack, lastRollback: .noHandoff)
    let banner = try XCTUnwrap(Ask.rotation(failed))
    XCTAssertFalse(CorcAskFeed.asks(from: Ask.showing(banner)).isEmpty, "with the button it asks")
    XCTAssertTrue(CorcAskFeed.asks(from: Ask.showing(banner.withoutButton(.tryAgain))).isEmpty)
  }

  func testInputThatStoppedTheRotationOffersTryAgain() throws {
    let cases: [(RotationRollback?, String)] = [
      (nil, "You typed in pane \"api\", so its rotation stopped. Try it again?"),
      (.youTyped, "You typed in pane \"api\", so its rotation stopped. Try it again?"),
      (.unsentDraft, "Pane \"api\" has text you did not send, so its rotation stopped. Send it, then try again."),
      (
        .unseenEnter,
        "I could not see your last Enter in pane \"api\" send a prompt, so its rotation stopped. Send your next prompt, then try again."
      ),
    ]
    for (rollback, words) in cases {
      let stopped = try ask(Ask.pending(.context, wait: .stoppedByYourInput, lastRollback: rollback))
      XCTAssertEqual(stopped.words, words)
      XCTAssertEqual(stopped.buttons, yesNo("Try again", Ask.onBanner(.tryAgain), "Later", .later))
    }
  }

  func testUnsentInputAtALimitOrInAFullSessionSaysToSendItFirst() throws {
    let atLimit = RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unsentDraft)
    XCTAssertEqual(
      try ask(atLimit).words, "Pane \"api\" is at its usage limit. It has text you did not send. Send it, then try again.")
    let enterAtLimit = RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unseenEnter)
    XCTAssertEqual(
      try ask(enterAtLimit).words,
      "Pane \"api\" is at its usage limit. I could not see your last Enter send a prompt. Send your next prompt, then try again.")
    let full = try ask(Ask.pending(.contextFull, isContextFull: true, lastRollback: .unsentDraft))
    XCTAssertEqual(full.words, "Pane \"api\" is full. It has text you did not send. Send it, then start fresh.")
    XCTAssertEqual(full.buttons, yesNo("Start fresh", Ask.onBanner(.startFreshSession), "Later", .later))
    XCTAssertEqual(full.kind, .contextFull)
    XCTAssertEqual(
      try ask(Ask.pending(.contextFull, isContextFull: true, lastRollback: .unseenEnter)).words,
      "Pane \"api\" is full. I could not see your last Enter send a prompt. Send your next prompt, then start fresh.")
  }

  func testAFailedRotationOffersTryAgainLaterAndShowDetails() throws {
    let failed = try ask(RotationStatus(phase: .rolledBack, lastRollback: .noHandoff))
    XCTAssertEqual(failed.words, "The rotation of pane \"api\" did not finish. The pane keeps working. Try again?")
    XCTAssertEqual(
      failed.buttons,
      yesNo("Try again", Ask.onBanner(.tryAgain), "Later", .later)
        + [Ask.button(.other, "Show details", Ask.onBanner(.showDetails))])
    XCTAssertEqual(failed.size, .large)
    let twice = try ask(Ask.pending(.context, wait: .pausedAfterFailures, lastRollback: .keptWorkingAfterHandoff))
    XCTAssertEqual(twice.words, "The rotation of pane \"api\" failed twice in a row. The pane keeps working. Try again?")
  }

  /// A session that ended in its handoff turn is gone: no "keeps working", no Try Again (review-f3 B6).
  func testAFailureWhoseSessionEndedOffersOnlyShowDetails() throws {
    let ended = try ask(RotationStatus(phase: .rolledBack, lastRollback: .predecessorEnded))
    XCTAssertEqual(ended.words, "The rotation of pane \"api\" did not finish. Its session ended during the handoff.")
    XCTAssertEqual(ended.buttons, yesNo("Show details", Ask.onBanner(.showDetails), "Later", .later))
  }

  func testAFullSessionWhoseFreshSessionDidNotStartOffersStartFreshAgain() throws {
    let failed = try ask(Ask.pending(.contextFull, isContextFull: true, lastRollback: .noHandoff))
    XCTAssertEqual(failed.words, "Pane \"api\" is full. Its fresh session did not start. Start one again?")
    XCTAssertEqual(
      failed.buttons,
      yesNo("Start fresh", Ask.onBanner(.startFreshSession), "Later", .later)
        + [Ask.button(.other, "Show details", Ask.onBanner(.showDetails))])
    XCTAssertEqual(failed.kind, .contextFull)
  }
}
