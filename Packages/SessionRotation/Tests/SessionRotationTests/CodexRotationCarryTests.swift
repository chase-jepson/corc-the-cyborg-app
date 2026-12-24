import struct AgentSignalsCore.CodexPermissions
import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// CX8, round 2: what a Codex session's rotation reads and carries. The provider plays no part here: the coordinator takes
/// what the observation says.
final class CodexRotationCarryTests: XCTestCase {
  // MARK: Q119: model and effort

  /// ⟲ Mutant: carried effort dropped. The fresh session runs the model and the effort its predecessor's newest turn ran.
  func testAFreshSessionKeepsTheEffortOnItsOwnModel() async throws {
    let fixture = try await RotationFixture.make()
    let carried = CarriedSession(model: "gpt-6-sol", effort: "high")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: carried))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.effort, "high")
    XCTAssertEqual(launch.target.model, "gpt-6-sol")
    XCTAssertTrue(launch.keepsName)
    XCTAssertNil(launch.permissionMode, "a Codex pane's mode goes with its launch")
  }

  /// ⟲ A model the owner picked starts on that model's default effort: the old effort may not exist there.
  func testAMoveToAnotherModelLeavesTheEffortBehind() async throws {
    let fixture = try await RotationFixture.make()
    let carried = CarriedSession(model: "gpt-6-sol", effort: "high")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.10, carried: carried))
    await fixture.coordinator.rotate(to: RotationFixture.account, model: "gpt-6-luna", reason: .owner, handoff: .agentWritten)
    _ = await fixture.runEnd()
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.target.model, "gpt-6-luna")
    XCTAssertNil(launch.effort)
  }

  // MARK: Q119: the permission mode (the review's F5)

  /// ⟲ Mutant: the mode dropped. The fresh session runs the approval setting and sandbox of the newest turn, with no note, as Claude's keeps its mode.
  func testAFreshSessionKeepsThePermissionMode() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let mode = CodexPermissions(approvalPolicy: "never", sandboxMode: "read-only")
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(codexPermissions: mode)))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.phase, .rotated)
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.codexPermissions, mode)
    XCTAssertNil(status?.launchNote)
  }

  /// ⟲ Mutant: no words. What didn't carry says so on the Done banner, each in its own words, with what did carry still going.
  func testWhatDidntCarrySaysSo() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let mode = CodexPermissions(sandboxMode: "workspace-write", leftBehind: [.approval, .sandboxDetails])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(codexPermissions: mode)))
    let status = await fixture.runEnd()
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertEqual(launch.codexPermissions, CodexPermissions(sandboxMode: "workspace-write"))
    XCTAssertEqual(
      status?.launchNote,
      "Codex's approval setting didn't carry over: the fresh session started with your default approvals. "
        + "Extra sandbox settings, like writable folders, didn't carry over: the fresh session has only what your Codex settings give it.")
  }

  /// ⟲ Each thing left behind has its own words on the Done banner.
  func testEachThingLeftBehindSaysWhat() {
    let own = RotationTarget(account: .codexPersonal, model: "gpt-6-luna")
    let words: [(CodexPermissions.LeftBehind, String)] = [
      (.approval, "Codex's approval setting didn't carry over: the fresh session started with your default approvals."),
      (.sandbox, "Codex's sandbox setting didn't carry over: the fresh session started with your default sandbox."),
      (.sandboxDetails, "Extra sandbox settings, like writable folders, didn't carry over: the fresh session has only what your Codex settings give it."),
      (.namedProfile, "Your named permission profile didn't carry over: the fresh session started with your default permissions."),
    ]
    for (left, note) in words {
      let carried = RotationCoordinator.carriedCodexPermissions(
        CodexPermissions(leftBehind: [left]), origin: .agentWritten, predecessorAccount: .codexPersonal, target: own)
      XCTAssertEqual(carried.note, note)
    }
    XCTAssertNil(
      RotationCoordinator.carriedCodexPermissions(
        CodexPermissions(approvalPolicy: "on-request"), origin: .agentWritten, predecessorAccount: .codexPersonal, target: own
      ).note)
  }

  /// ⟲ Mutants: full access carried on any handoff, and `never` left behind it (R4). It goes by Claude's bypass rule: a handoff the session wrote, to the same known account. When it doesn't carry,
  /// `never` goes with it: on an account whose default is full access, `never` alone would be full access with no asks. The note says so. Any other approval setting still carries.
  func testFullAccessCarriesByTheBypassRule() {
    let full = CodexPermissions(approvalPolicy: "never", sandboxMode: CodexPermissions.fullAccess)
    let own = RotationTarget(account: .codexPersonal, model: "gpt-6-luna")
    typealias C = RotationCoordinator
    let written = C.carriedCodexPermissions(full, origin: .agentWritten, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(written.permissions, CodexPermissions(approvalPolicy: "never", sandboxMode: CodexPermissions.fullAccess))
    XCTAssertNil(written.note)
    let dropped = CodexPermissions()
    let approvals = " Codex's approval setting didn't carry over: the fresh session started with your default approvals."
    let built = C.carriedCodexPermissions(full, origin: .commandOSBuilt, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(built.permissions, dropped)
    XCTAssertEqual(built.note, "Full access didn't carry over: Corc built this handoff without a turn, so it couldn't confirm your current mode." + approvals)
    let unknown = C.carriedCodexPermissions(full, origin: .agentWritten, predecessorAccount: nil, target: own)
    XCTAssertEqual(unknown.permissions, dropped)
    XCTAssertEqual(unknown.note, "Full access didn't carry over: Corc couldn't tell which account had it, so the fresh session started with your default sandbox." + approvals)
    let moved = C.carriedCodexPermissions(
      full, origin: .agentWritten, predecessorAccount: .codexPersonal, target: RotationTarget(account: .codexWork, model: "gpt-6-luna"))
    XCTAssertEqual(moved.permissions, dropped)
    XCTAssertEqual(moved.note, "Full access didn't carry over to the other account: the fresh session started with your default sandbox." + approvals)
    let asks = CodexPermissions(approvalPolicy: "on-request", sandboxMode: CodexPermissions.fullAccess)
    let keptAsks = C.carriedCodexPermissions(asks, origin: .commandOSBuilt, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(keptAsks.permissions, CodexPermissions(approvalPolicy: "on-request"))
    XCTAssertEqual(keptAsks.note, "Full access didn't carry over: Corc built this handoff without a turn, so it couldn't confirm your current mode.")
    let neverInASandbox = CodexPermissions(approvalPolicy: "never", sandboxMode: "workspace-write")
    XCTAssertEqual(C.carriedCodexPermissions(neverInASandbox, origin: .commandOSBuilt, predecessorAccount: .codexPersonal, target: own).permissions, neverInASandbox, "only with full access gone")
    // Every other mode carries from a built handoff too, as Claude's does.
    let plain = CodexPermissions(approvalPolicy: "on-request", sandboxMode: "workspace-write")
    XCTAssertEqual(C.carriedCodexPermissions(plain, origin: .commandOSBuilt, predecessorAccount: .codexPersonal, target: own).permissions, plain)
  }

  /// ⟲ Mutants: `never` left behind a profile that can't carry, and `never` going with a profile that does. A profile the session changed to can't carry, so the fresh session falls to the account's default:
  /// `never` over a default of full access would be full access with no asks, so it goes too, and the note says so. A profile the config picks and the session never changed comes back from the config, so it
  /// keeps its `never`: the same profile, and the same approvals. Any other approval setting still carries.
  func testNeverGoesWithAProfileTheSessionChangedTo() {
    let own = RotationTarget(account: .codexPersonal, model: "gpt-6-luna")
    typealias C = RotationCoordinator
    let profile = "Your named permission profile didn't carry over: the fresh session started with your default permissions."
    let approvals = "Codex's approval setting didn't carry over: the fresh session started with your default approvals."
    let changedTo = C.carriedCodexPermissions(
      CodexPermissions(approvalPolicy: "never", leftBehind: [.namedProfile]), origin: .agentWritten, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(changedTo.permissions, CodexPermissions())
    XCTAssertEqual(changedTo.note, profile + " " + approvals)
    let asks = C.carriedCodexPermissions(
      CodexPermissions(approvalPolicy: "on-request", leftBehind: [.namedProfile]), origin: .agentWritten, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(asks.permissions, CodexPermissions(approvalPolicy: "on-request"))
    XCTAssertEqual(asks.note, profile)
    let fromTheConfig = C.carriedCodexPermissions(
      CodexPermissions(approvalPolicy: "never"), origin: .agentWritten, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(fromTheConfig.permissions, CodexPermissions(approvalPolicy: "never"))
    XCTAssertNil(fromTheConfig.note)
  }

  /// ⟲ Mutants: `never` left on another account with no sandbox word, and every move or every missing word dropping it. A profile the config picks can't come back from the config on another account, and
  /// that account's default may be full access. The same with no known account. With a sandbox word, a move keeps `never`, and so does any other approval setting keep its own.
  func testNeverGoesOnAMoveWithNoSandboxWord() {
    typealias C = RotationCoordinator
    let approvals = "Codex's approval setting didn't carry over: the fresh session started with your default approvals."
    let other = RotationTarget(account: .codexWork, model: "gpt-6-luna")
    let never = CodexPermissions(approvalPolicy: "never")
    let moved = C.carriedCodexPermissions(never, origin: .agentWritten, predecessorAccount: .codexPersonal, target: other)
    XCTAssertEqual(moved.permissions, CodexPermissions())
    XCTAssertEqual(moved.note, approvals)
    let unknown = C.carriedCodexPermissions(never, origin: .agentWritten, predecessorAccount: nil, target: other)
    XCTAssertEqual(unknown.permissions, CodexPermissions())
    XCTAssertEqual(unknown.note, approvals)
    let sameAccount = C.carriedCodexPermissions(never, origin: .agentWritten, predecessorAccount: .codexWork, target: other)
    XCTAssertEqual(sameAccount.permissions, never, "the config gives the same profile back")
    XCTAssertNil(sameAccount.note)
    let inASandbox = CodexPermissions(approvalPolicy: "never", sandboxMode: "workspace-write")
    let movedInASandbox = C.carriedCodexPermissions(inASandbox, origin: .agentWritten, predecessorAccount: .codexPersonal, target: other)
    XCTAssertEqual(movedInASandbox.permissions, inASandbox, "the word goes with it")
    XCTAssertNil(movedInASandbox.note)
    let asks = CodexPermissions(approvalPolicy: "on-request")
    let movedAsks = C.carriedCodexPermissions(asks, origin: .agentWritten, predecessorAccount: .codexPersonal, target: other)
    XCTAssertEqual(movedAsks.permissions, asks)
    XCTAssertNil(movedAsks.note)
  }

  /// ⟲ Mutant: `never` left behind a sandbox with no word. A session changed to one can't take it to the fresh session, which falls to the account's default. The same rule, on the same account.
  func testNeverGoesWithASandboxTheSessionChangedTo() {
    let own = RotationTarget(account: .codexPersonal, model: "gpt-6-luna")
    let sandbox = "Codex's sandbox setting didn't carry over: the fresh session started with your default sandbox."
    let approvals = "Codex's approval setting didn't carry over: the fresh session started with your default approvals."
    let changedTo = RotationCoordinator.carriedCodexPermissions(
      CodexPermissions(approvalPolicy: "never", leftBehind: [.sandbox]), origin: .agentWritten, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(changedTo.permissions, CodexPermissions())
    XCTAssertEqual(changedTo.note, sandbox + " " + approvals)
    let asks = RotationCoordinator.carriedCodexPermissions(
      CodexPermissions(approvalPolicy: "on-request", leftBehind: [.sandbox]), origin: .agentWritten, predecessorAccount: .codexPersonal, target: own)
    XCTAssertEqual(asks.permissions, CodexPermissions(approvalPolicy: "on-request"))
    XCTAssertEqual(asks.note, sandbox)
  }

  /// ⟲ A move to Claude takes none of it, and no note: Claude's mode has its own words. Claude's path is as before.
  func testAClaudeTargetTakesNoneOfIt() async throws {
    let full = CodexPermissions(approvalPolicy: "never", sandboxMode: CodexPermissions.fullAccess, leftBehind: [.approval])
    let toClaude = RotationCoordinator.carriedCodexPermissions(
      full, origin: .agentWritten, predecessorAccount: .codexPersonal, target: RotationTarget(account: .claudePersonal, model: "opus"))
    XCTAssertNil(toClaude.permissions)
    XCTAssertNil(toClaude.note)
    let fixture = try await RotationFixture.make()
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(permissionMode: "plan")))
    let status = await fixture.runEnd()
    let launch = try await unwrap(await fixture.launcher.requests.first)
    XCTAssertNil(launch.codexPermissions)
    XCTAssertEqual(launch.permissionMode, "plan")
    XCTAssertNil(status?.launchNote)
  }

  // MARK: Plan mode

  private func continues(_ fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.hasSuffix("Continue with the next step from the handoff.") }.count
  }

  /// ⟲ Mutant: Plan mode ignored. Q119 and "providers are interchangeable": no launch can start a Codex session in Plan mode, so a session the owner kept there must not start
  /// editing because it rotated. No Continue, whatever its handoff says; it waits for the owner, and says why.
  func testAPlanModeSessionGetsNoContinue() async throws {
    for status in ["working", "waiting", "done", "blocked"] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      fixture.turnEnds.setHandoff(.handoff(status: status))
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)))
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.phase, .rotated, status)
      XCTAssertEqual(ended?.isWaitingAfterPlanMode, true, status)
      let words = status == "done" ? "Plan mode didn't carry over. Set it again with /plan, or tell this session what to do." : planNote
      XCTAssertEqual(ended?.launchNote, words, status)
      let count = await continues(fixture)
      XCTAssertEqual(count, 0, status)
      await expectNil(await fixture.coordinator.pendingContinue, status)
      await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
      let later = await continues(fixture)
      XCTAssertEqual(later, 0, "\(status): nothing comes later either")
    }
  }

  /// ⟲ F5 (CX8h): Plan mode with no turn since, then a built handoff at a limit. The observation says Plan by the row's note, or by a record no newer turn changed: no Continue, and it waits for the owner.
  func testABuiltHandoffOnPlanModeGetsNoContinue() async throws {
    for carried in [CarriedSession(isPlanModeShown: true), CarriedSession(isPlanMode: true)] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      await fixture.coordinator.observe(
        fixture.observation(fraction: 0.2, input: .limitBlocked, usage: .limit(RotationTarget(account: .codexPersonal, model: "gpt-6-luna")), carried: carried))
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.phase, .rotated, "\(carried)")
      XCTAssertEqual(ended?.isWaitingAfterPlanMode, true, "\(carried)")
      let count = await continues(fixture)
      XCTAssertEqual(count, 0, "\(carried)")
      await expectNil(await fixture.coordinator.pendingContinue)
    }
  }

  /// ⟲ Mutants: the run forgets what the row said, at its start or later in it. The run's own banner moves the pane, and a look across that reads no status row, which says nothing. What the row last said stands, with a request's record of `default` behind it: the owner may have just switched, so it fails closed.
  func testWhatTheRowSaidInTheRunStandsPastALookThatCantSeeIt() async throws {
    let atItsStart = try await RotationFixture.make(account: .codexPersonal)
    let first = atItsStart.coordinator
    let unseen = atItsStart.observation(fraction: 0.95)
    await atItsStart.control.setOnWrite { await first.observe(unseen) }
    await first.observe(atItsStart.observation(fraction: 0.95, carried: CarriedSession(isPlanModeShown: true)))
    let started = await atItsStart.runEnd()
    XCTAssertEqual(started?.isWaitingAfterPlanMode, true, "the row said it at its start")

    let later = try await RotationFixture.make(account: .codexPersonal)
    let second = later.coordinator
    let (noNote, note) = (later.observation(fraction: 0.95), later.observation(fraction: 0.95, carried: CarriedSession(isPlanModeShown: true)))
    await later.control.setOnWrite {
      await second.observe(note)
      await second.observe(noNote)
    }
    await second.observe(noNote)
    let ended = await later.runEnd()
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, true, "the row said it during the run")
    XCTAssertEqual(ended?.launchNote, planNote)
    let count = await continues(later)
    XCTAssertEqual(count, 0)
  }

  /// ⟲ Mutants: a record latches at the run's start, or in the run. CX8j, live 1 of 1: a Plan turn, Shift-Tab out, the run 5 s later, and the request's own `turn_context` says `default`. The newest word wins: no longer Plan, the handoff said `working`, and Continue goes, with no false words.
  func testARecordFromBeforeTheRequestDoesntOutliveTheRequestsOwnTurn() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let coordinator = fixture.coordinator
    let requestsOwn = fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: false))
    await fixture.control.setOnWrite { await coordinator.observe(requestsOwn) }
    await coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, false)
    XCTAssertNil(ended?.launchNote)
    let count = await continues(fixture)
    XCTAssertEqual(count, 1)
  }

  /// ⟲ Mutant: a record in the run latches. Plan on a record in the run, then a newer one that says `default`: the newest wins.
  func testARecordInTheRunLatchesNothing() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let coordinator = fixture.coordinator
    let (plan, standard) = (fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)), fixture.observation(fraction: 0.95))
    await fixture.control.setOnWrite {
      await coordinator.observe(plan)
      await coordinator.observe(standard)
    }
    await coordinator.observe(standard)
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, false)
    let count = await continues(fixture)
    XCTAssertEqual(count, 1)
  }

  /// ⟲ Mutant: the newest record not asked. Plan on the request's own record stays Plan: its turn ran in Plan mode, whatever came before it. No Continue, and it waits for the owner.
  func testPlanOnTheRequestsOwnRecordStaysPlan() async throws {
    for before in [CarriedSession(isPlanMode: true), CarriedSession()] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      let coordinator = fixture.coordinator
      let requestsOwn = fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true))
      await fixture.control.setOnWrite { await coordinator.observe(requestsOwn) }
      await coordinator.observe(fixture.observation(fraction: 0.95, carried: before))
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.isWaitingAfterPlanMode, true, "\(before)")
      XCTAssertEqual(ended?.launchNote, planNote, "\(before)")
      let count = await continues(fixture)
      XCTAssertEqual(count, 0, "\(before)")
    }
  }

  /// ⟲ A row showing Plan in the run with the request's record saying `default`: hold. The owner may have just switched, and the fresh session must not start editing.
  func testARowShowingPlanWithARequestsRecordOfDefaultHolds() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let coordinator = fixture.coordinator
    let row = fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanModeShown: true))
    await fixture.control.setOnWrite { await coordinator.observe(row) }
    await coordinator.observe(fixture.observation(fraction: 0.95))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, true)
    XCTAssertEqual(ended?.launchNote, planNote)
    let count = await continues(fixture)
    XCTAssertEqual(count, 0)
  }

  /// ⟲ Mutant: no session gets Continue. One not in Plan mode behaves as today: Continue goes, no note, nothing waits.
  func testASessionNotInPlanModeStillGetsContinue() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(effort: "high")))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, false)
    XCTAssertNil(ended?.launchNote)
    let count = await continues(fixture)
    XCTAssertEqual(count, 1)
  }

  /// ⟲ Mutant: the wait never ends, or ends on a message. His own key ends it, as it came or read late. A prompt record alone may be a message Corc typed, so that doesn't.
  func testOnlyTheOwnersKeyEndsTheWait() async throws {
    for key: AgentActivity in [.userInput, .recorded(.userInput, at: Date.distantFuture)] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)))
      _ = await fixture.runEnd()
      await fixture.coordinator.activity(.turnStarted(prompt: "a message"), of: fixture.second)
      await fixture.coordinator.activity(.userInput, of: fixture.first)
      let held = await fixture.coordinator.status
      XCTAssertTrue(held.isWaitingAfterPlanMode, "\(key)")
      await fixture.coordinator.activity(key, of: fixture.second)
      let done = await fixture.coordinator.status
      XCTAssertFalse(done.isWaitingAfterPlanMode, "\(key)")
    }
  }

  private func planWaitOn(_ agent: AgentRef) -> String { "planWait+#\(agent.generation)" }
  private func planWaitOff(_ agent: AgentRef) -> String { "planWait-#\(agent.generation)" }

  /// ⟲ Mutant: the hold going on after the cutover, as Continue's wait used to start, in `retire`. Messages move with the win, and retiring the predecessor takes seconds: a message
  /// could go in meanwhile. The fresh session holds them before it can win.
  func testThePaneHoldsMessagesBeforeTheyCanMove() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)))
    _ = await fixture.runEnd()
    let on = try await unwrap(await fixture.log.index(of: planWaitOn(fixture.second)))
    let won = try await unwrap(await fixture.log.index(of: "journal:cutoverWon"))
    let moved = try await unwrap(await fixture.log.index(of: "messages.cutoverWon"))
    XCTAssertLessThan(on, won)
    XCTAssertLessThan(on, moved)
  }

  /// ⟲ Mutants: the key ending the wait and leaving the hold, and a message's turn ending the hold. No second state: the one event ends both, for the key as it came and as it read late.
  func testTheHoldEndsWithTheWaitOnTheOwnersKeyAlone() async throws {
    for key: AgentActivity in [.userInput, .recorded(.userInput, at: Date.distantFuture)] {
      let fixture = try await RotationFixture.make(account: .codexPersonal)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)))
      _ = await fixture.runEnd()
      await fixture.coordinator.activity(.turnStarted(prompt: "a message"), of: fixture.second)
      await fixture.coordinator.activity(.userInput, of: fixture.first)
      let held = await fixture.log.contains(planWaitOff(fixture.second))
      XCTAssertFalse(held, "\(key)")
      await fixture.coordinator.activity(key, of: fixture.second)
      let ended = await fixture.log.count(prefix: planWaitOff(fixture.second))
      XCTAssertEqual(ended, 1, "\(key)")
      let status = await fixture.coordinator.status
      XCTAssertFalse(status.isWaitingAfterPlanMode, "\(key)")
      await fixture.coordinator.activity(key, of: fixture.second)
      let again = await fixture.log.count(prefix: planWaitOff(fixture.second))
      XCTAssertEqual(again, 1, "\(key): nothing is left to end")
    }
  }

  /// ⟲ Mutant: a rollback keeping the wait. The owner's key lands as the hold goes on: the run rolls back, the fresh session ends, and neither the wait nor the hold is left.
  func testARollbackEndsTheHoldWithTheWait() async throws {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    let (coordinator, first) = (fixture.coordinator, fixture.first)
    await fixture.control.setOnPlanModeWait { await coordinator.activity(.userInput, of: first) }
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.lastRollback, .youTyped)
    let started = await fixture.log.contains(planWaitOn(fixture.second))
    let ended = await fixture.log.contains(planWaitOff(fixture.second))
    XCTAssertTrue(started)
    XCTAssertTrue(ended)
    let won = await fixture.log.contains("journal:cutoverWon")
    XCTAssertFalse(won)
  }

  /// ⟲ Mutant: every fresh session held. A session not in Plan mode, and a Claude one, never touch the hold.
  func testASessionNotInPlanModeNeverTouchesTheHold() async throws {
    for account: Subscription in [.codexPersonal, .claudePersonal] {
      let fixture = try await RotationFixture.make(account: account)
      await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
      let ended = await fixture.runEnd()
      XCTAssertEqual(ended?.phase, .rotated, "\(account)")
      let touched = await fixture.log.count(prefix: "planWait")
      XCTAssertEqual(touched, 0, "\(account)")
    }
  }

  // MARK: A rotation of a session that waits (R2)

  private let planNote = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."

  /// The fresh session waits after Plan mode. Its own turns ran in default mode, so its observations say nothing of Plan mode.
  private func waitingAfterPlanMode() async throws -> RotationFixture {
    let fixture = try await RotationFixture.make(account: .codexPersonal)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, carried: CarriedSession(isPlanMode: true)))
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, true)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05))
    return fixture
  }

  private func rotateNow(_ fixture: RotationFixture) async -> RotationStatus? {
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, owner: .rotateNow))
    return await fixture.runEnd()
  }

  private func third(_ fixture: RotationFixture) -> AgentRef {
    AgentRef(agentID: fixture.agent, generation: try! fixture.second.generation.next())
  }

  /// ⟲ Mutants: the wait not moving, its words not coming, and no status telling the App. A Relaunch resumes the waiting session's conversation in default mode, so the protection follows: on this
  /// coordinator and on a new one, the hold goes on the new pane first and the old one's goes off, and only that pane's key ends it.
  func testARelaunchTakesTheWaitToItsPane() async throws {
    let kept = try await waitingAfterPlanMode()
    await kept.coordinator.waitAfterPlanMode(in: third(kept))
    let entries = await kept.log.entries
    let on = try XCTUnwrap(entries.firstIndex(of: planWaitOn(third(kept))))
    let off = try XCTUnwrap(entries.firstIndex(of: planWaitOff(kept.second)))
    XCTAssertLessThan(on, off)
    await kept.coordinator.activity(.userInput, of: kept.second)
    let stands = await kept.coordinator.isWaitingAfterPlanMode
    XCTAssertTrue(stands, "a key in the old pane")

    let replaced = try await RotationFixture.make(account: .codexPersonal)
    let isWaitingAtFirst = await replaced.coordinator.isWaitingAfterPlanMode
    XCTAssertFalse(isWaitingAtFirst)
    await replaced.coordinator.waitAfterPlanMode(in: replaced.second)
    let status = await replaced.statuses.all.last
    XCTAssertEqual(status?.phase, .nominal)
    XCTAssertEqual(status?.isWaitingAfterPlanMode, true, "the App hears of it")
    XCTAssertEqual(status?.launchNote, planNote)
    let held = await replaced.log.contains(planWaitOn(replaced.second))
    XCTAssertTrue(held)
    await replaced.coordinator.activity(.userInput, of: replaced.second)
    let ended = await replaced.coordinator.status
    XCTAssertFalse(ended.isWaitingAfterPlanMode)
    let lifted = await replaced.log.contains(planWaitOff(replaced.second))
    XCTAssertTrue(lifted)
  }

  /// ⟲ Mutants: the wait said only in a Done status, and a blip ending it. A rotation comes due on the waiting session and goes again. The Done banner has gone by then (K3), and the status still says the
  /// session waits, with its words: `RotationBanners` shows them. The hold never lifted.
  func testARotationThatComesDueAndGoesLeavesTheWait() async throws {
    let fixture = try await waitingAfterPlanMode()
    let notice = RotationTrigger(minimumNotice: 120)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.75, settings: notice))
    let due = await fixture.coordinator.status
    XCTAssertEqual(due.phase, .pending)
    await fixture.coordinator.observe(fixture.observation(fixture.second.generation, fraction: 0.05, settings: notice))
    let gone = await fixture.coordinator.status
    XCTAssertEqual(gone.phase, .nominal)
    XCTAssertTrue(gone.isWaitingAfterPlanMode)
    XCTAssertEqual(gone.launchNote, planNote)
    let lifted = await fixture.log.contains(planWaitOff(fixture.second))
    XCTAssertFalse(lifted)
  }

  /// ⟲ Mutants: the next run reading only its own turn, and the hold moving after messages can. The session the owner kept in Plan mode must not start the work two rotations on: no
  /// Continue, the banner stands, and the hold goes to the next fresh session with no gap, before the cutover moves a message.
  func testAnotherRotationKeepsTheWaitIntoTheNextFreshSession() async throws {
    let fixture = try await waitingAfterPlanMode()
    let ended = await rotateNow(fixture)
    XCTAssertEqual(ended?.phase, .rotated)
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, true)
    XCTAssertEqual(ended?.launchNote, planNote)
    let count = await continues(fixture)
    XCTAssertEqual(count, 0)
    await expectNil(await fixture.coordinator.pendingContinue)
    let entries = await fixture.log.entries
    let on = try XCTUnwrap(entries.firstIndex(of: planWaitOn(third(fixture))))
    let off = try XCTUnwrap(entries.firstIndex(of: planWaitOff(fixture.second)))
    let moved = try XCTUnwrap(entries.lastIndex(of: "messages.cutoverWon"))
    XCTAssertLessThan(on, off, "no moment with no hold")
    XCTAssertLessThan(off, moved)
    await fixture.coordinator.observe(fixture.observation(third(fixture).generation, fraction: 0.05))
    let later = await continues(fixture)
    XCTAssertEqual(later, 0, "nothing comes later either")
  }

  /// ⟲ Mutants: the run's start ending the wait, and a rollback dropping its words. A run that stops before the move leaves the wait where it was: the hold never lifts, and the banner has its reason.
  func testARollbackBeforeTheMoveLeavesTheWaitWhereItWas() async throws {
    let fixture = try await waitingAfterPlanMode()
    await fixture.launcher.setFailure("noReplaySeam")
    let ended = await rotateNow(fixture)
    XCTAssertEqual(ended?.phase, .rolledBack)
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, true)
    XCTAssertEqual(ended?.launchNote, planNote)
    let lifted = await fixture.log.contains(planWaitOff(fixture.second))
    XCTAssertFalse(lifted, "the hold lifted during the run")
  }

  /// ⟲ Mutants: no restore, and the restore after the rotation hold lifts. A run that stops after the move puts the wait back on the session that stays, before that session can take a message.
  func testARollbackAfterTheMoveRestoresTheWaitBeforeTheHoldLifts() async throws {
    let fixture = try await waitingAfterPlanMode()
    let coordinator = fixture.coordinator
    await fixture.control.setOnPlanModeWait { await coordinator.interruptWithoutWaiting(.cancelled, ifRunning: .owner) }
    let ended = await rotateNow(fixture)
    XCTAssertEqual(ended?.phase, .rolledBack)
    XCTAssertEqual(ended?.lastRollback, .cancelled)
    XCTAssertEqual(ended?.isWaitingAfterPlanMode, true)
    XCTAssertEqual(ended?.launchNote, planNote)
    let entries = await fixture.log.entries
    XCTAssertEqual(entries.filter { $0 == "messages.cutoverWon" }.count, 1, "the second run never won")
    XCTAssertTrue(entries.contains(planWaitOn(third(fixture))))
    XCTAssertTrue(entries.contains(planWaitOff(third(fixture))))
    let restored = try XCTUnwrap(entries.lastIndex(of: planWaitOn(fixture.second)))
    let released = try XCTUnwrap(entries.lastIndex(of: "release#\(fixture.second.generation)"))
    XCTAssertLessThan(restored, released)
    let isOff = entries.lastIndex(of: planWaitOff(fixture.second)).map { $0 < restored } ?? true
    XCTAssertTrue(isOff, "the hold stands at the end")
  }

  /// ⟲ Mutants: the wait coming back after the owner's key, and a key in the run not ending it. The key ends the wait for good: the one that stops the run before the move, and one read late after it
  /// (the input lock lets no new key land there).
  func testTheOwnersKeyDuringTheRunEndsTheWaitForGood() async throws {
    let before = try await waitingAfterPlanMode()
    let (beforeCoordinator, beforeSecond) = (before.coordinator, before.second)
    await before.control.setOnWrite { await beforeCoordinator.activity(.userInput, of: beforeSecond) }
    let stopped = await rotateNow(before)
    XCTAssertEqual(stopped?.lastRollback, .youTyped)
    XCTAssertEqual(stopped?.isWaitingAfterPlanMode, false)
    XCTAssertNil(stopped?.launchNote)
    let lifted = await before.log.count(prefix: planWaitOff(before.second))
    XCTAssertEqual(lifted, 1)

    let after = try await waitingAfterPlanMode()
    let (afterCoordinator, afterSecond) = (after.coordinator, after.second)
    await after.control.setOnPlanModeWait { await afterCoordinator.activity(.recorded(.userInput, at: Date.distantFuture), of: afterSecond) }
    let late = await rotateNow(after)
    XCTAssertEqual(late?.lastRollback, .youTyped)
    XCTAssertEqual(late?.isWaitingAfterPlanMode, false)
    XCTAssertNil(late?.launchNote)
    let onAgain = await after.log.count(prefix: planWaitOn(after.second))
    XCTAssertEqual(onAgain, 1, "only its first rotation put the hold on it")
    let moved = await after.log.contains(planWaitOff(third(after)))
    XCTAssertTrue(moved, "the fresh session that ended keeps no hold")
  }

  // MARK: Dependents

  private func handoffRequests(_ fixture: RotationFixture) async -> Int {
    await fixture.control.writtenLines.filter { $0.contains("CORC-HANDOFF-BEGIN") }.count
  }

  /// ⟲ Mutant: a live sub-agent not holding the handoff request. A forced rotation waits on its banner, in its words, and types nothing.
  func testASubAgentThatRunsHoldsTheRotationInItsWords() async throws {
    let fixture = try await RotationFixture.make()
    let running = SessionDependents(subAgents: 1)
    let status = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: running))
    XCTAssertEqual(status.phase, .pending)
    XCTAssertEqual(status.wait, .subAgentsRunning(running))
    XCTAssertEqual(status.wait?.description, "1 sub-agent still runs — rotating ends it.")
    let writes = await handoffRequests(fixture)
    XCTAssertEqual(writes, 0)
    let gone = await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    XCTAssertNotEqual(gone.wait, .subAgentsRunning(running), "it ended, so the rotation goes on by itself")
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    let passes = await fixture.control.doubtPasses
    XCTAssertEqual(passes, 0, "nothing was passed")
  }

  /// ⟲ Mutant: `cantTell` passing automatically. It holds, says why, and nothing is typed until the owner's click.
  func testADoubtHoldsAndSaysWhy() async throws {
    let fixture = try await RotationFixture.make()
    let unclear = SessionDependents(unclearSubAgents: 1)
    let status = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: unclear))
    XCTAssertEqual(status.wait, .subAgentsRunning(unclear))
    XCTAssertEqual(status.wait?.description, "Corc can't tell whether a sub-agent of this session ended — rotating would end it.")
    let again = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: unclear))
    XCTAssertEqual(again.wait, .subAgentsRunning(unclear))
    let writes = await handoffRequests(fixture)
    XCTAssertEqual(writes, 0)
    let passes = await fixture.control.doubtPasses
    XCTAssertEqual(passes, 0)
  }

  /// ⟲ "Hold, one click sends" (Chase, 2026-11-03): Rotate Anyway is the one click. The request goes, with the pass.
  func testRotateAnywayIsTheOneClickOnADoubt() async throws {
    let fixture = try await RotationFixture.make()
    let unclear = SessionDependents(unclearSubAgents: 1)
    let observation = fixture.observation(fraction: 0.95, dependents: unclear)
    await fixture.coordinator.observe(observation)
    await fixture.coordinator.command(.rotateAnyway)
    await fixture.control.queueDependents([unclear, unclear, unclear])
    await fixture.coordinator.observe(observation)
    let ended = await fixture.runEnd()
    XCTAssertEqual(ended?.phase, .rotated)
    let passes = await fixture.control.doubtPasses
    XCTAssertEqual(passes, 1)
  }

  /// ⟲ The pass is for what the banner named: once a sub-agent is known to run, it asks again and types nothing.
  func testAPassOnADoubtPassesNoSubAgentKnownToRun() async throws {
    let fixture = try await RotationFixture.make()
    let unclear = SessionDependents(unclearSubAgents: 1)
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: unclear))
    await fixture.coordinator.command(.rotateAnyway)
    let running = SessionDependents(subAgents: 1)
    let status = await fixture.coordinator.observe(fixture.observation(fraction: 0.95, dependents: running))
    XCTAssertEqual(status.wait, .subAgentsRunning(running))
    let writes = await handoffRequests(fixture)
    XCTAssertEqual(writes, 0)
  }

  /// ⟲ The words read true for a doubt too: it didn't start, and no work is known to have started. Work that did start reads as it did.
  func testADoubtsWordsNameTheDoubt() {
    let unclear = SessionDependents(unclearSubAgents: 1)
    XCTAssertEqual(RotationRollback.dependentsStarted(unclear).description, "Corc can't tell whether a sub-agent of this session ended")
    XCTAssertEqual(
      RotationWait.dependentsKeepStarting(unclear).description,
      "Corc can't tell whether a sub-agent of this session ended, so rotation is paused. Click Try Again when it has.")
    let running = SessionDependents(subAgents: 1)
    XCTAssertEqual(RotationRollback.dependentsStarted(running).description, "1 sub-agent started during the handoff")
    XCTAssertEqual(
      RotationWait.dependentsKeepStarting(running).description,
      "New work keeps starting during the handoff (1 sub-agent), so rotation is paused. Click Try Again when it is done.")
  }

  /// ⟲ A doubt that came up during the run, at the look before the cutover: nothing is retired over it, and it goes back to the banner.
  func testADoubtAtTheCutoverLookStopsTheRun() async throws {
    let fixture = try await RotationFixture.make()
    await fixture.control.queueDependents([.none, SessionDependents(unclearSubAgents: 1)])
    await fixture.coordinator.observe(fixture.observation(fraction: 0.95))
    let status = await fixture.runEnd()
    XCTAssertEqual(status?.wait, .subAgentsRunning(SessionDependents(unclearSubAgents: 1)))
    XCTAssertEqual(status?.phase, .pending)
    let ends = await fixture.control.endedProcesses
    XCTAssertTrue(ends.isEmpty)
  }
}
