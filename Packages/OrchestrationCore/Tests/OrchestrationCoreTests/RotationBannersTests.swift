import enum AgentSignalsCore.CodexSubAgentDoubt
import struct AgentSignalsCore.SessionDependents
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// Core-three F3 #3, §4: each rotation state's banner, its buttons, and the "Rotation held" badge, in
/// §4's words.
final class RotationBannersTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private let time: (Date) -> String = { _ in "3:12 PM" }

  func testPendingShowsThePercentTheNoticeAndRotateNowNotNow() throws {
    let status = RotationStatus(phase: .pending, reason: .context, wait: .notice(until: Self.t0))

    let banner = try XCTUnwrap(display(status, percent: 72).banner)

    XCTAssertEqual(
      banner.text,
      "Context 72% — a fresh session takes over at the next pause (not before 3:12 PM). Claude's /rename name and scheduled tasks don't carry over.")
    XCTAssertEqual(banner.buttons.map(\.action), [.rotateNow, .notNow])
  }

  func testForcedShowsRotatingAtTheNextPauseWithRotateNowOnly() throws {
    let status = RotationStatus(phase: .pending, reason: .context, isForced: true, wait: .notice(until: Self.t0))

    let banner = try XCTUnwrap(display(status, percent: 91).banner)

    XCTAssertEqual(
      banner.text,
      "Context 91% — rotating at the next pause (not before 3:12 PM). Claude's /rename name and scheduled tasks don't carry over.")
    XCTAssertEqual(banner.buttons.map(\.action), [.rotateNow])
  }

  /// ⟲ Held (Not Now): the chip only, "Rotation held"; no banner.
  func testHeldIsTheBadgeOnly() throws {
    let status = RotationStatus(phase: .pending, reason: .context, wait: .heldByOwner)

    let shown = display(status, percent: 72)

    XCTAssertNil(shown.banner)
    XCTAssertEqual(shown.badge?.text, "Rotation held")
    XCTAssertEqual(shown.badge?.source, .rotation)
  }

  func testALargeHandoffAndTheHourlyCapHoldWithTheirReason() {
    for wait in [RotationWait.largeHandoff, .hourlyLimit] {
      let shown = display(RotationStatus(phase: .pending, reason: .context, wait: wait), percent: 75)
      XCTAssertNil(shown.banner)
      XCTAssertEqual(shown.badge?.help, wait.description)
    }
  }

  func testWaitingForASafePointAndForBackgroundProcesses() throws {
    let pause = try XCTUnwrap(
      display(RotationStatus(phase: .awaitingSafePoint, reason: .owner, wait: .notAtPrompt("agent is working"))).banner)
    let one = try XCTUnwrap(
      display(
        RotationStatus(
          phase: .awaitingSafePoint, reason: .context,
          wait: .backgroundProcesses([ProtectedOperation(kind: .process, name: "npm", pid: 7)]))
      ).banner)
    let lock = try XCTUnwrap(
      display(
        RotationStatus(
          phase: .awaitingSafePoint, reason: .context,
          wait: .backgroundProcesses([ProtectedOperation(kind: .gitIndexLock, name: "/private/tmp/x/.git/index.lock")]))
      ).banner)

    XCTAssertEqual(pause.text, "Rotating when the agent pauses.")
    XCTAssertEqual(pause.buttons.map(\.action), [.cancelRotation])
    XCTAssertEqual(one.text, "Waiting for 1 background process: npm. Rotate Anyway stops it.")
    XCTAssertEqual(one.buttons.map(\.action), [.rotateAnyway, .cancelRotation])
    XCTAssertEqual(lock.text, "Waiting for git to finish in this folder.")
    XCTAssertEqual(lock.buttons.map(\.action), [.cancelRotation], "Rotate Anyway never stops git")
  }

  /// ⟲ Mutant "the banner names the shell" (headed-89 U6): `sleep 900` that Claude's Bash tool runs under zsh is one job. The banner counts and names it alone, and so does what Corc's Ask reads
  /// (the banner's numbers). A shell that runs two shows beside them.
  func testABashToolJobShowsAsOneProcess() throws {
    let shell = ProtectedOperation(kind: .process, name: "zsh", pid: 92_734, parent: 92_000)
    let sleep = ProtectedOperation(kind: .process, name: "sleep", pid: 92_741, parent: 92_734)
    let status = RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([shell, sleep]))
    let banner = try XCTUnwrap(display(status).banner)
    XCTAssertEqual(banner.text, "Waiting for 1 background process: sleep. Rotate Anyway stops it.")
    XCTAssertEqual(banner.buttons.map(\.action), [.rotateAnyway, .cancelRotation])
    XCTAssertEqual(PaneAutomationBannerNumbers(operations: [shell, sleep]).operations.map(\.name), ["sleep"])

    let node = ProtectedOperation(kind: .process, name: "node", pid: 92_742, parent: 92_734)
    XCTAssertEqual(
      RotationBanners.backgroundText([shell, sleep, node]), "Waiting for 3 background processes: zsh, sleep, node. Rotate Anyway stops them.")
  }

  /// ⟲ lane-mark17 item 1 (headed-mark8 R5), mutant "the button reads the raw set": the agent's own `git cat-file` runs under its Bash shell. The banner shows git alone, so it offers
  /// no Rotate Anyway, though the shell alone is no git.
  func testABashJobRunningGitAloneOffersNoRotateAnyway() throws {
    let shell = ProtectedOperation(kind: .process, name: "zsh", pid: 92_800, parent: 92_000, startMicroseconds: 5)
    let git = ProtectedOperation(kind: .process, name: "git", pid: 92_801, parent: 92_800, startMicroseconds: 6)
    let held = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([shell, git]))).banner)
    XCTAssertEqual(held.text, "Waiting for git to finish.")
    XCTAssertEqual(held.buttons.map(\.action), [.cancelRotation])
  }

  /// ⟲ lane-mark14 L1 (headed-mark5 R5/R8b; review-mark4 F9), mutants "git is offered to Rotate Anyway" and "the words say Rotate Anyway stops git": a hold whose only blocker is
  /// git, the agent's or the CLI's own, says so in git's words and offers no Rotate Anyway, so no floating ask offers to stop it either. With other blockers, they are named alongside
  /// git, and the click waits for git. The CLI's own hold says what the click does now: it goes on, and the hook ends with this session.
  func testGitHoldsInGitsWordsAndIsNeverOfferedToRotateAnyway() throws {
    let git = ProtectedOperation(kind: .process, name: "git", pid: 92_750, parent: 92_000, startMicroseconds: 5)
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 92_751, parent: 92_000, cliOwn: .hook, startMicroseconds: 6)
    let sleep = ProtectedOperation(kind: .process, name: "sleep", pid: 92_752, parent: 92_000, startMicroseconds: 7)

    let gitOnly = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([git]))).banner)
    XCTAssertEqual(gitOnly.text, "Waiting for git to finish.")
    XCTAssertEqual(gitOnly.buttons.map(\.action), [.cancelRotation])
    let mixed = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([sleep, git]))).banner)
    XCTAssertEqual(mixed.text, "Waiting for 1 background process: sleep. Git is busy too. Rotate Anyway stops it once git ends.")
    XCTAssertEqual(mixed.buttons.map(\.action), [.rotateAnyway, .cancelRotation])

    let ownGit = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .cliHelpersRunning([git]))).banner)
    XCTAssertEqual(ownGit.text, "Your CLI is still running git. Corc rotates once it ends.")
    XCTAssertEqual(ownGit.buttons.map(\.action), [.cancelRotation])
    let hookAndGit = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .cliHelpersRunning([hook, git]))).banner)
    XCTAssertEqual(
      hookAndGit.text, "Your CLI is still running Python, git. Corc rotates once they end. Rotate Anyway goes on once git ends and ends Python with this session.")
    XCTAssertEqual(hookAndGit.buttons.map(\.action), [.rotateAnyway, .cancelRotation])
    let hookOnly = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .cliHelpersRunning([hook]))).banner)
    XCTAssertEqual(hookOnly.text, "Your CLI is still running Python. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.")
  }

  /// ⟲ lane-mark13 item 4 (review-mark4 F4), mutant "the banner carries no click": each banner with Rotate Anyway carries what that click answers: the process banner its
  /// processes, the hook's hold its hooks, by identity, and the sub-agents banner its kind. The App's click sends it, so the coordinator passes or ends only those. A banner with no
  /// such button carries none, and so does one whose Rotate Anyway was taken off.
  func testEachRotateAnywayCarriesWhatItsBannerNamed() throws {
    let shell = ProtectedOperation(kind: .process, name: "zsh", pid: 92_734, parent: 92_000, startMicroseconds: 1)
    let sleep = ProtectedOperation(kind: .process, name: "sleep", pid: 92_741, parent: 92_734, startMicroseconds: 2)
    let hook = ProtectedOperation(kind: .process, name: "Python", pid: 93_101, parent: 92_000, cliOwn: .hook, startMicroseconds: 3)
    let processes = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([shell, sleep]))).banner)
    XCTAssertEqual(processes.rotateAnywayClick, .backgroundProcesses([shell.identity, sleep.identity]))
    let hold = try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .cliHelpersRunning([hook]))).banner)
    XCTAssertEqual(hold.rotateAnywayClick, .cliHelpers([hook.identity]))
    let agents = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, wait: .subAgentsRunning(SessionDependents(subAgents: 1)))).banner)
    XCTAssertEqual(agents.rotateAnywayClick, .subAgents)
    let lock = ProtectedOperation(kind: .gitIndexLock, name: "/private/tmp/x/.git/index.lock")
    XCTAssertNil(try XCTUnwrap(display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .backgroundProcesses([lock]))).banner).rotateAnywayClick)
    XCTAssertNil(try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, wait: .notice(until: Self.t0))).banner).rotateAnywayClick)
    XCTAssertNil(hold.withoutButton(.rotateAnyway).rotateAnywayClick)
  }

  func testTheRunningPhases() throws {
    XCTAssertEqual(try text(.requestingHandoff), "Writing a handoff…")
    for phase in [RotationPhase.spinningUp, .seeding, .awaitingReady, .paused, .cutover] {
      XCTAssertEqual(try text(phase), "Starting a fresh session…", "\(phase)")
    }
    XCTAssertEqual(try text(.retiring), "Finishing the handoff…")
    XCTAssertEqual(try XCTUnwrap(display(RotationStatus(phase: .retiring)).banner).buttons, [])
    XCTAssertEqual(try XCTUnwrap(display(RotationStatus(phase: .requestingHandoff, handoffDisplay: .preparingRequest)).banner).text,
      "Preparing to ask for a handoff…")
    XCTAssertEqual(try XCTUnwrap(display(RotationStatus(phase: .requestingHandoff, handoffDisplay: .readyToLaunch)).banner).text,
      "Handoff received. Preparing the fresh session…")
    XCTAssertEqual(try XCTUnwrap(display(RotationStatus(phase: .awaitingReady)).banner).buttons.map(\.action), [.cancelRotation])
    // The cutover's looks run in `paused` (review-f3a delta MF-2): Cancel shows through every wait.
    XCTAssertEqual(try XCTUnwrap(display(RotationStatus(phase: .paused)).banner).buttons.map(\.action), [.cancelRotation])
    XCTAssertEqual(try XCTUnwrap(display(RotationStatus(phase: .cutover)).banner).buttons, [], "no Cancel past the flip")
  }

  /// ⟲ Done shows 10 s, with Show Handoff, and says what the adopt still has to say.
  func testDoneShowsTenSecondsWithShowHandoff() throws {
    let status = RotationStatus(phase: .rotated, adoptWarning: "The saved session couldn't be updated.")

    let banner = try XCTUnwrap(
      RotationBanners.display(
        status, facts: RotationBannerFacts(percent: 3, mode: .automatic, rotatedAt: Self.t0, hasHandoff: true),
        time: time
      ).banner)

    XCTAssertEqual(banner.text, "Rotated. The fresh session confirmed the handoff. The saved session couldn't be updated.")
    XCTAssertEqual(banner.buttons.map(\.action), [.showHandoff])
    XCTAssertEqual(banner.expiresAt, Self.t0.addingTimeInterval(10))
  }

  /// ⟲ A9: "You typed in this session — rotation stopped." with Try Again.
  func testStoppedByYourInputOffersTryAgain() throws {
    for status in [
      RotationStatus(phase: .rolledBack, lastRollback: .youTyped),
      RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput, lastRollback: .youTyped),
    ] {
      let banner = try XCTUnwrap(display(status, percent: 80).banner)
      XCTAssertEqual(banner.text, "You typed in this session — rotation stopped.")
      XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain])
    }
  }

  /// ⟲ review-cx3 delta S-b: a Codex goal that rolled back two runs in a row holds every rotation with
  /// words Chase sees, Try Again and Not Now — and notifies nobody (no failure).
  func testTheGoalHoldOffersTryAgainAndNotNow() throws {
    let status = RotationStatus(phase: .pending, reason: .owner, wait: .goalKeepsWorking)
    let banner = try XCTUnwrap(display(status, percent: 40).banner)
    XCTAssertEqual(banner.text, "Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done.")
    XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain, .notNow])
    XCTAssertNil(RotationNotices.failed(.turnStartedOnItsOwn, agentName: "Codex 1"))
  }

  /// ⟲ review-cl1b: turns Claude started on its own — for background tasks, or scheduled ones (review-cl3b
  /// SHOULD-2) — that rolled back two runs in a row hold every rotation the same way, in their own words — and
  /// notify nobody (no failure).
  func testTheBackgroundTaskHoldOffersTryAgainAndNotNow() throws {
    let status = RotationStatus(phase: .pending, reason: .owner, wait: .backgroundTasksKeepWorking)
    let banner = try XCTUnwrap(display(status, percent: 40).banner)
    XCTAssertEqual(
      banner.text,
      "Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish.")
    XCTAssertEqual(banner.tone, .warning)
    XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain, .notNow])
    XCTAssertNil(RotationNotices.failed(.backgroundTaskTurn, agentName: "Claude 1"))
  }

  /// ⟲ Chase's Q121 (2026-10-12): a session that kept working after its handoff says so in its own words — at the
  /// safe point it goes back to, with Cancel, and on the hold after two in a row, with Try Again and Not Now. Never a
  /// failure: no "Rotation didn't finish", no notification, no badge; once no rotation is due, nothing shows.
  func testASessionThatKeptWorkingAfterItsHandoffSaysSo() throws {
    let waiting = display(
      RotationStatus(
        phase: .awaitingSafePoint, reason: .context,
        wait: .notAtPrompt(RotationRollback.keptWorkingAfterHandoff.description), lastRollback: .keptWorkingAfterHandoff))
    XCTAssertEqual(waiting.banner?.text, "This session kept working after its handoff. Rotating when the agent pauses.")
    XCTAssertEqual(waiting.banner?.buttons.map(\.action), [.cancelRotation])
    XCTAssertNil(waiting.badge)
    let held = try XCTUnwrap(
      display(
        RotationStatus(phase: .pending, reason: .context, wait: .keptWorkingAfterHandoff, lastRollback: .keptWorkingAfterHandoff),
        percent: 40
      ).banner)
    XCTAssertEqual(held.text, "This session kept working after its handoff. Rotation is paused — click Try Again when it is done.")
    XCTAssertEqual(held.buttons.map(\.action), [.tryAgain, .notNow])
    XCTAssertEqual(display(RotationStatus(phase: .rolledBack, lastRollback: .keptWorkingAfterHandoff)), .none)
    let full = display(RotationStatus(phase: .rolledBack, isContextFull: true, lastRollback: .keptWorkingAfterHandoff))
    XCTAssertEqual(full, display(RotationStatus(phase: .rolledBack, isContextFull: true)))
    XCTAssertNil(RotationNotices.failed(.keptWorkingAfterHandoff, agentName: "Claude 1"))
    let other = display(RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .notAtPrompt("x")))
    XCTAssertEqual(other.banner?.text, "Rotating when the agent pauses.", "only its own rollback says so")
  }

  /// ⟲ review-rq SHOULD-1: the pause after failures never names a rollback that is no failure.
  func testThePauseAfterFailuresNamesOnlyAFailure() throws {
    let kept = try XCTUnwrap(
      display(RotationStatus(phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .keptWorkingAfterHandoff)).banner)
    XCTAssertFalse(kept.text.contains("kept working"), kept.text)
    let failed = try XCTUnwrap(
      display(RotationStatus(phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .noHandoff)).banner)
    XCTAssertEqual(failed.text, "Rotation didn't finish: no handoff in 10 min. This session keeps working.")
  }

  /// ⟲ Q119 (2026-10-15): the Done banner says what the fresh session did not keep.
  func testTheDoneBannerSaysWhatDidNotCarryOver() throws {
    let note = "Bypass permissions didn't carry over to the other account: the fresh session started in your default permission mode."
    let done = try XCTUnwrap(display(RotationStatus(phase: .rotated, launchNote: note)).banner)
    XCTAssertEqual(done.text, "Rotated. The fresh session confirmed the handoff. \(note)")
  }

  /// ⟲ Chase, 2026-11-05: the owner hears what the 90 % mark stopped, in one line in place of the Done banner's own, so the banner is no taller. What else it has to say follows, as ever.
  func testTheDoneBannerSaysWhatTheMarkStopped() throws {
    let line = "Rotated at 90%. Corc stopped npm."
    let done = try XCTUnwrap(display(RotationStatus(phase: .rotated, reason: .context, stoppedNote: line)).banner)
    XCTAssertEqual(done.text, line)
    XCTAssertEqual(done.tone, .info)
    let note = "This session is waiting for you, so Corc didn't start the work. Tell it what to do."
    let waiting = try XCTUnwrap(
      display(RotationStatus(phase: .rotated, reason: .context, launchNote: note, isWaitingForOwner: true, stoppedNote: line)).banner)
    XCTAssertEqual(waiting.text, "\(line) \(note)")
    XCTAssertNil(waiting.expiresAt)
    let plain = try XCTUnwrap(display(RotationStatus(phase: .rotated, reason: .context)).banner)
    XCTAssertEqual(plain.text, "Rotated. The fresh session confirmed the handoff.")
  }

  /// ⟲ Mutants "the note goes at 10 s", "no way to put it away", "every Done stays" (Chase, 2026-11-05: a note in the morning). A Done banner that says what the mark stopped, or that Corc went on
  /// after 30 quiet minutes, has no time limit and a plain Dismiss in Show Handoff's place, so it is never taller than a Done (corc's K). A plain Done still goes at 10 s with Show Handoff and no
  /// Dismiss, and so does one whose note is only what the fresh session didn't keep. A wait for the owner keeps its own rule, and it gets Dismiss for the note.
  func testADoneBannerWithANoteStaysUntilDismissed() throws {
    let rotatedAt = Self.t0
    func done(_ status: RotationStatus, hasHandoff: Bool = true, identity: String? = nil) throws -> PaneAutomationBanner {
      let facts = RotationBannerFacts(percent: nil, mode: .automatic, rotatedAt: rotatedAt, hasHandoff: hasHandoff, identity: identity)
      return try XCTUnwrap(RotationBanners.display(status, facts: facts, time: time).banner)
    }
    let line = "Rotated at 90%. Corc stopped npm."
    for status in [
      RotationStatus(phase: .rotated, reason: .context, stoppedNote: line),
      RotationStatus(phase: .rotated, reason: .context, launchNote: CodexSubAgentDoubt.wentOn),
      RotationStatus(phase: .rotated, reason: .context, launchNote: "Kept nothing. \(CodexSubAgentDoubt.wentOn)"),
    ] {
      let kept = try done(status)
      XCTAssertNil(kept.expiresAt, kept.text)
      XCTAssertEqual(kept.buttons.map(\.title), ["Dismiss"], kept.text)
      XCTAssertEqual(kept.buttons.map(\.action), [.dismiss], kept.text)
      XCTAssertEqual(try done(status, hasHandoff: false).buttons.map(\.action), [.dismiss], kept.text)
      XCTAssertNil(try done(status, identity: "Now on Codex.").expiresAt, "a move's banner keeps the note too")
    }
    for status in [RotationStatus(phase: .rotated, reason: .context), RotationStatus(phase: .rotated, reason: .context, launchNote: "Bypass permissions stayed off.")] {
      let plain = try done(status)
      XCTAssertEqual(plain.expiresAt, rotatedAt.addingTimeInterval(RotationBanners.doneShows), plain.text)
      XCTAssertEqual(plain.buttons.map(\.action), [.showHandoff], plain.text)
    }
    let waiting = try done(RotationStatus(phase: .rotated, reason: .context, launchNote: "Waits.", isWaitingForOwner: true, stoppedNote: line))
    XCTAssertNil(waiting.expiresAt)
    XCTAssertEqual(waiting.buttons.map(\.action), [.dismiss])
    let waitingPlain = try done(RotationStatus(phase: .rotated, reason: .context, launchNote: "Waits.", isWaitingForOwner: true))
    XCTAssertEqual(waitingPlain.buttons.map(\.action), [.showHandoff], "no note, no Dismiss")
  }

  /// ⟲ Mutant "the move's identity hides it" (review-holds finding 4): a usage move past the mark stops a process too. Its identity leads, and what the mark stopped follows, kept with Dismiss.
  func testAMovesBannerSaysWhatTheMarkStopped() throws {
    let line = "Rotated at 90%. Corc stopped npm."
    let facts = RotationBannerFacts(percent: nil, mode: .automatic, rotatedAt: Self.t0, hasHandoff: true, identity: "Now on Codex.")
    let moved = try XCTUnwrap(
      RotationBanners.display(RotationStatus(phase: .rotated, reason: .usageLimit, stoppedNote: line), facts: facts, time: time).banner)
    XCTAssertEqual(moved.text, "Now on Codex. \(line)")
    XCTAssertEqual(moved.buttons.map(\.action), [.dismiss])
    XCTAssertNil(moved.expiresAt)
    let plain = try XCTUnwrap(RotationBanners.display(RotationStatus(phase: .rotated, reason: .usageLimit), facts: facts, time: time).banner)
    XCTAssertEqual(plain.text, "Now on Codex.")
  }

  /// After Dismiss, a wait for the owner shows its own words, with no note and no Dismiss; anything else shows nothing.
  func testAfterDismissOnlyAWaitStays() throws {
    let note = "This session is waiting for you, so Corc didn't start the work. Tell it what to do."
    let wait = try XCTUnwrap(display(RotationStatus(phase: .nominal, launchNote: note, isWaitingForOwner: true)).banner)
    XCTAssertEqual(wait.text, note)
    XCTAssertFalse(wait.buttons.contains { $0.action == .dismiss })
    XCTAssertNil(display(RotationStatus(phase: .nominal)).banner)
  }

  /// ⟲ lane-proc R1: work that started during the handoff and rolled back two runs in a row holds every
  /// rotation the same way — background processes by name, or teammates, sub-agents and scheduled tasks — with
  /// Try Again and Not Now, never Rotate Anyway, and notifies nobody (no failure).
  func testTheStartedDuringHandoffHoldsOfferTryAgainAndNotNow() throws {
    let processes = [ProtectedOperation(kind: .process, name: "npm", pid: 7), ProtectedOperation(kind: .process, name: "node", pid: 8)]
    let dependents = SessionDependents(teammates: 1, subAgents: 2)
    let cases: [(wait: RotationWait, text: String)] = [
      (
        .processesKeepStarting(processes),
        "Background processes keep starting during the handoff (npm, node), so rotation is paused. Click Try Again when they are done."
      ),
      (
        .dependentsKeepStarting(dependents),
        "New work keeps starting during the handoff (\(dependents.listText)), so rotation is paused. Click Try Again when it is done."
      ),
    ]
    for held in cases {
      let banner = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .owner, wait: held.wait), percent: 40).banner)
      XCTAssertEqual(banner.text, held.text)
      XCTAssertEqual(banner.tone, .warning)
      XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain, .notNow])
    }
    XCTAssertNil(RotationNotices.failed(.backgroundProcessesStarted(processes), agentName: "Claude 1"))
    XCTAssertNil(RotationNotices.failed(.dependentsStarted(dependents), agentName: "Claude 1"))
  }

  /// ⟲ review-proc MUST-1 and b6's ruling of 10-11: every retry hold holds a session that can't run a turn — a
  /// Codex goal, turns Claude starts on its own, processes or other work that keeps starting during the handoff.
  /// A full session says so first and keeps all three ways out: Try Again and Not Now beside Start Fresh Session.
  /// A session at its usage limit says so first too, and its banner shows before the limit's own, which has no
  /// Try Again.
  func testEveryRetryHoldInABlockedSessionSaysWhyAndKeepsEveryWayOut() throws {
    let processes = [ProtectedOperation(kind: .process, name: "npm", pid: 7)]
    let holds: [(wait: RotationWait, sentence: String)] = [
      (.goalKeepsWorking, "Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done."),
      (
        .backgroundTasksKeepWorking,
        "Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish."
      ),
      (.keptWorkingAfterHandoff, "This session kept working after its handoff. Rotation is paused — click Try Again when it is done."),
      (
        .processesKeepStarting(processes),
        "Background processes keep starting during the handoff (npm), so rotation is paused. Click Try Again when they are done."
      ),
      (
        .dependentsKeepStarting(SessionDependents(subAgents: 1)),
        "New work keeps starting during the handoff (1 sub-agent), so rotation is paused. Click Try Again when it is done."
      ),
    ]
    let fullAsk = "Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself."
    for hold in holds {
      for mode in [RotationMode.automatic, .askFirst] {
        for reason in [RotationReason.contextFull, .owner] {
          let full = RotationStatus(phase: .pending, reason: reason, isForced: true, wait: hold.wait, isContextFull: true)
          let banner = try XCTUnwrap(
            RotationBanners.display(full, facts: RotationBannerFacts(percent: 100, mode: mode), time: time).banner)
          XCTAssertEqual(banner.text, "\(fullAsk) \(hold.sentence)", "\(mode) \(reason)")
          XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain, .notNow, .startFreshSession], "\(hold.wait) \(mode) \(reason)")
          XCTAssertEqual(banner.tone, .warning)
        }
      }
      let withHandoff = RotationStatus(phase: .pending, reason: .contextFull, wait: hold.wait, isContextFull: true)
      let kept = try XCTUnwrap(
        RotationBanners.display(withHandoff, facts: RotationBannerFacts(percent: 100, mode: .automatic, hasHandoff: true), time: time).banner)
      XCTAssertEqual(kept.buttons.map(\.action), [.tryAgain, .notNow, .startFreshSession, .showHandoff], "\(hold.wait)")

      // At a usage limit: the limit's own move, and the owner's Rotate Now in a pane whose last turn hit the limit.
      let atLimit = [
        RotationStatus(phase: .pending, reason: .usageLimit, isForced: true, wait: hold.wait, isLimitBlocked: true),
        RotationStatus(phase: .pending, reason: .usageLimit, wait: hold.wait),
        RotationStatus(phase: .pending, reason: .owner, wait: hold.wait, isLimitBlocked: true),
      ]
      for status in atLimit {
        let banner = try XCTUnwrap(display(status, percent: 40).banner)
        XCTAssertEqual(banner.text, "This account hit its usage limit. \(hold.sentence)", "\(status)")
        XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain, .notNow], "\(status)")
        XCTAssertEqual(banner.tone, .warning)
        XCTAssertTrue(banner.showsBeforeLimit, "the hold sits behind the limit banner, which has no Try Again: \(status)")
      }
      // A session that can run a turn says the sentence alone, in its own slot, as before.
      let free = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .owner, wait: hold.wait), percent: 40).banner)
      XCTAssertEqual(free.text, hold.sentence)
      XCTAssertEqual(free.buttons.map(\.action), [.tryAgain, .notNow])
      XCTAssertFalse(free.showsBeforeLimit)
    }
    // Any other hold in a full session keeps its one button: the full session's.
    let other = RotationStatus(phase: .pending, reason: .contextFull, wait: .hourlyLimit, isContextFull: true)
    XCTAssertEqual(try XCTUnwrap(display(other, percent: 100).banner).buttons.map(\.action), [.startFreshSession])
  }

  /// ⟲ review-f3 round 3 N1: a draft left in the predecessor says why, with Try Again — on the rollback
  /// and on the hold after it — and notifies nobody (it is Chase's own input).
  func testAnUnsentDraftSaysWhyAndOffersTryAgain() throws {
    for status in [
      RotationStatus(phase: .rolledBack, lastRollback: .unsentDraft),
      RotationStatus(phase: .pending, reason: .context, wait: .stoppedByYourInput, lastRollback: .unsentDraft),
    ] {
      let banner = try XCTUnwrap(display(status, percent: 80).banner)
      XCTAssertEqual(
        banner.text,
        "You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again.")
      XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain])
    }
    XCTAssertNil(RotationNotices.failed(.unsentDraft, agentName: "Claude 1"))
  }

  /// ⟲ review-f3a S1: a full session can't "keep working": the draft banner says to send the text, then
  /// Start Fresh Session — on the hold and after the rollback — never "You typed" or "keeps working".
  func testADraftInAFullSessionSaysSendThenStartFresh() throws {
    for status in [
      RotationStatus(phase: .pending, reason: .contextFull, wait: .stoppedByYourInput, isContextFull: true, lastRollback: .unsentDraft),
      RotationStatus(phase: .pending, reason: .contextFull, wait: .askFirst, isContextFull: true, lastRollback: .unsentDraft),
      RotationStatus(phase: .rolledBack, isContextFull: true, lastRollback: .unsentDraft),
    ] {
      let banner = try XCTUnwrap(display(status, percent: nil).banner)
      XCTAssertEqual(banner.text, "You have text typed in this session that isn't sent. Send it, then click Start Fresh Session.")
      XCTAssertEqual(banner.buttons.map(\.action), [.startFreshSession])
    }
  }

  /// ⟲ A session at its usage limit can't keep working either — on the hold and on the rollback's own tick
  /// (review-f3a delta S3).
  func testADraftAtTheUsageLimitNeverSaysItKeepsWorking() throws {
    for status in [
      RotationStatus(phase: .pending, reason: .usageLimit, wait: .stoppedByYourInput, isLimitBlocked: true, lastRollback: .unsentDraft),
      RotationStatus(phase: .rolledBack, isLimitBlocked: true, lastRollback: .unsentDraft),
    ] {
      let banner = try XCTUnwrap(display(status, percent: nil).banner)
      XCTAssertEqual(banner.text, "You have text typed in this session that isn't sent. Send it, then click Try Again.")
      XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain])
    }
  }

  /// ⟲ review-f3a delta L8: a session only near its limit still takes input: the plain draft words.
  func testADraftNearTheUsageLimitKeepsThePlainWords() throws {
    let status = RotationStatus(phase: .pending, reason: .usageNear, wait: .stoppedByYourInput, lastRollback: .unsentDraft)

    let banner = try XCTUnwrap(display(status, percent: nil).banner)

    XCTAssertEqual(banner.text, RotationRollback.unsentDraft.description)
  }

  /// ⟲ review-f3 B6: a predecessor that exited in its handoff turn is gone — its banner, after one try or
  /// after the pause for failures, and its notice never say "This session keeps working".
  func testAPredecessorThatEndedNeverSaysItKeepsWorking() throws {
    for status in [
      RotationStatus(phase: .rolledBack, lastRollback: .predecessorEnded),
      RotationStatus(phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .predecessorEnded),
      RotationStatus(phase: .rolledBack, isContextFull: true, lastRollback: .predecessorEnded),
      RotationStatus(phase: .pending, reason: .contextFull, isContextFull: true, lastRollback: .predecessorEnded),
    ] {
      let banner = try XCTUnwrap(display(status, percent: 80).banner)
      XCTAssertEqual(banner.text, "Rotation didn't finish: this session ended during its handoff turn.")
      XCTAssertEqual(banner.buttons.map(\.action), [.showDetails])
      XCTAssertEqual(banner.tone, .problem)
    }
    XCTAssertEqual(
      RotationNotices.failed(.predecessorEnded, agentName: "Claude 1")?.body, "This session ended during its handoff turn.")
  }

  /// ⟲ review-f3 B6: the context-full rollback's notice says what to do, not that the session keeps working.
  func testTheContextFullNoticeSaysWhatToDo() {
    XCTAssertEqual(
      RotationNotices.failed(.contextFull, agentName: "Claude 1")?.body,
      "The context is full, so this session can't take more input. Click Start Fresh Session in its pane.")
  }

  func testAFailureSaysWhyAndThatTheSessionKeepsWorking() throws {
    let banner = try XCTUnwrap(display(RotationStatus(phase: .rolledBack, lastRollback: .noHandoff)).banner)

    XCTAssertEqual(banner.text, "Rotation didn't finish: no handoff in 10 min. This session keeps working.")
    XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain, .showDetails])
    XCTAssertEqual(banner.tone, .problem)
  }

  func testTwoFailuresInARowWaitForTryAgain() throws {
    let status = RotationStatus(
      phase: .pending, reason: .context, wait: .pausedAfterFailures, lastRollback: .successorNotConfirmed)

    let banner = try XCTUnwrap(display(status, percent: 80).banner)

    XCTAssertEqual(
      banner.text, "Rotation didn't finish: the fresh session didn't confirm the handoff in 5 min. This session keeps working.")
    XCTAssertEqual(banner.buttons.map(\.action), [.tryAgain, .showDetails])
  }

  func testACancelHoldsLikeNotNow() {
    let shown = display(RotationStatus(phase: .rolledBack, lastRollback: .cancelled))

    XCTAssertNil(shown.banner)
    XCTAssertEqual(shown.badge?.text, "Rotation held")
  }

  /// ⟲ A rollback the owner didn't choose — a turn the agent started on its own (a Codex goal's, a Claude
  /// background task's, V1h), or a write the verdict held back — sends the run back to the safe point, and
  /// nobody held anything: while it waits the pane says "Rotating when the agent pauses.", never "Rotation
  /// held" or "you cancelled it"; afterwards, nothing but what a session with no rollback shows.
  func testARollbackTheOwnerDidNotChooseIsNoHold() throws {
    // `turnStillRunning`: the session's own turn at a built handoff's last look (review-install MUST-1).
    let rollbacks = [RotationRollback.turnStartedOnItsOwn, .backgroundTaskTurn, .turnStillRunning, .heldAtWrite("The agent is working.")]
    for rollback in rollbacks {
      let waiting = display(
        RotationStatus(phase: .awaitingSafePoint, reason: .context, wait: .notAtPrompt(rollback.description)))
      XCTAssertEqual(waiting.banner?.text, "Rotating when the agent pauses.", "\(rollback)")
      XCTAssertEqual(waiting.banner?.buttons.map(\.action), [.cancelRotation], "\(rollback)")
      XCTAssertNil(waiting.badge, "\(rollback)")

      let after = display(RotationStatus(phase: .rolledBack, lastRollback: rollback))
      XCTAssertNil(after.banner, "\(rollback)")
      XCTAssertNil(after.badge, "\(rollback): no one held the rotation")
      let full = display(RotationStatus(phase: .rolledBack, isContextFull: true, lastRollback: rollback))
      XCTAssertEqual(full, display(RotationStatus(phase: .rolledBack, isContextFull: true)), "\(rollback)")
      XCTAssertNil(RotationNotices.failed(rollback, agentName: "Claude 1"), "\(rollback)")
    }
  }

  /// ⟲ Fold B, PF17, Q115: a full context offers Start Fresh Session on every setting, Automatic too; after
  /// that click the safe point says CommandOS builds the handoff.
  func testContextFullByMode() throws {
    let automatic = try XCTUnwrap(
      RotationBanners.display(
        RotationStatus(phase: .pending, reason: .contextFull, isForced: true, wait: .askFirst, isContextFull: true),
        facts: RotationBannerFacts(percent: 100, mode: .automatic), time: time
      ).banner)
    let started = try XCTUnwrap(
      RotationBanners.display(
        RotationStatus(phase: .awaitingSafePoint, reason: .contextFull, isForced: true, isContextFull: true),
        facts: RotationBannerFacts(percent: 100, mode: .automatic), time: time
      ).banner)
    let askFirst = try XCTUnwrap(
      RotationBanners.display(
        RotationStatus(phase: .pending, reason: .contextFull, isForced: true, wait: .askFirst, isContextFull: true),
        facts: RotationBannerFacts(percent: 100, mode: .askFirst, hasHandoff: true), time: time
      ).banner)
    let off = try XCTUnwrap(
      RotationBanners.display(
        RotationStatus(phase: .pending, reason: .contextFull, isForced: true, wait: .rotationOff, isContextFull: true),
        facts: RotationBannerFacts(percent: 100, mode: .off), time: time
      ).banner)

    XCTAssertEqual(
      started.text, "Context is full — starting a fresh session from a handoff Corc built from the transcript.")
    let ask = "Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself."
    XCTAssertEqual(automatic.text, ask)
    XCTAssertEqual(automatic.buttons.map(\.action), [.startFreshSession])
    XCTAssertEqual(askFirst.text, ask)
    XCTAssertEqual(askFirst.buttons.map(\.action), [.startFreshSession, .showHandoff])
    XCTAssertEqual(off.text, ask)
    XCTAssertEqual(off.buttons.map(\.action), [.startFreshSession])
  }

  /// ⟲ Fold B: the built handoff's fresh session failed — the dead pane keeps a banner with Start Fresh
  /// Session.
  func testContextFullAndTheFreshSessionFailed() throws {
    for status in [
      RotationStatus(phase: .rolledBack, isContextFull: true, lastRollback: .successorDidNotStart("it exited")),
      RotationStatus(
        phase: .pending, reason: .contextFull, isForced: true, wait: .pausedAfterFailures, isContextFull: true,
        lastRollback: .successorDidNotStart("it exited")),
    ] {
      let banner = try XCTUnwrap(display(status, percent: 100).banner)
      XCTAssertEqual(banner.text, "Context is full and the fresh session didn't start: the fresh session didn't start (it exited).")
      XCTAssertEqual(banner.buttons.map(\.action), [.startFreshSession, .showDetails])
    }
  }

  func testAskFirstWaitsForRotateNow() throws {
    let banner = try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, wait: .askFirst), percent: 72).banner)

    XCTAssertEqual(
      banner.text,
      "Context 72% — a fresh session takes over when you click Rotate Now. Claude's /rename name and scheduled tasks don't carry over.")
    XCTAssertEqual(banner.buttons.map(\.action), [.rotateNow])
  }

  func testNothingShowsWhenNominalOrOff() {
    XCTAssertEqual(display(.nominal), .none)
    XCTAssertEqual(display(RotationStatus(phase: .nominal, automationOff: "This agent has no history yet.")), .none)
  }

  /// No space before %, anywhere a percent is drawn (F1's pin).
  func testNoSpaceBeforePercent() throws {
    let texts = [
      try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, wait: .notice(until: Self.t0)), percent: 5).banner?.text),
      try XCTUnwrap(display(RotationStatus(phase: .pending, reason: .context, wait: .askFirst), percent: 99).banner?.text),
    ]
    for text in texts { XCTAssertNil(text.range(of: #"\d %"#, options: .regularExpression), text) }
  }

  // MARK: Notifications

  /// Done only while the pane is off screen (Q118, `RotationNotifyTests`); a failure always.
  func testNotificationsDoneOnlyOffScreenFailureAlways() {
    XCTAssertNil(RotationNotices.done(agentName: "Claude 1", isOnScreen: true))
    XCTAssertEqual(RotationNotices.done(agentName: "Claude 1", isOnScreen: false)?.title, "Rotated — Claude 1")
    XCTAssertEqual(
      RotationNotices.failed(.noHandoff, agentName: "Claude 1")?.body,
      "No handoff in 10 min. This session keeps working.")
    XCTAssertNil(RotationNotices.failed(.cancelled, agentName: "Claude 1"))
    XCTAssertNil(RotationNotices.failed(.youTyped, agentName: "Claude 1"))
  }

  // MARK: Availability

  /// ⟲ review-i1c N-D and review-f1: no rotation types a handoff request it can't follow through, and a
  /// replaced predecessor can't rotate.
  func testAvailabilityRefusals() {
    func refusal(_ facts: RotationAvailability.Facts) -> String? { RotationAvailability.refusal(.rotateNow, facts: facts) }

    XCTAssertNil(refusal(facts()))
    XCTAssertEqual(refusal(facts(isActive: false)), RotationAvailability.replaced)
    XCTAssertEqual(refusal(facts(isActive: nil)), RotationAvailability.notLoaded)
    XCTAssertEqual(refusal(facts(canLaunch: false)), RotationAvailability.noReplaySeam)
    XCTAssertEqual(refusal(facts(status: RotationStatus(phase: .awaitingReady))), RotationAvailability.running)
    XCTAssertEqual(refusal(facts(status: RotationStatus(phase: .nominal, automationOff: "The journal is broken."))), "The journal is broken.")
    XCTAssertEqual(refusal(facts(exited: true)), RotationAvailability.ended)
    XCTAssertEqual(RotationAvailability.refusal(.showHandoff, facts: facts()), RotationAvailability.noHandoff)
    XCTAssertNil(RotationAvailability.refusal(.showHandoff, facts: facts(hasHandoff: true, isActive: false)))
  }

  // MARK: Helpers

  private func facts(
    hasHandoff: Bool = false, isActive: Bool? = true, canLaunch: Bool = true,
    status: RotationStatus? = .nominal, exited: Bool = false
  ) -> RotationAvailability.Facts {
    RotationAvailability.Facts(
      isActiveGeneration: isActive, canLaunchSuccessor: canLaunch, status: status,
      hasExited: exited, hasHandoff: hasHandoff)
  }

  private func display(_ status: RotationStatus, percent: Int? = nil) -> RotationPaneDisplay {
    RotationBanners.display(status, facts: RotationBannerFacts(percent: percent, mode: .automatic), time: time)
  }

  private func text(_ phase: RotationPhase) throws -> String {
    try XCTUnwrap(display(RotationStatus(phase: phase)).banner?.text)
  }
}
