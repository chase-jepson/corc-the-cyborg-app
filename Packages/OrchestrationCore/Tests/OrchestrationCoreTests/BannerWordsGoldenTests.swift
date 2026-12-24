import Foundation
import XCTest
@testable import OrchestrationCore

/// ⟲ Step 6 A0: the structured `detail` changes no banner's words. Every banner in `BannerCatalog` — its source,
/// tone, buttons, expiry, place before the limit banner and text — and every badge, exactly as `main` d8842a4e
/// shows them. A change here is a change Chase sees in the pane: it needs his review, not a new golden.
final class BannerWordsGoldenTests: XCTestCase {
  func testEveryBannerSaysTodaysWords() {
    let lines = BannerCatalog.all.map(Self.line)
    if let out = ProcessInfo.processInfo.environment["A0_GOLDEN_OUT"] {
      try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
    }
    let golden = Self.golden.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    XCTAssertEqual(lines.count, golden.count, "the catalog and the golden list differ in length")
    for (line, expected) in zip(lines, golden) where line != expected {
      XCTFail("words changed:\n  now:    \(line)\n  golden: \(expected)")
    }
  }

  static func line(_ entry: BannerCatalog.Entry) -> String {
    var parts: [String] = []
    if let banner = entry.banner {
      let buttons = banner.buttons.map { "\($0.title)=\($0.action)" }.joined(separator: ", ")
      let expiry = banner.expiresAt.map { "+\(Int($0.timeIntervalSince(BannerCatalog.t0)))s" } ?? "-"
      parts.append(
        "banner \(banner.source) \(banner.tone) [\(buttons)] expires=\(expiry) beforeLimit=\(banner.showsBeforeLimit)\(banner.showsBeforePause ? " beforePause" : "") | \(banner.text)")
    }
    if let badge = entry.badge {
      parts.append("badge \(badge.source) \(badge.text) | \(badge.help) | \(badge.accessibilityLabel)")
    }
    return "\(entry.name): " + (parts.isEmpty ? "none" : parts.joined(separator: " ; "))
  }

