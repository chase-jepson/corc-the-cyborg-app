import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// CX8: what a rotation reads of a Codex pane. Records are the captured 0.164 ones (`Cx1Fixture`).
final class CodexRotationSignalsTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private static let thread = "00000000-0000-4000-8000-00000000c9a4"
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  // MARK: Dependents

  private func ledger() throws -> CodexSubAgentLedger {
    let item: [String: Any] = ["type": "SubAgentActivity", "id": "call_1", "kind": "started", "agent_thread_id": Self.thread]
    let line = try JSONSerialization.data(withJSONObject: ["type": "event_msg", "payload": ["type": "item_completed", "item": item]])
    return CodexSubAgentLedger().noting(CodexRolloutRecordParser.parse(line: line).subAgentLife, at: Self.t0)
  }

  private func turns(open: Bool) throws -> CodexSubAgentTurns {
    let stamp = "2027-01-15T08:00:10.000Z"
    let start = try JSONSerialization.data(withJSONObject: ["timestamp": stamp, "type": "event_msg", "payload": ["type": "task_started", "turn_id": "c", "root_turn_id": "c"]])
    let end = try JSONSerialization.data(withJSONObject: ["timestamp": "2027-01-15T08:00:20.000Z", "type": "event_msg", "payload": ["type": "task_complete", "turn_id": "c", "last_agent_message": "x"]])
    let started = CodexSubAgentTurns().noting(CodexRolloutRecordParser.parse(line: start))
    return open ? started : started.noting(CodexRolloutRecordParser.parse(line: end))
  }

  /// ⟲ Mutant: a live sub-agent no dependent. One with a turn of this launch open counts as a sub-agent that runs.
  func testASubAgentWithAnOpenTurnIsADependent() throws {
    let launched = Date(timeIntervalSince1970: 1_800_000_000 - 3600 * 24 * 365 * 4)
    let found = try ledger().dependents(launchedAt: launched, files: [Self.thread: .read(try turns(open: true))], readAt: Self.t0)
    XCTAssertEqual(found, SessionDependents(subAgents: 1))
    XCTAssertFalse(found.isOnlyUnclear)
  }

  /// ⟲ Mutant: `cantTell` passing automatically. One Corc has no word from is an unclear one, never none.
  func testASubAgentCorcCantTellOfIsAnUnclearDependent() throws {
    let found = try ledger().dependents(launchedAt: .distantPast, files: [:], readAt: nil)
    XCTAssertEqual(found, SessionDependents(unclearSubAgents: 1))
    XCTAssertTrue(found.isOnlyUnclear)
    XCTAssertEqual(CodexSubAgentLedger.unreadable.dependents(launchedAt: .distantPast, files: [:], readAt: nil), SessionDependents(unclearSubAgents: 1))
    XCTAssertEqual(CodexThreadWatch().following("/private/tmp/r.jsonl").subAgentDependents, SessionDependents(unclearSubAgents: 1), "an unscanned history can't say")
  }

  /// One whose own file says it ended holds nothing, and a session with none has none.
  func testASubAgentThatEndedIsNoDependent() throws {
    let read = Date(timeIntervalSince1970: 1_800_000_000 + 3600 * 24 * 365 * 4)
    let found = try ledger().dependents(launchedAt: .distantPast, files: [Self.thread: .read(try turns(open: false))], readAt: read)
    XCTAssertEqual(found, SessionDependents.none)
    XCTAssertEqual(CodexSubAgentLedger().dependents(launchedAt: .distantPast, files: [:], readAt: nil), SessionDependents.none)
  }

  /// The machine answers with them for Codex, and with none once the CLI is gone. A pass on a doubt doesn't pass one that runs.
  func testTheMachineNamesThemAndAPassCountsKinds() {
    let machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .seeingCodexSubAgents(.running, dependents: SessionDependents(subAgents: 2))
    XCTAssertEqual(machine.dependents, SessionDependents(subAgents: 2))
    let exited = machine.applying(AgentSignal(generation: 1, at: Self.t0, kind: .sessionEnded(reason: "exit")))
    XCTAssertEqual(exited.dependents, SessionDependents.none)

    XCTAssertTrue(SessionDependents(subAgents: 1).exceeds(SessionDependents(unclearSubAgents: 1)))
    XCTAssertFalse(SessionDependents(unclearSubAgents: 1).exceeds(SessionDependents(unclearSubAgents: 1)))
    XCTAssertTrue(SessionDependents(unclearSubAgents: 1).exceeds(nil))
    XCTAssertEqual(SessionDependents(subAgents: 1, unclearSubAgents: 2).withoutUnclear, SessionDependents(subAgents: 1))
  }

  // MARK: The verdict's rule 9, for a rotation (M3)

  private func verdict(_ kind: WriteKind, _ liveness: CodexSubAgentLiveness, isPassed: Bool = false) -> [InjectionHold] {
    AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .seeingCodexSubAgents(liveness)
      .injectionVerdict(
        for: kind, checkpoint: .beforeEnter, now: Self.t0,
        context: VerdictContext(writeGate: .allowed, terminal: TerminalModeTracker(), isSubAgentDoubtPassed: isPassed))
      .holds
  }

  /// ⟲ Mutants: a live sub-agent not holding the handoff request, and Continue passing. M3: both hold.
  func testARunningSubAgentHoldsTheHandoffRequestAndContinue() {
    for kind: WriteKind in [.handoffRequest, .continuePrompt] {
      XCTAssertTrue(verdict(kind, .running).contains(.codexSubAgentRunning), "\(kind)")
      XCTAssertTrue(verdict(kind, .running, isPassed: true).contains(.codexSubAgentRunning), "\(kind): a pass on a doubt passes no running one")
      XCTAssertTrue(verdict(kind, .checking, isPassed: true).contains(.codexSubAgentChecking), "\(kind)")
    }
  }

  /// ⟲ Mutants: `cantTell` passing with no click, and the click passing another write. The handoff request goes only on the owner's own pass.
  func testOnlyTheClickPassesTheDoubtAndOnlyForTheHandoffRequest() {
    XCTAssertTrue(verdict(.handoffRequest, .cantTell).contains(.codexSubAgentUnclear))
    XCTAssertFalse(verdict(.handoffRequest, .cantTell, isPassed: true).contains(.codexSubAgentUnclear))
    for kind: WriteKind in [.continuePrompt, .message, .limitContinue] {
      XCTAssertTrue(verdict(kind, .cantTell, isPassed: true).contains(.codexSubAgentUnclear), "\(kind)")
    }
  }

  /// ⟲ The pass is that rotation's alone: the hold's end takes it back.
  func testTheHoldsEndTakesThePassBack() {
    let holds = PaneAutomationHolds()
    let pane = UUID()
    XCTAssertFalse(holds.isSubAgentDoubtPassed(pane: pane))
    holds.setRotationHold(true, pane: pane)
    holds.passSubAgentDoubt(pane: pane)
    XCTAssertTrue(holds.isSubAgentDoubtPassed(pane: pane))
    holds.setRotationHold(false, pane: pane)
    XCTAssertFalse(holds.isSubAgentDoubtPassed(pane: pane))
  }

  // MARK: One rule (F1)

  /// ⟲ Mutant: the last look keeps a rule of its own. Each way the owner can leave a Codex pane: what the verdict's first check holds of the unsent input, the rotation's last look
  /// holds too, and the reverse. A start on the verdict that the look then stops would say the owner typed.
  func testTheVerdictAndTheLastLookAgree() throws {
    let start = Self.t0
    let settled = start.addingTimeInterval(30)
    let enter = { (m: AgentInputStateMachine) in m.recordingUserInput(at: start, isSubmitKey: true) }
    let typed = { (m: AgentInputStateMachine) in m.recordingUserInput(at: start, isSubmitKey: false, isTextEdit: true) }
    let otherKey = { (m: AgentInputStateMachine) in m.recordingUserInput(at: start, isSubmitKey: false) }
    let sideKey = { (m: AgentInputStateMachine) in
      m.recordingUserInput(at: start, isSubmitKey: false, codexLook: CodexOverlayLook(reading: .noOverlay, framesTaken: nil, framesInFlight: 0, isOnSideBox: true))
    }
    let idle = try turnEnded()
    let quiet = TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: start.addingTimeInterval(-60))
    let printing = TerminalModeTracker().feeding(Data("\u{1B}[?2004hx".utf8), at: settled)
    for (name, keys) in [("Enter", enter), ("typed", typed), ("other key", otherKey), ("side key", sideKey)] {
      for (lookName, box) in [("empty", ScreenEcho.Before.empty), ("notSeen", ScreenEcho.Before.notSeen)] {
        for (termName, terminal) in [("quiet", quiet), ("printing", printing)] {
          for at in [start.addingTimeInterval(0.5), settled] {
            let machine = keys(idle)
            let look = ClaudeBoxLook(box: box, at: at)
            let context = VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: look, codexScreen: .mainConversation)
            let holds = machine.injectionVerdict(for: .handoffRequest, checkpoint: .beforePaste, now: at, context: context).holds
            let verdictHolds = holds.contains { $0 == .unseenEnter || $0 == .userDraft || $0 == .userTyping }
            let lastLook = machine.unsentInput(now: at, seen: look, terminal: terminal)
            XCTAssertEqual(verdictHolds, lastLook != nil, "\(name), box \(lookName), \(termName), at \(at.timeIntervalSince(start)): \(holds) vs \(String(describing: lastLook))")
          }
        }
      }
    }
  }

  /// ⟲ F1 itself: an Enter no record took, on the idle box past its settle: nothing unsent. Without a look, or with one that isn't the box, it stands. With no quiet to go on, it stands.
  func testAnEnterOnTheIdleBoxLeavesNothingUnsent() throws {
    let start = Self.t0
    let machine = try turnEnded().recordingUserInput(at: start, isSubmitKey: true)
    let at = start.addingTimeInterval(30)
    let quiet = TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: start.addingTimeInterval(-60))
    XCTAssertNil(machine.unsentInput(now: at, seen: ClaudeBoxLook(box: .empty, at: at), terminal: quiet))
    XCTAssertEqual(machine.unsentInput(now: at, seen: ClaudeBoxLook(box: .notSeen, at: at), terminal: quiet), .unseenEnter)
    XCTAssertEqual(machine.unsentInput(now: at, seen: nil, terminal: quiet), .unseenEnter)
    XCTAssertEqual(machine.unsentInput(now: at, seen: ClaudeBoxLook(box: .empty, at: at), terminal: nil), .unseenEnter)
    XCTAssertEqual(machine.unsentInput(now: at, seen: ClaudeBoxLook(box: .empty, at: start.addingTimeInterval(1.5)), terminal: quiet), .unseenEnter, "its prompt may still come")
  }

  /// A Claude pane keeps its rule: an Enter stands on any look, and an erased draft goes.
  func testAClaudePaneKeepsItsRule() {
    let start = Self.t0
    let claude = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    let at = start.addingTimeInterval(30)
    let quiet = TerminalModeTracker().feeding(Data("\u{1B}[?2004h".utf8), at: start.addingTimeInterval(-60))
    let empty = ClaudeBoxLook(box: .empty, at: at)
    XCTAssertEqual(claude.recordingUserInput(at: start, isSubmitKey: true).unsentInput(now: at, seen: empty, terminal: quiet), .unseenEnter)
    XCTAssertNil(claude.recordingUserInput(at: start, isSubmitKey: false, isTextEdit: true).unsentInput(now: at, seen: empty))
    XCTAssertEqual(claude.recordingUserInput(at: start, isSubmitKey: false).unsentInput(now: at, seen: empty), .draft)
  }

  private func turnEnded() throws -> AgentInputStateMachine {
    let started = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
      .applying(AgentSignal(generation: 1, at: Self.t0.addingTimeInterval(-40), kind: .turnStarted(turnID: "t")))
    return started.applying(AgentSignal(generation: 1, at: Self.t0.addingTimeInterval(-30), kind: .turnEnded(TurnEnd(turnID: "t", replyHead: "x", replyLength: 1))))
  }

  // MARK: What the fresh session carries

  private func signals(_ lines: [Data], launchVersion: String? = "0.164.0") throws -> AgentPaneSignals {
    let folder = try TempFolder()
    folders.append(folder)
    let rollout = folder.url.appendingPathComponent("rollout.jsonl")
    try lines.map { $0 + Data([0x0A]) }.reduce(Data(), +).write(to: rollout)
    let spool = folder.url.appendingPathComponent("signals.jsonl")
    try Data().write(to: spool)
    return AgentPaneSignals(
      .init(
        agent: "agent-cx8", generation: 1, subscription: .codexPersonal, spoolPath: spool.path, launchedAt: .distantPast,
        launchVersion: launchVersion, expectsStatusLine: false)
    ).followingCLIFile(rollout.path).draining(now: Clock.at(9_999_999)).signals
  }

  /// ⟲ Mutant: carried effort dropped. The captured `turn_context` names the model and the effort.
  func testTheSessionSettingsComeFromTurnContext() throws {
    let read = try signals(try Cx1Fixture.records(session: "A"))
    XCTAssertEqual(read.codexSession.model, "gpt-6-luna")
    XCTAssertEqual(read.codexSession.effort, "low")
    XCTAssertEqual(read.codexSession.permissions, CodexPermissions(approvalPolicy: "on-request", sandboxMode: "workspace-write"))
    XCTAssertFalse(read.codexSession.isPlanMode)
  }

  private func record(_ payload: String) -> CodexSessionSettings? {
    CodexRolloutRecordParser.parse(line: Data(#"{"timestamp":"2027-01-15T08:00:10.000Z","type":"turn_context","payload":\#(payload)}"#.utf8)).turnContext
  }

  /// A session's first record, as a plain launch in a trusted folder writes it.
  private static let plainFirst =
    #"{"approval_policy":"on-request","sandbox_policy":{"type":"workspace-write","network_access":false,"exclude_tmpdir_env_var":false,"exclude_slash_tmp":false},"active_permission_profile":{"id":":workspace"}}"#

  /// What the session carries after `first` and then `payload`, read as the pane reads them.
  private func permissions(_ payload: String, after first: String = plainFirst) throws -> CodexPermissions? {
    let start = CodexSessionSettings().noting(try XCTUnwrap(record(first)))
    return start.noting(try XCTUnwrap(record(payload))).permissions
  }

  /// ⟲ Mutants: a word off the list carried, and details not noticed. Q119 by exact words, on 0.166.0's shapes (`rows/r04-perm.py`); anything else the session changed to stays behind, and says which.
  func testThePermissionModeCarriesByExactWordsOnly() throws {
    let plain = #"{"type":"workspace-write","network_access":false,"exclude_tmpdir_env_var":false,"exclude_slash_tmp":false}"#
    XCTAssertEqual(
      try permissions(#"{"approval_policy":"on-request","sandbox_policy":\#(plain)}"#),
      CodexPermissions(approvalPolicy: "on-request", sandboxMode: "workspace-write"))
    XCTAssertEqual(
      try permissions(#"{"approval_policy":"never","sandbox_policy":{"type":"danger-full-access"}}"#),
      CodexPermissions(approvalPolicy: "never", sandboxMode: "danger-full-access"))
    XCTAssertEqual(
      try permissions(#"{"approval_policy":"on-request","sandbox_policy":{"type":"read-only"}}"#),
      CodexPermissions(approvalPolicy: "on-request", sandboxMode: "read-only"))
    for word in ["untrusted", "on-failure", "on-request ", "NEVER", ""] {
      XCTAssertEqual(
        try permissions(#"{"approval_policy":"\#(word)","sandbox_policy":{"type":"read-only"}}"#),
        CodexPermissions(sandboxMode: "read-only", leftBehind: [.approval]), word)
    }
    XCTAssertEqual(
      try permissions(#"{"approval_policy":{"granular":{"sandbox_approval":false}},"sandbox_policy":\#(plain)}"#),
      CodexPermissions(sandboxMode: "workspace-write", leftBehind: [.approval]), "an object")
    XCTAssertEqual(
      try permissions(#"{"approval_policy":"never","sandbox_policy":{"type":"external-sandbox"}}"#),
      CodexPermissions(approvalPolicy: "never", leftBehind: [.sandbox]))
    XCTAssertEqual(
      try permissions(#"{"approval_policy":"never","sandbox_policy":"workspace-write"}"#),
      CodexPermissions(approvalPolicy: "never", leftBehind: [.sandbox]), "no object, no word")
    XCTAssertNil(record(#"{"model":"m"}"#)?.permissions, "it says neither")
  }

  /// ⟲ Mutant: every value left behind says so. A value still as the session's first record said it starts the fresh session the same way: nothing to say. That silences a plain folder's
  /// `granular` at every rotation, and extra folders the owner's settings name.
  func testAValueTheSessionNeverChangedSaysNothing() throws {
    let granular = #"{"approval_policy":{"granular":{"sandbox_approval":false,"mcp_elicitations":true}},"sandbox_policy":{"type":"workspace-write"}}"#
    XCTAssertEqual(try permissions(granular, after: granular), CodexPermissions(sandboxMode: "workspace-write"), "a plain folder")
    let roots = #"{"approval_policy":"on-request","sandbox_policy":{"type":"workspace-write","writable_roots":["/private/tmp/x"],"network_access":true}}"#
    XCTAssertEqual(try permissions(roots, after: roots), CodexPermissions(approvalPolicy: "on-request", sandboxMode: "workspace-write"), "the owner's settings")
    let external = #"{"approval_policy":"on-request","sandbox_policy":{"type":"external-sandbox"}}"#
    XCTAssertEqual(try permissions(external, after: external), CodexPermissions(approvalPolicy: "on-request"))
    let named = #"{"approval_policy":"on-request","sandbox_policy":{"type":"read-only"},"active_permission_profile":{"id":"mine"}}"#
    XCTAssertEqual(try permissions(named, after: named), CodexPermissions(approvalPolicy: "on-request"), "the profile comes from the owner's settings")
    XCTAssertEqual(
      try XCTUnwrap(record(granular)).permissions, CodexPermissions(sandboxMode: "workspace-write"), "a session's first record says nothing by itself")
  }

  /// ⟲ Changed and changed back: as it started, so nothing to say. And the first stays the first: a later record is no new baseline.
  func testTheFirstRecordStaysTheBaseline() throws {
    let granular = #"{"approval_policy":{"granular":{"sandbox_approval":false}},"sandbox_policy":{"type":"workspace-write"}}"#
    let start = CodexSessionSettings().noting(try XCTUnwrap(record(Self.plainFirst)))
    let changed = start.noting(try XCTUnwrap(record(granular)))
    XCTAssertEqual(changed.permissions?.leftBehind, [.approval])
    XCTAssertEqual(changed.noting(try XCTUnwrap(record(granular))).permissions?.leftBehind, [.approval], "still not as it started")
    XCTAssertEqual(changed.noting(try XCTUnwrap(record(Self.plainFirst))).permissions?.leftBehind, [])
  }

  /// ⟲ Mutant: a word dropped when unchanged. It goes on, though it never changed here: this session may hold it only because the one before passed it on, and the next would lose it.
  func testAnUnchangedWordStillCarries() throws {
    let never = #"{"approval_policy":"never","sandbox_policy":{"type":"read-only"}}"#
    XCTAssertEqual(try permissions(never, after: never), CodexPermissions(approvalPolicy: "never", sandboxMode: "read-only"))
  }

  /// ⟲ Mutant: every profile says so. A profile of the owner's own name the session changed to stays behind. A built-in is the sandbox's word by another name.
  func testOnlyANamedProfileTheSessionChangedToSaysSo() throws {
    let on = #""approval_policy":"on-request","sandbox_policy":{"type":"workspace-write","network_access":false,"exclude_tmpdir_env_var":false,"exclude_slash_tmp":false}"#
    XCTAssertEqual(try permissions("{\(on),\"active_permission_profile\":{\"id\":\"mine\"}}")?.leftBehind, [.namedProfile])
    XCTAssertEqual(try permissions("{\(on),\"active_permission_profile\":{\"id\":\":read-only\"}}")?.leftBehind, [])
    XCTAssertEqual(try permissions("{\(on),\"active_permission_profile\":null}")?.leftBehind, [])
  }

  /// ⟲ R5, mutants: a record with one word dropping the other, and the profile not kept. Each field keeps its own last word: `read-only`, then a record that says only the approval, must not
  /// lose `read-only`, or the fresh session runs wider. It is what the struct's comment promises.
  func testEachFieldKeepsItsOwnLastWord() throws {
    let readOnly = #"{"approval_policy":"on-request","sandbox_policy":{"type":"read-only"}}"#
    let approvalOnly = try XCTUnwrap(record(#"{"approval_policy":"never"}"#))
    let sandboxOnly = try XCTUnwrap(record(#"{"sandbox_policy":{"type":"workspace-write"}}"#))
    let start = CodexSessionSettings().noting(try XCTUnwrap(record(readOnly)))
    let never = start.noting(approvalOnly)
    XCTAssertEqual(never.permissions, CodexPermissions(approvalPolicy: "never", sandboxMode: "read-only"))
    XCTAssertEqual(never.noting(sandboxOnly).permissions, CodexPermissions(approvalPolicy: "never", sandboxMode: "workspace-write"))
    let narrow = #"{"approval_policy":"on-request","sandbox_policy":{"type":"workspace-write"},"active_permission_profile":{"id":"cx8narrow"}}"#
    let named = CodexSessionSettings().noting(try XCTUnwrap(record(narrow))).noting(approvalOnly)
    XCTAssertEqual(named.permissions, CodexPermissions(approvalPolicy: "never"), "the profile stands: still no sandbox word")
  }

  /// ⟲ R5, mutant: the first record's silence read as a change. A field the first record didn't say takes its first word from the record that does, so that word is no change.
  func testAFieldsFirstWordIsItsBaseline() throws {
    let approvalOnly = try XCTUnwrap(record(#"{"approval_policy":"on-request"}"#))
    let roots = try XCTUnwrap(record(#"{"sandbox_policy":{"type":"workspace-write","writable_roots":["/private/tmp/x"]}}"#))
    let read = CodexSessionSettings().noting(approvalOnly).noting(roots)
    XCTAssertEqual(read.permissions, CodexPermissions(approvalPolicy: "on-request", sandboxMode: "workspace-write"))
  }

  /// ⟲ R3, mutants: a named profile keeping the sandbox word, and every profile losing it. The word replaces the profile (`rows/r06-profile.py`, on 0.166.0's own record): the fresh session would
  /// write where this one can't. With no word it gets the profile from the owner's settings, with nothing to say. One the session changed to says so, with no second note about its details.
  func testANamedProfilePassesNoSandboxWord() throws {
    let policy = #""sandbox_policy":{"type":"workspace-write","writable_roots":["/private/tmp/x"],"network_access":false,"exclude_tmpdir_env_var":true,"exclude_slash_tmp":true}"#
    let narrow = #"{"approval_policy":"on-request",\#(policy),"active_permission_profile":{"id":"cx8narrow"}}"#
    XCTAssertEqual(try permissions(narrow, after: narrow), CodexPermissions(approvalPolicy: "on-request"))
    XCTAssertEqual(try XCTUnwrap(record(narrow)).permissions, CodexPermissions(approvalPolicy: "on-request"), "as a session's first record")
    XCTAssertEqual(try permissions(narrow), CodexPermissions(approvalPolicy: "on-request", leftBehind: [.namedProfile]))
    XCTAssertEqual(try permissions(Self.plainFirst), CodexPermissions(approvalPolicy: "on-request", sandboxMode: "workspace-write"), "a built-in is the word by another name")
    XCTAssertEqual(try permissions(Self.plainFirst, after: narrow), CodexPermissions(approvalPolicy: "on-request", sandboxMode: "workspace-write"), "the session left the profile")
  }

  // MARK: Plan mode

  /// ⟲ Mutants: the mode not read, and a Plan turn sticking for good. The captured life (`rows/r05-plan.py`, 0.166.0): default, `/plan`, Shift-Tab back. The newest turn decides.
  /// A Plan turn's effort is Plan's own (`medium` here), so the session's stays what it was.
  func testPlanModeComesFromTheNewestTurnContext() throws {
    let lines = try Cx8Fixture.records(session: "P")
    let contexts = lines.indices.filter { String(decoding: lines[$0], as: UTF8.self).contains(#""type": "turn_context""#) }
    XCTAssertEqual(contexts.count, 3)
    let first = try signals(Array(lines[...contexts[0]])).codexSession
    XCTAssertFalse(first.isPlanMode)
    XCTAssertEqual(first.effort, "low")
    let plan = try signals(Array(lines[...contexts[1]])).codexSession
    XCTAssertTrue(plan.isPlanMode)
    XCTAssertEqual(plan.effort, "low", "Plan's own effort isn't the session's")
    let back = try signals(lines).codexSession
    XCTAssertFalse(back.isPlanMode)
    XCTAssertEqual(back.effort, "low")
  }

  /// A record with no word for the mode keeps the last word. Only Plan is Plan: `default`, and the aliases Codex keeps for it, aren't.
  func testARecordWithNoModeKeepsTheLastWord() throws {
    let plan = CodexSessionSettings().noting(try XCTUnwrap(record(#"{"collaboration_mode":{"mode":"plan"}}"#)))
    XCTAssertTrue(plan.isPlanMode)
    XCTAssertTrue(plan.noting(try XCTUnwrap(record(#"{"model":"m"}"#))).isPlanMode)
    XCTAssertFalse(plan.noting(try XCTUnwrap(record(#"{"collaboration_mode":{"mode":"default"}}"#))).isPlanMode)
    XCTAssertFalse(CodexSessionSettings().noting(try XCTUnwrap(record(#"{"collaboration_mode":{"mode":"code"}}"#))).isPlanMode)
  }

  /// ⟲ What one word can't say stays behind, the word still carries. The captured shape with an extra folder and network on.
  func testExtraSandboxSettingsStayBehind() throws {
    let word = "workspace-write"
    for extra in [
      #""writable_roots":["/private/tmp/corc-cx/cx8/extra-root"]"#, #""network_access":true"#, #""exclude_tmpdir_env_var":true"#, #""exclude_slash_tmp":true"#,
    ] {
      XCTAssertEqual(
        try permissions(#"{"approval_policy":"never","sandbox_policy":{"type":"\#(word)",\#(extra)}}"#),
        CodexPermissions(approvalPolicy: "never", sandboxMode: word, leftBehind: [.sandboxDetails]), extra)
    }
    XCTAssertEqual(
      try permissions(#"{"approval_policy":"never","sandbox_policy":{"type":"\#(word)","writable_roots":[]}}"#),
      CodexPermissions(approvalPolicy: "never", sandboxMode: word))
  }

  /// The newest wins; a record with no word for one keeps the last word.
  func testTheNewestTurnContextWins() throws {
    func line(_ payload: String) -> Data { Data(#"{"timestamp":"2027-01-15T08:00:10.000Z","type":"turn_context","payload":\#(payload)}"#.utf8) }
    let read = try signals([line(#"{"model":"gpt-6-luna","effort":"low"}"#), line(#"{"model":"gpt-6-sol","effort":"high"}"#), line(#"{"model":"","effort":null}"#)])
    XCTAssertEqual(read.codexSession, CodexSessionSettings(model: "gpt-6-sol", effort: "high"))
    XCTAssertEqual(CodexRolloutRecordParser.parse(line: line(#"{"model":"m"}"#)).record, .other(type: "turn_context"), "it says nothing of the turn's life")
  }

  // MARK: The fresh session's Continue

  /// The kickoff turn's records prove the contract (CX6's `.pending` rule): while it runs, this generation's gate waits, and once it ended a
  /// typed Continue is allowed. Replayed from the captured kickoff run (`-- <prompt>`, session K1).
  func testAFreshSessionsKickoffTurnClearsThePendingRule() throws {
    let all = try Cx1Fixture.records(session: "K1")
    let support = SignalSupport(isCodexWriteEnabled: true)
    let endIndex = try XCTUnwrap(all.firstIndex { String(decoding: $0, as: UTF8.self).contains("task_complete") })
    let running = try signals(Array(all[..<endIndex]))
    guard case .paused(.selfCheckWaiting) = running.writeGate(support) else {
      return XCTFail("a running first turn's self-check holds a second write: \(running.writeGate(support))")
    }
    let ended = try signals(all)
    XCTAssertEqual(ended.selfCheck.result, .passed)
    XCTAssertEqual(ended.writeGate(support), .allowed)
    let verdict = ended.machine.injectionVerdict(
      for: .continuePrompt, checkpoint: .beforeEnter, now: Clock.at(9_999_999),
      context: VerdictContext(writeGate: ended.writeGate(support), terminal: TerminalModeTracker(), codexScreen: .mainConversation))
    XCTAssertFalse(verdict.holds.contains(.firstTurnPending), "\(verdict.holds)")
    XCTAssertFalse(verdict.holds.contains { if case .writesPaused = $0 { true } else { false } }, "\(verdict.holds)")
  }
}
