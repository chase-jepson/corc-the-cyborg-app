import AgentStateCore
import CommandOSShell
import Foundation
import os
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// CT-151 (Q116): History's Resume This Session — which rows get the button, on or off and why, and what
/// a click resumes.
final class HistoryResumeTests: XCTestCase {
  private let agent = AgentID()
  private let at = Date(timeIntervalSince1970: 1_800_000_000)
  private let project = ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo"))
  private let oldProcess = AgentProcessIdentity(pid: 4_242, startMicroseconds: 1_000)
  private let accounts = [
    AgentAccount(subscription: .claudePersonal, executablePath: "/private/tmp/bin/claude", configHome: "/private/tmp/cp"),
    AgentAccount(subscription: .claudeWork, executablePath: "/private/tmp/bin/claude", configHome: "/private/tmp/cw"),
    AgentAccount(subscription: .codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xp"),
  ]

  // MARK: Which rows get a button

  /// ⟲ The running generation's row has no button; the replaced one that ended has one, on.
  func testTheRunningRowHasNoButton() throws {
    let lineage = try rotated(retired: true)

    let buttons = HistoryResume.buttons(lineage, facts: facts(lineage))

    XCTAssertNil(buttons[try generation(2)])
    XCTAssertEqual(buttons[.first], .available)
  }

  /// A successor still starting and one that didn't take over have no button.
  func testACandidateAndARolledBackSuccessorHaveNoButton() throws {
    let lineage = try fold([
      start(1, .launch, "conv-1"), .processAttached(.first, oldProcess),
      .rotationPhase(phase: "reason.context", successor: nil), start(2, .rotation, "conv-2"),
      .rolledBack(from: .first, successor: try generation(2), reason: "no handoff"),
      .rotationPhase(phase: "reason.context", successor: nil), start(3, .rotation, "conv-3"),
    ])

    let buttons = HistoryResume.buttons(lineage, facts: facts(lineage))

    XCTAssertEqual(buttons, [:])
  }

  // MARK: Off, with the reason

  /// ⟲ The replaced session's process still runs (the journal hasn't said it ended): off, "still ending".
  func testAStillEndingSessionIsOffWithItsReason() throws {
    let lineage = try rotated(retired: false)

    let buttons = HistoryResume.buttons(lineage, facts: facts(lineage, processRuns: true))

    XCTAssertEqual(buttons[.first], .unavailable("This session is still ending."))
    XCTAssertEqual(
      HistoryResume.action(for: .first, in: lineage, facts: facts(lineage, processRuns: true)),
      .refused("This session is still ending."))
  }

  /// Not yet recorded as ended, but its saved process is gone: on. With no saved process it can't be told,
  /// so it stays off.
  func testANotYetRetiredSessionIsOnOnlyOnceItsProcessIsSeenGone() throws {
    let lineage = try rotated(retired: false)
    XCTAssertEqual(HistoryResume.buttons(lineage, facts: facts(lineage, processRuns: false))[.first], .available)

    let unknownProcess = try fold([
      start(1, .launch, "conv-1"), .rotationPhase(phase: "reason.context", successor: nil), start(2, .rotation, "conv-2"),
      .cutoverWon(from: .first, to: try generation(2), conversation: try conversation("conv-2")),
    ])
    XCTAssertEqual(
      HistoryResume.buttons(unknownProcess, facts: facts(unknownProcess, processRuns: false))[.first],
      .unavailable(HistoryResume.stillEnding))
  }

  /// The History label uses the same fresh process fact as Resume, including when the journal has
  /// not recorded retirement. Without a saved process, its liveness is unknown.
  func testHistoryShowsEndedOnlyWhenAnUnretiredPredecessorIsKnownGone() throws {
    let lineage = try rotated(retired: false)
    let gone = HistoryResume.display(lineage, facts: facts(lineage, processRuns: false))
    let live = HistoryResume.display(lineage, facts: facts(lineage, processRuns: true))
    XCTAssertEqual(RotationHistoryRows.rows(lineage, endedGenerations: gone.endedGenerations) { _ in "now" }.last?.state, "Ended")
    XCTAssertEqual(RotationHistoryRows.rows(lineage, endedGenerations: live.endedGenerations) { _ in "now" }.last?.state, "Replaced; still ending")
    XCTAssertEqual(gone.buttons[.first], .available)
    XCTAssertEqual(live.buttons[.first], .unavailable(HistoryResume.stillEnding))

    let unknown = try fold([
      start(1, .launch, "conv-1"), .rotationPhase(phase: "reason.context", successor: nil),
      start(2, .rotation, "conv-2"),
      .cutoverWon(from: .first, to: try generation(2), conversation: try conversation("conv-2")),
    ])
    let unknownDisplay = HistoryResume.display(unknown, facts: facts(unknown, processRuns: false))
    XCTAssertEqual(RotationHistoryRows.rows(unknown, endedGenerations: unknownDisplay.endedGenerations) { _ in "now" }.last?.state, "Replaced; still ending")
  }

  func testHistoryRowAndResumeButtonShareOneProcessObservationPerRefresh() throws {
    let lineage = try rotated(retired: false)
    let observations = OSAllocatedUnfairLock(initialState: 0)
    let inputs = facts(lineage, processProbe: { _ in
      observations.withLock { count in
        count += 1
        return count == 1
      }
    })

    let alive = HistoryResume.display(lineage, facts: inputs)
    XCTAssertFalse(alive.endedGenerations.contains(.first))
    XCTAssertEqual(alive.buttons[.first], .unavailable(HistoryResume.stillEnding))
    XCTAssertEqual(observations.withLock { $0 }, 1)

    let gone = HistoryResume.display(lineage, facts: inputs)
    XCTAssertTrue(gone.endedGenerations.contains(.first))
    XCTAssertEqual(gone.buttons[.first], .available)
    XCTAssertEqual(observations.withLock { $0 }, 2)
  }

  /// ⟲ A Codex session whose rollout was never bound: off, "never learned".
  func testAnUnknownConversationIsOffWithItsReason() throws {
    let lineage = try fold([
      start(1, .launch, nil, account: .codexPersonal), .processAttached(.first, oldProcess),
      .rotationPhase(phase: "reason.context", successor: nil), start(2, .rotation, "conv-2"),
      .cutoverWon(from: .first, to: try generation(2), conversation: try conversation("conv-2")), .retired(.first),
    ])

    XCTAssertEqual(
      HistoryResume.buttons(lineage, facts: facts(lineage))[.first],
      .unavailable("Corc never learned this session's conversation."))
  }

  /// ⟲ Its transcript is gone from this Mac: off, never a blank session in its place.
  func testAMissingTranscriptIsOffWithItsReason() throws {
    let lineage = try rotated(retired: true)

    let facts = facts(lineage, onDisk: false)

    XCTAssertEqual(HistoryResume.buttons(lineage, facts: facts)[.first], .unavailable("Its conversation is no longer on this Mac."))
    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: facts), .refused(HistoryResume.conversationGone))
  }

  /// ⟲ Its account is no longer set up here: off.
  func testAGoneAccountIsOffWithItsReason() throws {
    let lineage = try rotated(retired: true, oldAccount: .codexWork)

    XCTAssertEqual(
      HistoryResume.buttons(lineage, facts: facts(lineage))[.first],
      .unavailable("Its account is no longer set up on this Mac."))
  }

  /// ⟲ A relaunch kept the conversation: the older row is the conversation that runs now, so it is off.
  func testARowOnTheRunningConversationIsOff() throws {
    let lineage = try fold([
      start(1, .launch, "conv-1"), .processAttached(.first, oldProcess), start(2, .relaunch, "conv-1"), .retired(.first),
    ])

    XCTAssertEqual(
      HistoryResume.buttons(lineage, facts: facts(lineage))[.first],
      .unavailable("This conversation is the one running now."))
  }

  /// ⟲ The agent's Own copy is in use by a running pane (its lock is one agent's): off, naming that pane. Once
  /// it has exited, on.
  func testAnOwnCopyInUseIsOffWithItsReason() throws {
    let lineage = try rotated(retired: true)
    let copy = AgentWorktree(
      path: "/private/tmp/demo-copy", branch: "cos/demo", baseCommit: "abc1234", baseBranch: "main",
      launchDirectory: "/private/tmp/demo-copy", repositoryToplevel: "/private/tmp/demo")
    let running = record(conversation: "conv-2", generation: try generation(2), worktree: copy)

    let inUse = facts(lineage, running: running, live: [running.id])
    XCTAssertEqual(
      HistoryResume.buttons(lineage, facts: inUse)[.first],
      .unavailable(
        "claude·personal·opus uses this Own copy now. To resume this session, type /exit in that pane. Keep the "
          + "pane, and open History again from this agent's ⋯ menu."))

    let exited = facts(lineage, running: running, live: [])
    XCTAssertEqual(HistoryResume.buttons(lineage, facts: exited)[.first], .available)
  }

  /// ⟲ The running agent's own saved entry still resumes the old conversation (its save after the switch
  /// failed): a resume would take that entry over (`AgentSessionPersistence.upsert` matches conversations),
  /// so it is refused.
  func testAConversationTheRunningAgentsEntryStillNamesIsRefused() throws {
    let lineage = try rotated(retired: true)
    let running = record(conversation: "conv-2", generation: try generation(2))
    let stale = AgentSessionDescriptor(
      id: running.id, subscription: .claudePersonal, model: "opus", project: project,
      conversation: AgentConversation(sessionID: "conv-1", startedAt: at), agentID: agent, generation: .first)

    let facts = facts(lineage, running: running, saved: [stale])

    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: facts), .refused(HistoryResume.entryNotUpToDate))
  }

  // MARK: What a click does

  /// ⟲ A click resumes the OLD generation's conversation on its own account and model — never the
  /// successor's.
  func testResumeStartsTheOldConversationNotTheSuccessors() throws {
    let lineage = try rotated(retired: true, oldModel: "haiku")

    let action = HistoryResume.action(for: .first, in: lineage, facts: facts(lineage), sharedFolderConfirmed: true)

    XCTAssertEqual(
      action,
      .resume(
        HistoryResume.Resume(
          generation: .first, account: .claudePersonal, model: "haiku", conversation: try conversation("conv-1"),
          startedAt: at)))
  }

  /// ⟲ P7 (review-hres M1): another live agent — here the fresh session — works in the folder the resume
  /// starts in, so the click asks New Session's shared-folder question first; only a confirmed click
  /// resumes. The button stays on. With no live agent there, it resumes at once.
  func testAFolderAnotherLiveAgentUsesAsksFirst() throws {
    let lineage = try rotated(retired: true)
    let resume = HistoryResume.Resume(
      generation: .first, account: .claudePersonal, model: "opus", conversation: try conversation("conv-1"), startedAt: at)
    let shared = facts(lineage)

    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: shared), .confirmSharedFolder(resume))
    XCTAssertEqual(HistoryResume.buttons(lineage, facts: shared)[.first], .available)
    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: shared, sharedFolderConfirmed: true), .resume(resume))
    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: facts(lineage, live: [])), .resume(resume))
  }

  /// ⟲ The conversation is open in a pane already (a running one before an exited one): the click focuses
  /// it, and nothing starts.
  func testAConversationOpenInAPaneIsFocusedNotStartedAgain() throws {
    let lineage = try rotated(retired: true)
    let exited = record(conversation: "conv-1", generation: .first, agentID: AgentID())
    let open = record(conversation: "conv-1", generation: .first, agentID: AgentID())

    let facts = facts(lineage, shownBesides: [exited, open], live: [open.id])

    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: facts), .focus(open.id))
    XCTAssertEqual(HistoryResume.buttons(lineage, facts: facts)[.first], .available)
    let onlyExited = self.facts(lineage, shownBesides: [exited], live: [])
    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: onlyExited), .focus(exited.id))
  }

  /// ⟲ A Codex session resumes with its thread id — the rollout the journal bound, not its start's (none).
  func testACodexSessionResumesWithItsThreadID() throws {
    let thread = "codex-thread-a"
    let lineage = try fold([
      start(1, .launch, nil, account: .codexPersonal, model: "gpt-6-sol"), .processAttached(.first, oldProcess),
      .conversationBound(.first, try conversation(thread)),
      .rotationPhase(phase: "reason.context", successor: nil), start(2, .rotation, "conv-2"),
      .cutoverWon(from: .first, to: try generation(2), conversation: try conversation("conv-2")), .retired(.first),
    ])

    let action = HistoryResume.action(for: .first, in: lineage, facts: facts(lineage), sharedFolderConfirmed: true)

    XCTAssertEqual(
      action,
      .resume(
        HistoryResume.Resume(
          generation: .first, account: .codexPersonal, model: "gpt-6-sol", conversation: try conversation(thread),
          startedAt: at)))
  }

  /// A click on a row no longer offered (the running one, or one not in the lineage) is refused.
  func testAClickOnARowNotOfferedIsRefused() throws {
    let lineage = try rotated(retired: true)

    XCTAssertEqual(
      HistoryResume.action(for: try generation(2), in: lineage, facts: facts(lineage)), .refused(HistoryResume.noLongerOffered))
    XCTAssertEqual(
      HistoryResume.action(for: try generation(9), in: lineage, facts: facts(lineage)), .refused(HistoryResume.noLongerOffered))
  }

  // MARK: The normal case is on

  /// ⟲ corc1's must: a finished rotation whose adopt moved the agent's saved entry to the successor
  /// (`SuccessorAdoption.rebuildAndSave`, with the journal read after the won cutover) offers Session 1,
  /// on, and the click resumes Session 1's own conversation. A Claude successor: its id known at launch.
  func testAFinishedClaudeRotationOffersSessionOne() throws {
    let lineage = try rotated(retired: true)
    let facts = try adopted(lineage, successor: .claudePersonal, launchConversation: "conv-2", expecting: "conv-2")

    let resume = HistoryResume.Resume(
      generation: .first, account: .claudePersonal, model: "opus", conversation: try conversation("conv-1"), startedAt: at)
    XCTAssertEqual(HistoryResume.buttons(lineage, facts: facts)[.first], .available)
    // The fresh session runs in the project folder: P7's question first, then the resume.
    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: facts), .confirmSharedFolder(resume))
    XCTAssertEqual(HistoryResume.action(for: .first, in: lineage, facts: facts, sharedFolderConfirmed: true), .resume(resume))
  }

  /// ⟲ The same for a Codex successor: its record has no conversation when it is staged; adopt takes the
  /// rollout the cutover bound from the journal.
  func testAFinishedCodexRotationOffersSessionOne() throws {
    let lineage = try rotated(retired: true, successor: .codexPersonal, successorStart: nil, successorBound: "codex-thread-2")
    let facts = try adopted(lineage, successor: .codexPersonal, launchConversation: nil, expecting: "codex-thread-2")

    XCTAssertEqual(HistoryResume.buttons(lineage, facts: facts)[.first], .available)
    guard
      case .resume(let resume) = HistoryResume.action(for: .first, in: lineage, facts: facts, sharedFolderConfirmed: true)
    else { return XCTFail("no resume") }
    XCTAssertEqual(resume.conversation, try conversation("conv-1"))
  }

  /// ⟲ Adopt with no journal read (the lineage couldn't be loaded) saves a Codex successor's entry with no
  /// conversation: it no longer names Session 1's, so Session 1 is still on.
  func testAnAdoptWithoutTheJournalStillOffersSessionOne() throws {
    let lineage = try rotated(retired: true, successor: .codexPersonal, successorStart: nil, successorBound: "codex-thread-2")
    let facts = try adopted(lineage, successor: .codexPersonal, launchConversation: nil, readsJournal: false, expecting: nil)

    XCTAssertEqual(HistoryResume.buttons(lineage, facts: facts)[.first], .available)
  }

  // MARK: The saved entry it starts from

  /// ⟲ The resume's saved entry is a new agent's (never the running agent's id), and what the launch saves
  /// for the new pane — its record, as `AgentLauncher.start` builds it for a first-launch identity, upserted
  /// replacing that entry — leaves the running session's entry exactly as it was and adds the old
  /// conversation's entry beside it (review-hres L1).
  func testTheResumeLeavesTheRunningSessionsSavedEntryAlone() throws {
    let lineage = try rotated(retired: true)
    let running = record(conversation: "conv-2", generation: try generation(2))
    let successorEntry = AgentSessionDescriptor(
      id: running.id, subscription: .claudePersonal, model: "opus", project: project,
      conversation: AgentConversation(sessionID: "conv-2", startedAt: at), nameOrdinal: 1, agentID: agent,
      generation: try generation(2))
    guard
      case .resume(let resume) = HistoryResume.action(
        for: .first, in: lineage, facts: facts(lineage, running: running), sharedFolderConfirmed: true)
    else { return XCTFail("no resume") }
    let entry = resume.savedEntry(id: UUID(), besides: running)
    XCTAssertEqual(entry.agent, AgentRef(agentID: AgentID(entry.id), generation: .first))
    XCTAssertNotEqual(entry.agentID, agent)
    let newPane = UUID()
    let decision = AgentRelaunchDecision.firstLaunch(paneID: newPane)
    let launched = AgentSessionRecord(
      id: newPane, subscription: entry.subscription, model: entry.model, project: entry.project,
      conversation: AgentConversation(sessionID: resume.conversation.rawValue, startedAt: at), worktree: entry.worktree,
      nameOrdinal: 2, agent: decision.identity.agent, savedAgent: decision.savedAgent)
    var saved = [successorEntry]

    try AgentSessionPersistence.upsert(launched.descriptor, replacing: [entry.id], load: { saved }, save: { saved = $0 })

    XCTAssertEqual(saved.first, successorEntry)
    XCTAssertEqual(saved.count, 2)
    XCTAssertEqual(saved.last?.id, newPane)
    XCTAssertEqual(saved.last?.agent, AgentRef(agentID: AgentID(newPane), generation: .first))
    XCTAssertEqual(saved.last?.conversation?.sessionID, "conv-1")
    XCTAssertEqual(saved.last?.project, project)
  }

  /// ⟲ review-hres S6: an EXITED pane in the copy does not use it (its lock goes at the exit,
  /// `OwnCopyLockOnExitTests.testAnExitWithNoLiveGenerationOfItsAgentInTheCopyReleasesTheLock`): the fresh
  /// session ended inside its pane, and another agent's exited pane there too, leave the button on. A live
  /// Codex pane there turns it off with Codex's own step.
  func testAnExitedPaneInTheCopyIsNotInUse() throws {
    let lineage = try rotated(retired: true)
    let copy = AgentWorktree(
      path: "/private/tmp/demo-copy", branch: "cos/demo", baseCommit: "abc1234", baseBranch: "main",
      launchDirectory: "/private/tmp/demo-copy", repositoryToplevel: "/private/tmp/demo")
    let running = record(conversation: "conv-2", generation: try generation(2), worktree: copy)
    let other = record(
      conversation: "codex-thread-9", generation: .first, agentID: AgentID(), worktree: copy,
      subscription: .codexPersonal, model: "gpt-6-sol")

    let exited = facts(lineage, running: running, shownBesides: [other], live: [])
    XCTAssertEqual(HistoryResume.buttons(lineage, facts: exited)[.first], .available)

    let codexLive = facts(lineage, running: running, shownBesides: [other], live: [other.id])
    XCTAssertEqual(
      HistoryResume.buttons(lineage, facts: codexLive)[.first],
      .unavailable(
        "codex·personal·gpt-6-sol uses this Own copy now. To resume this session, quit Codex in that pane. Keep the "
          + "pane, and open History again from this agent's ⋯ menu."))
  }

  /// ⟲ The agent's Own copy folder is gone (review-hres L8): off, as Relaunch's `ownCopyIsGone` gate.
  func testAnOwnCopyWhoseFolderIsGoneIsOff() throws {
    let lineage = try rotated(retired: true)
    let copy = AgentWorktree(
      path: "/private/tmp/demo-copy", branch: "cos/demo", baseCommit: "abc1234", baseBranch: "main",
      launchDirectory: "/private/tmp/demo-copy", repositoryToplevel: "/private/tmp/demo")
    let running = record(conversation: "conv-2", generation: try generation(2), worktree: copy)

    let gone = facts(lineage, running: running, live: [], copyThere: false)

    XCTAssertEqual(HistoryResume.buttons(lineage, facts: gone)[.first], .unavailable("Its Own copy is no longer on this Mac."))
    XCTAssertEqual(HistoryResume.buttons(lineage, facts: facts(lineage, running: running, live: []))[.first], .available)
  }

  /// ⟲ review-hres L13: a resumed pane whose opt-out couldn't be saved says so under the row — after the
  /// launch's "not saved for relaunch" warning when there is one, or on its own. Both saved: no warning.
  func testAnOptOutThatCouldNotBeSavedIsInTheWarning() {
    let notSaved = "Launched, but not saved for relaunch. The file can't be read."
    let optOut = "Don't Rotate This Session is on for the new pane until Corc quits: it couldn't be saved."
    XCTAssertEqual(HistoryResume.launchedWarning(notSaved, isOptOutSaved: false), notSaved + " " + optOut)
    XCTAssertEqual(HistoryResume.launchedWarning(nil, isOptOutSaved: false), optOut)
    XCTAssertEqual(HistoryResume.launchedWarning(notSaved, isOptOutSaved: true), notSaved)
    XCTAssertNil(HistoryResume.launchedWarning(nil, isOptOutSaved: true))
  }

  // MARK: On this Mac

  /// ⟲ review-hres S2: the real process check — this test process, by its own pid and start time, runs;
  /// the same pid with another start time (a reused pid) does not.
  func testRealProcessCheck() throws {
    let me = try XCTUnwrap(ProcessStartIdentity.read(pid: getpid()))
    XCTAssertTrue(HistoryResume.processRuns(AgentProcessIdentity(pid: me.pid, startMicroseconds: me.startMicroseconds)))
    XCTAssertFalse(HistoryResume.processRuns(AgentProcessIdentity(pid: me.pid, startMicroseconds: me.startMicroseconds + 1)))
  }

  /// ⟲ A Codex rollout is found by its thread id in the account's `sessions` folder; a writer lock or
  /// another thread's rollout is not it.
  func testACodexRolloutIsFoundByItsThreadID() throws {
    let home = try temporaryFolder()
    let day = home.appendingPathComponent("sessions/2026/10/10", isDirectory: true)
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    let thread = "codex-thread-a"
    try Data("{}\n".utf8).write(to: day.appendingPathComponent("rollout-2026-10-10T12-04-29-\(thread).jsonl"))
    let locks = home.appendingPathComponent("sessions/thread-writer-locks", isDirectory: true)
    try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
    try Data().write(to: locks.appendingPathComponent("codex-lock-c.lock"))
    let account = AgentAccount(subscription: .codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: home.path)

    XCTAssertTrue(HistoryResume.isOnDisk(account, try conversation(thread)))
    XCTAssertFalse(HistoryResume.isOnDisk(account, try conversation("codex-lock-c")))
    XCTAssertFalse(HistoryResume.isOnDisk(account, try conversation("codex-thread-b")))
  }

  /// A Claude transcript is found in the account's config home, in any project folder.
  func testAClaudeTranscriptIsFoundInItsConfigHome() throws {
    let home = try temporaryFolder()
    let folder = home.appendingPathComponent("projects/-private-tmp-demo", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{}\n".utf8).write(to: folder.appendingPathComponent("conv-1.jsonl"))
    let account = AgentAccount(subscription: .claudePersonal, executablePath: "/private/tmp/bin/claude", configHome: home.path)

    XCTAssertTrue(HistoryResume.isOnDisk(account, try conversation("conv-1")))
    XCTAssertFalse(HistoryResume.isOnDisk(account, try conversation("conv-2")))
  }

  // MARK: Helpers

  /// Generation 1 (`oldAccount`, `oldModel`, conv-1, its process saved) rotated to generation 2 (`successor`,
  /// started on `successorStart`, bound to `successorBound` at the cutover); generation 1 recorded as ended
  /// when `retired`.
  private func rotated(
    retired: Bool, oldAccount: Subscription = .claudePersonal, oldModel: String = "opus",
    successor: Subscription = .claudePersonal, successorStart: String? = "conv-2", successorBound: String = "conv-2"
  ) throws -> AgentLineage {
    var changes: [LineageChange] = [
      start(1, .launch, "conv-1", account: oldAccount, model: oldModel), .processAttached(.first, oldProcess),
      .rotationPhase(phase: "reason.context", successor: nil), start(2, .rotation, successorStart, account: successor),
      .cutoverWon(from: .first, to: try generation(2), conversation: try conversation(successorBound)),
    ]
    if retired { changes.append(.retired(.first)) }
    return try fold(changes)
  }

  /// Adopt as the launcher runs it after the won cutover: Session 1's saved entry (its pane, conv-1) is
  /// replaced by the successor's, rebuilt from `lineage` (nil when `readsJournal` is false). Checks the saved
  /// entry names `expecting`, then returns the facts with the successor running, live, and that entry saved.
  private func adopted(
    _ lineage: AgentLineage, successor account: Subscription, launchConversation: String?, readsJournal: Bool = true,
    expecting: String?
  ) throws -> HistoryResume.Facts {
    let predecessorPane = UUID()
    let predecessor = AgentSessionRecord(
      id: predecessorPane, subscription: .claudePersonal, model: "opus", project: project,
      conversation: AgentConversation(sessionID: "conv-1", startedAt: at), agent: AgentRef(agentID: agent, generation: .first))
    let staged = SuccessorAdoption.record(
      paneID: UUID(), successor: AgentRef(agentID: agent, generation: try generation(2)), account: account, model: "opus",
      conversation: AgentConversation(sessionID: launchConversation, startedAt: at), replacing: predecessor, ordinal: 1)
    var saved = [predecessor.descriptor]

    let entry = try SuccessorAdoption.rebuildAndSave(
      staged, rebuiltFrom: readsJournal ? lineage : nil, replacing: predecessorPane, load: { saved }, save: { saved = $0 })

    XCTAssertEqual(saved.map(\.id), [staged.id])
    XCTAssertEqual(saved.first?.conversation?.sessionID, expecting)
    let running = staged.with(conversation: entry.conversation)
    return HistoryResume.Facts(
      running: running, shown: [running], live: [running.id], saved: saved, accounts: accounts,
      isProcessRunning: { _ in false }, conversationExists: { _, _ in true }, directoryExists: { _ in true })
  }

  private func fold(_ changes: [LineageChange]) throws -> AgentLineage {
    try changes.reduce(AgentLineage.empty) { lineage, change in
      try lineage.applying(LineageEvent(at: at, change: change))
    }
  }

  private func start(
    _ raw: UInt64, _ reason: GenerationReason, _ conversation: String?, account: Subscription = .claudePersonal,
    model: String = "opus"
  ) -> LineageChange {
    .generationStarted(
      GenerationStart(
        generation: Generation(rawValue: raw)!, reason: reason, account: account, model: model,
        conversation: conversation.flatMap(ConversationID.init)))
  }

  private func generation(_ raw: UInt64) throws -> Generation {
    try XCTUnwrap(Generation(rawValue: raw))
  }

  private func conversation(_ id: String) throws -> ConversationID {
    try XCTUnwrap(ConversationID(id))
  }

  private func record(
    conversation: String, generation: Generation, agentID: AgentID? = nil, worktree: AgentWorktree? = nil,
    subscription: Subscription = .claudePersonal, model: String = "opus"
  ) -> AgentSessionRecord {
    AgentSessionRecord(
      id: UUID(), subscription: subscription, model: model, project: project,
      conversation: AgentConversation(sessionID: conversation, startedAt: at), worktree: worktree,
      agent: AgentRef(agentID: agentID ?? agent, generation: generation))
  }

  /// The facts with the running session on the lineage's active generation (`running` overrides it), shown
  /// and live, plus `shownBesides`.
  private func facts(
    _ lineage: AgentLineage, running: AgentSessionRecord? = nil, shownBesides: [AgentSessionRecord] = [],
    live: Set<UUID>? = nil, saved: [AgentSessionDescriptor] = [], processRuns: Bool = false, onDisk: Bool = true,
    copyThere: Bool = true, processProbe: (@Sendable (AgentProcessIdentity) -> Bool)? = nil
  ) -> HistoryResume.Facts {
    let active = lineage.active
    let running = running ?? record(
      conversation: active?.conversation?.rawValue ?? "none", generation: active?.generation ?? .first)
    return HistoryResume.Facts(
      running: running, shown: [running] + shownBesides, live: live ?? [running.id], saved: saved, accounts: accounts,
      isProcessRunning: processProbe ?? { _ in processRuns }, conversationExists: { _, _ in onDisk }, directoryExists: { _ in copyThere })
  }

  private func temporaryFolder() throws -> URL {
    let folder = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("history-resume-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }
}