  static let golden = #"""
    rotation.off: banner rotation problem [] expires=- beforeLimit=false | Rotation is off for this session: The journal can't be read.
    rotation.offRestart: banner rotation problem [] expires=- beforeLimit=false | The handoff didn't finish — restart Corc to finish it.
    rotation.offNoHistory: none
    rotation.dependents: banner rotation warning [Rotate Anyway=rotateAnyway, Not Now=notNow] expires=- beforeLimit=false | 2 teammates and 1 sub-agent still run — rotating ends them.
    rotation.dependentsOne: banner rotation warning [Rotate Anyway=rotateAnyway, Not Now=notNow] expires=- beforeLimit=false | 1 scheduled task still runs — rotating ends it.
    rotation.dependentsFullAtLimit: banner rotation warning [Rotate Anyway=rotateAnyway, Not Now=notNow] expires=- beforeLimit=true | Context is full. 2 teammates and 1 sub-agent still run — rotating ends them.
    rotation.dependentsNearLimit: banner rotation warning [Rotate Anyway=rotateAnyway, Not Now=notNow] expires=- beforeLimit=true | 2 teammates and 1 sub-agent still run — rotating ends them.
    rotation.fullDraft: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | You have text typed in this session that isn't sent. Send it, then click Start Fresh Session.
    rotation.fullEnter: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? Send your next prompt, then click Start Fresh Session.
    rotation.fullFailed: banner rotation problem [Start Fresh Session=startFreshSession, Show Details=showDetails] expires=- beforeLimit=false | Context is full and the fresh session didn't start: no handoff in 10 min.
    rotation.fullPredecessorEnded: banner rotation problem [Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: this session ended during its handoff turn.
    rotation.fullAfterFullRollback: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.full: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.fullHandoff: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.fullNotice: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.fullHeld: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself. Rotation held.
    rotation.fullRotationOff: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.fullRetryHold: banner rotation warning [Try Again=tryAgain, Not Now=notNow, Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself. Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done.
    rotation.fullProcessesHold: banner rotation warning [Try Again=tryAgain, Not Now=notNow, Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself. Background processes keep starting during the handoff (npm), so rotation is paused. Click Try Again when they are done.
    rotation.notice: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Context 72% — a fresh session takes over at the next pause (not before +120s). Claude's /rename name and scheduled tasks don't carry over.
    rotation.noticeForced: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Context 72% — rotating at the next pause (not before +60s). Claude's /rename name and scheduled tasks don't carry over.
    rotation.askFirst: banner rotation info [Rotate Now=rotateNow] expires=- beforeLimit=false | Context 72% — a fresh session takes over when you click Rotate Now. Claude's /rename name and scheduled tasks don't carry over.
    rotation.askFirstForced: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Context 72% — a fresh session takes over when you click Rotate Now. Claude's /rename name and scheduled tasks don't carry over.
    rotation.askFirstBudget: banner rotation info [Rotate Now=rotateNow] expires=- beforeLimit=false | This session has run for a long time — a fresh session takes over when you click Rotate Now. Claude's /rename name and scheduled tasks don't carry over.
    rotation.youTyped: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You typed in this session — rotation stopped.
    rotation.youTypedRollback: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You typed in this session — rotation stopped.
    rotation.draft: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again.
    rotation.enter: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? So it keeps working. Send your next prompt, then click Try Again.
    rotation.draftAtLimit: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You have text typed in this session that isn't sent. Send it, then click Try Again.
    rotation.enterAtLimit: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? Send your next prompt, then click Try Again.
    rotation.retryHold.goal: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=false | Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done.
    rotation.retryHold.backgroundTasks: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=false | Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish.
    rotation.retryHold.keptWorking: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=false | This session kept working after its handoff. Rotation is paused — click Try Again when it is done.
    rotation.retryHold.processes: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=false | Background processes keep starting during the handoff (npm, node), so rotation is paused. Click Try Again when they are done.
    rotation.retryHold.dependents: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=false | New work keeps starting during the handoff (1 sub-agent), so rotation is paused. Click Try Again when it is done.
    rotation.retryHoldLimitBlocked: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=true | This account hit its usage limit. Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done.
    rotation.retryHoldUsageLimit: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=true | This account hit its usage limit. Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish.
    rotation.pausedAfterFailures: banner rotation problem [Try Again=tryAgain, Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: no handoff in 10 min. This session keeps working.
    rotation.pausedAfterFailuresNoFailure: banner rotation problem [Try Again=tryAgain, Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: Rotation failed twice in a row; it waits for Try Again.. This session keeps working.
    rotation.pausedAfterFailuresEnded: banner rotation problem [Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: this session ended during its handoff turn.
    rotation.held: badge rotation Rotation held | Rotation held. | Rotation held.
    rotation.largeHandoff: badge rotation Rotation held | The handoff is large; rotation is held. | Rotation held: The handoff is large; rotation is held.
    rotation.hourlyLimit: badge rotation Rotation held | This session tried to rotate too often in the last hour; rotation is held. | Rotation held: This session tried to rotate too often in the last hour; rotation is held.
    rotation.wait.rotationOff: banner rotation info [] expires=- beforeLimit=false | Rotation is off for this session.
    rotation.wait.notAtPrompt: banner rotation info [] expires=- beforeLimit=false | Rotating when the agent pauses (agent is working).
    rotation.wait.firstTurn: banner rotation info [] expires=- beforeLimit=false | This Codex session hasn't finished a turn since Corc started it.
    rotation.wait.sessionEnded: banner rotation info [] expires=- beforeLimit=false | This session has ended.
    rotation.wait.otherAutomation: banner rotation info [] expires=- beforeLimit=false | rotation in progress
    rotation.wait.backgroundProcesses: banner rotation info [] expires=- beforeLimit=false | Waiting for 1 background process.
    rotation.due.context: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Context 72% — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.tokens: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Context 72% — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.budget: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This session has run for a long time — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.compaction: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Claude compacted this session's context — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.usageNear: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This account is near its usage limit — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.usageLimit: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This account hit its usage limit — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.owner: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | You asked for a fresh session — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.contextFull: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Context is full — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.due.none: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Context 72% — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.context: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This session is nearly full — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.tokens: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This session passed its token cap — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.budget: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This session has run for a long time — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.compaction: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Claude compacted this session's context — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.usageNear: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This account is near its usage limit — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.usageLimit: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This account hit its usage limit — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.owner: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | You asked for a fresh session — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.contextFull: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Context is full — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.dueNoPercent.none: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | This session is nearly full — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.context: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Context 72% — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.tokens: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Context 72% — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.budget: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | This session has run for a long time — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.compaction: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Claude compacted this session's context — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.usageNear: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | This account is near its usage limit — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.usageLimit: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | This account hit its usage limit — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.owner: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | You asked for a fresh session — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.contextFull: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Context is full — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.forced.none: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Context 72% — rotating at the next pause. Claude's /rename name and scheduled tasks don't carry over.
    rotation.safePoint.npm: banner rotation info [Rotate Anyway=rotateAnyway, Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for 1 background process: npm. Rotate Anyway stops it.
    rotation.safePoint.two: banner rotation info [Rotate Anyway=rotateAnyway, Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for 2 background processes: npm, node. Rotate Anyway stops them.
    rotation.safePoint.lock: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for git to finish in this folder.
    rotation.safePoint.npmAndLock: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for 1 background process: npm. Git is busy in this folder.
    rotation.safePoint.cliHelper: banner rotation info [Rotate Anyway=rotateAnyway, Cancel=cancelRotation] expires=- beforeLimit=false | Your CLI is still running node. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.
    rotation.safePoint.cliHelpers: banner rotation info [Rotate Anyway=rotateAnyway, Cancel=cancelRotation] expires=- beforeLimit=false | Your CLI is still running npm, node. Corc rotates once they end. Rotate Anyway goes on now and ends them with this session.
    rotation.cliHelpersHold: banner rotation warning [Try Again=tryAgain, Not Now=notNow] expires=- beforeLimit=false | Your CLI kept running node past Corc's wait, so rotation is paused. Click Try Again when it ends.
    rotation.safePoint.firstTurn: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | This Codex session hasn't finished a turn since Corc started it.
    rotation.safePoint.full: banner rotation warning [Cancel=cancelRotation] expires=- beforeLimit=false | Context is full — starting a fresh session from a handoff Corc built from the transcript.
    rotation.safePoint.keptWorking: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | This session kept working after its handoff. Rotating when the agent pauses.
    rotation.safePoint.pause: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Rotating when the agent pauses.
    rotation.safePoint.idleHold: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | You typed or pressed a key in this session. Corc rotates once the box stands empty, so send or erase any text there.
    rotation.safePoint.plain: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Rotating when the agent pauses.
    rotation.running.requestingHandoff: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Writing a handoff…
    rotation.running.spinningUp: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Starting a fresh session…
    rotation.running.seeding: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Starting a fresh session…
    rotation.running.awaitingReady: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Starting a fresh session…
    rotation.running.paused: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Starting a fresh session…
    rotation.running.cutover: banner rotation info [] expires=- beforeLimit=false | Starting a fresh session…
    rotation.running.retiring: banner rotation info [] expires=- beforeLimit=false | Finishing the handoff…
    rotation.running.requestingHandoff.stopPhase: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for your CLI to finish node. Corc asks for a handoff after.
    rotation.running.requestingHandoff.beforeLaunch: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for your CLI to finish node before the fresh session starts.
    rotation.running.builtHandoff.beforeLaunch: banner rotation warning [Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for your CLI to finish npm, node before the fresh session starts.
    rotation.safePoint.stopPhase: banner rotation info [Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for your CLI to finish node. Corc asks for a handoff after.
    rotation.rotated: banner rotation info [] expires=+10s beforeLimit=false | Rotated. The fresh session confirmed the handoff.
    rotation.rotatedStopped: banner rotation info [Dismiss=dismiss] expires=- beforeLimit=false | Rotated at 90%. Corc stopped npm.
    rotation.rotatedHandoff: banner rotation info [Show Handoff=showHandoff] expires=+10s beforeLimit=false | Rotated. The fresh session confirmed the handoff.
    rotation.rotatedNotes: banner rotation info [] expires=+10s beforeLimit=false | Rotated. The fresh session confirmed the handoff. Bypass permissions stayed off. Its saved entry couldn't be written.
    rotation.movedToAccount: banner rotation info [] expires=+60s beforeLimit=false | Now on Codex · was claude·personal·opus 2 · reason: Claude 5-hour limit.
    rotation.rotatedContinueHeld: banner rotation warning [] expires=- beforeLimit=false | Rotated. The fresh session confirmed the handoff. Your CLI is still running node. Corc sends Continue once it ends.
    rotation.continueHeldAfterDone: banner rotation warning [] expires=- beforeLimit=false | Your CLI is still running node. Corc sends Continue once it ends.
    rotation.nominal: none
    rotation.goalCompacts: banner rotation info [] expires=- beforeLimit=false | Codex is working on a goal, so it compacts this session by itself instead of rotating.
    rotation.codexCompaction: banner rotation info [Rotate Now=rotateNow, Not Now=notNow] expires=- beforeLimit=false | Codex compacted this session's context — a fresh session takes over at the next pause. Codex's thread name and any paused goal don't carry over.
    rotation.codexContext: banner rotation warning [Rotate Now=rotateNow] expires=- beforeLimit=false | Context 72% — rotating at the next pause. Codex's thread name and any paused goal don't carry over.
    rotation.codexPlanMode: banner rotation warning [] expires=- beforeLimit=false | Rotated. The fresh session confirmed the handoff. Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do.
    rotation.codexPlanModeAfterRollback: banner rotation warning [] expires=- beforeLimit=false | Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do.
    rotation.codexPlanModeNoWorkLeft: banner rotation warning [] expires=- beforeLimit=false | Rotated. The fresh session confirmed the handoff. Plan mode didn't carry over. Set it again with /plan, or tell this session what to do.
    rotation.waitingForOwner: banner rotation warning [] expires=- beforeLimit=false | Rotated. The fresh session confirmed the handoff. This session is waiting for you, so Corc didn't start the work. Tell it what to do.
    rotation.waitingForOwnerAfterRollback: banner rotation warning [] expires=- beforeLimit=false | This session is waiting for you, so Corc didn't start the work. Tell it what to do.
    rotation.nominalFull: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBack.youTyped: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You typed in this session — rotation stopped.
    rotation.rolledBack.draft: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again.
    rotation.rolledBack.enter: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? So it keeps working. Send your next prompt, then click Try Again.
    rotation.rolledBack.cancelled: badge rotation Rotation held | Rotation held. | Rotation held.
    rotation.rolledBack.heldAtWrite: none
    rotation.rolledBack.ownTurn: none
    rotation.rolledBack.backgroundTaskTurn: none
    rotation.rolledBack.keptWorking: none
    rotation.rolledBack.turnStillRunning: none
    rotation.rolledBack.dependentsStarted: none
    rotation.rolledBack.contextFull: banner rotation warning [Start Fresh Session=startFreshSession] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBack.noHandoff: banner rotation problem [Try Again=tryAgain, Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: no handoff in 10 min. This session keeps working.
    rotation.rolledBack.predecessorEnded: banner rotation problem [Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: this session ended during its handoff turn.
    rotation.rolledBack.didNotStart: banner rotation problem [Try Again=tryAgain, Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: the fresh session didn't start (exit 1). This session keeps working.
    rotation.rolledBack.typingTurnedOff: banner rotation info [] expires=- beforeLimit=false beforePause | Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped.
    rotation.rolledBack.typingTurnedOffRequestInBox: banner rotation info [] expires=- beforeLimit=false beforePause | Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped. The handoff request is still in the box: erase it if you don't want it.
    rotation.rolledBack.processesUnreadable: banner rotation problem [Try Again=tryAgain, Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: Corc couldn't read this session's processes in time. This session keeps working.
    rotation.rolledBack.usageLimit: banner rotation problem [Try Again=tryAgain, Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: a usage limit hit. This session keeps working.
    rotation.rolledBackFull.youTyped: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You typed in this session — rotation stopped.
    rotation.rolledBackFull.draft: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | You have text typed in this session that isn't sent. Send it, then click Start Fresh Session.
    rotation.rolledBackFull.enter: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? Send your next prompt, then click Start Fresh Session.
    rotation.rolledBackFull.cancelled: badge rotation Rotation held | Rotation held. | Rotation held.
    rotation.rolledBackFull.heldAtWrite: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBackFull.ownTurn: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBackFull.backgroundTaskTurn: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBackFull.keptWorking: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBackFull.turnStillRunning: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBackFull.dependentsStarted: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBackFull.contextFull: banner rotation warning [Start Fresh Session=startFreshSession, Show Handoff=showHandoff] expires=- beforeLimit=false | Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.
    rotation.rolledBackFull.noHandoff: banner rotation problem [Start Fresh Session=startFreshSession, Show Details=showDetails] expires=- beforeLimit=false | Context is full and the fresh session didn't start: no handoff in 10 min.
    rotation.rolledBackFull.predecessorEnded: banner rotation problem [Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: this session ended during its handoff turn.
    rotation.rolledBackFull.didNotStart: banner rotation problem [Start Fresh Session=startFreshSession, Show Details=showDetails] expires=- beforeLimit=false | Context is full and the fresh session didn't start: the fresh session didn't start (exit 1).
    rotation.rolledBackFull.typingTurnedOff: banner rotation info [] expires=- beforeLimit=false beforePause | Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped.
    rotation.rolledBackFull.typingTurnedOffRequestInBox: banner rotation info [] expires=- beforeLimit=false beforePause | Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped. The handoff request is still in the box: erase it if you don't want it.
    rotation.rolledBackFull.processesUnreadable: banner rotation problem [Start Fresh Session=startFreshSession, Show Details=showDetails] expires=- beforeLimit=false | Context is full and the fresh session didn't start: Corc couldn't read this session's processes in time.
    rotation.rolledBackFull.usageLimit: banner rotation problem [Start Fresh Session=startFreshSession, Show Details=showDetails] expires=- beforeLimit=false | Context is full and the fresh session didn't start: a usage limit hit.
    rotation.rolledBackAtLimit.draft: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You have text typed in this session that isn't sent. Send it, then click Try Again.
    rotation.rolledBackAtLimit.enter: banner rotation warning [Try Again=tryAgain] expires=- beforeLimit=false | You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? Send your next prompt, then click Try Again.
    rotation.nominalAfterFailure: banner rotation problem [Try Again=tryAgain, Show Details=showDetails] expires=- beforeLimit=false | Rotation didn't finish: the agent's reply had no handoff. This session keeps working.
    lock.untilRestart: banner inputLock problem [] expires=- beforeLimit=false | Input stays locked: the handoff didn't finish. Restart Corc to finish it — your keys go nowhere until then.
    lock.notLocked: none
    lock.noHistory: none
    lock.atTheSwitch: banner inputLock info [Cancel=cancelRotation] expires=- beforeLimit=false | Waiting for your CLI to finish git before the switch. Your keys go nowhere until it finishes.
    lock.paused: banner inputLock info [] expires=- beforeLimit=false | Input is locked while this session hands off to a fresh one. Your keys go nowhere until it finishes.
    limit.handingOff: banner limit warning [] expires=- beforeLimit=false | Claude 5-hour limit reached — handing off to Codex (gpt-6-sol).
    limit.shouldContinue: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Claude 5-hour limit reached. Claude should continue on its own at 9:00 AM.
    limit.shouldContinueWork: banner limit warning [Do Nothing=dismiss] expires=- beforeLimit=false | Claude Work 5-hour limit reached. Claude Work should continue on its own at 9:00 AM.
    limit.limitScreen: banner limit problem [Show Pane=showPane] expires=- beforeLimit=false | Claude is waiting at its limit screen — choose in the pane.
    limit.didNotContinue: banner limit problem [Show Pane=showPane, Do Nothing=dismiss] expires=- beforeLimit=false | Claude didn't continue on its own — check the pane and choose there.
    limit.resumes: banner limit warning [Turn On Usage=turnOnUsage, Do Nothing=dismiss] expires=- beforeLimit=false | Codex 5-hour limit reached. Resumes at 9:00 AM.
    limit.resetsWeekly: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. Resets Mon Jan 18, 8:00 AM.
    limit.resetsOpus: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Claude Opus limit reached. Resets at 9:00 AM.
    limit.resetUnknown: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Claude usage limit reached. Resets: unknown.
    limit.bannerNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Claude 5-hour limit reached. Resets at 9:00 AM. Automatic handoff isn't running, so this session waits.
    limit.typingNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex 5-hour limit reached. Resumes at 9:00 AM. Typing “continue”…
    limit.typedFailedNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex 5-hour limit reached. Resumes at 9:00 AM. Corc did not type “continue”. The pane is busy. Continue in the pane.
    limit.typedReturnWithheldNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex 5-hour limit reached. Resumes at 9:00 AM. Corc stopped before sending Return for “continue”. The paste stopped. Check the input box for text Corc may have left there.
    limit.typedReturnUnconfirmedNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex 5-hour limit reached. Resumes at 9:00 AM. Corc couldn't confirm whether “continue” started a turn. The turn did not appear. Check the pane and its input box before trying again.
    limit.resetPassed: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM.
    limit.screenNotCapturedNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Corc can't recognize this session's screen yet, so it isn't typing. It keeps checking.
    limit.continueGaveUpNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Corc stopped waiting to type “continue”. Continue by hand.
    limit.goalTypingNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Typing “/goal resume”…
    limit.goalWaitingNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Corc types “/goal resume” once this session can take it: the pane is busy
    limit.goalFailedNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Corc did not type “/goal resume”. The pane is busy. Type “/goal resume” in the pane.
    limit.goalReturnWithheldNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Corc stopped before sending Return for “/goal resume”. The paste stopped. Check the input box for text Corc may have left there.
    limit.goalReturnUnconfirmedNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Corc couldn't confirm whether “/goal resume” started a turn. The turn did not appear. Check the pane and its input box before trying again.
    limit.goalGaveUpNote: banner limit warning [Hand Off to Codex Now=handOffNow, Do Nothing=dismiss] expires=- beforeLimit=false | Codex weekly limit reached. It was due to reset Mon Jan 18, 8:00 AM. Corc stopped waiting to type “/goal resume”. Type it by hand.
    limit.lastTurnFailed: banner limit warning [] expires=- beforeLimit=false | The last turn ended with an error — type in the pane to retry.
    limit.continuedOnItsOwn: banner limit info [] expires=- beforeLimit=false | Claude continued on its own at 8:00 AM.
    limit.continued: banner limit info [] expires=- beforeLimit=false | Codex Work continued at 8:00 AM.
    nearLimit.fiveHour: banner limit warning [Hand Off to Codex Now=handOffNow, Not Now=dismiss] expires=- beforeLimit=false | Claude Personal is near its 5-hour limit.
    nearLimit.weekly: banner limit warning [Hand Off to Codex Now=handOffNow, Not Now=dismiss] expires=- beforeLimit=false | Claude Work is near its weekly limit.
    paused.contractChanged: banner pausedVersion warning [] expires=- beforeLimit=false | Automation paused: Claude 2.1.311 changed in a way Corc can't read. Claude's Stop hook data has no prompt_id.
    paused.contractChangedNoVersion: banner pausedVersion warning [] expires=- beforeLimit=false | Automation paused: Claude changed in a way Corc can't read.
    paused.versionUnknown: banner pausedVersion warning [] expires=- beforeLimit=false | Automation paused: Corc can't tell which Claude version runs here.
    paused.providerWritesOff: banner pausedVersion warning [] expires=- beforeLimit=false | Type into Codex sessions is off in Settings ▸ Automation.
    paused.hooksOff: banner pausedVersion warning [] expires=- beforeLimit=false | Claude's hooks are off in your settings, so automation is off here.
    paused.hooksOffAndChanged: banner pausedVersion warning [] expires=- beforeLimit=false | Claude's hooks are off in your settings, so automation is off here. Automation paused: Claude 2.1.311 changed in a way Corc can't read. Claude's Stop hook data has no prompt_id.
    paused.relaunch: banner pausedVersion info [] expires=- beforeLimit=false | Corc can type into this version now. Relaunch this session to use it.
    paused.relaunchWithHooksOff: banner pausedVersion warning [] expires=- beforeLimit=false | Claude's hooks are off in your settings, so automation is off here.
    paused.nothing: none
    """#
}
