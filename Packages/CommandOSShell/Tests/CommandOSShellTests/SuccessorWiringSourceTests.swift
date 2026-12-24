import Foundation
import XCTest

/// The App has no test target: pins of the successor wiring (core-three I1c). The logic is tested in
/// its packages (OrchestrationCore `SuccessorStaging`, `SuccessorAdoption`, `AgentPaneProcesses`;
/// TerminalTheming `StagedPaneTerminal`; CommandOSShell `TrackedProcessTree`; WorktreeCore
/// `WorktreeLocker.handOver`); these pin that `AgentLauncher` uses it. Comments are removed first.
final class SuccessorWiringSourceTests: XCTestCase {
  private static let orchestration = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Orchestration")

  private static func code(_ file: String) throws -> String {
    ToolbarSourcePin.withoutComments(
      try String(contentsOf: orchestration.appendingPathComponent(file), encoding: .utf8))
  }

  private static var launcher: String { get throws { try code("AgentLauncher.swift") } }
  private static var successor: String { get throws { try code("AgentLauncher+Successor.swift") } }
  /// The Own copy's lock while its agent runs, split out of `AgentLauncher.swift` (review-i1c).
  private static var ownCopyLock: String { get throws { try code("AgentLauncher+OwnCopyLock.swift") } }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  private static func assertOrder(_ first: String, _ second: String, in body: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let a = try XCTUnwrap(body.range(of: first), "no \(first)", file: file, line: line)
    let b = try XCTUnwrap(body.range(of: second), "no \(second)", file: file, line: line)
    XCTAssertTrue(a.lowerBound < b.lowerBound, "\(first) must come before \(second)", file: file, line: line)
  }

  // MARK: I22 — hidden until adopt

  /// ⟲ Every agent-pane listing the grid, the waiting alerts, the attention dots and the Agents sheet
  /// read goes through `paneCollection`, which skips a staged successor; none reads the registry.
  func testEveryPaneListingSkipsTheStagedSuccessors() throws {
    let launcher = try Self.launcher
    for marker in [
      "public func panes(projectID: String) -> [SessionPane]", "public var allPanes: [SessionPane]",
      "public var activeSessionIDs: Set<UUID>", "public func pane(_ id: UUID) -> SessionPane?",
      "private var livePaneIDs: Set<UUID>",
    ] {
      let body = try Self.body(after: marker, in: launcher)
      XCTAssertTrue(body.contains("paneCollection."), "\(marker) skips no staged pane")
      XCTAssertFalse(body.contains("registry."), "\(marker) reads the registry itself")
    }
  }

  /// ⟲ review-i1c B5: the members `AgentLauncher+Successor` (and the split of `AgentLauncher.swift`)
  /// needed widened to internal stay the launcher's own: no App file outside `AgentLauncher*.swift` reads
  /// them, so nothing can list a staged pane from the registry or the tracker behind `paneCollection`'s
  /// back.
  func testNoAppFileOutsideTheLauncherReadsItsInternals() throws {
    let sources = Self.orchestration.deletingLastPathComponent()
    let members = [
      "registry", "resolver", "tracker", "descriptorStore", "worktreeLocker", "descriptorQueue", "launchEnvironment",
      "cellReplacements", "nameReservations", "automation", "staging", "paneCollection", "processes", "retiringPanes",
      "replayGate", "stagedReaders",
      // Widened when `AgentLauncher.swift` was split into its extension files (review-i1c).
      "toolchain", "reservations", "codexLookupQueue", "exitCheckQueue", "lock", "unlock", "unlockAfterExit",
      "persistDescriptor", "saveDescriptor", "forgetDescriptor", "scheduleCodexResumeCheck", "scheduleCodexForkWatch",
      "scheduleCodexBinding", "codexFolderMetas", "codexClaims",
    ].joined(separator: "|")
    let access = try NSRegularExpression(pattern: #"\b(agentLauncher|launcher)\??\.("# + members + #")\b"#)
    let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
      .compactMap { $0 as? URL }
      .filter { $0.pathExtension == "swift" && !$0.lastPathComponent.hasPrefix("AgentLauncher") }
    XCTAssertGreaterThan(files.count, 50, "the App's sources were not found")
    for file in files {
      let code = ToolbarSourcePin.withoutComments(try String(contentsOf: file, encoding: .utf8))
      let found = access.firstMatch(in: code, range: NSRange(code.startIndex..., in: code))
      XCTAssertNil(found, "\(file.lastPathComponent) reads the launcher's internals")
    }
  }

  /// ⟲ The successor is staged before it is registered, and its launch never records it in the
  /// tracker, the saved sessions or the journal: adopt does (A6b). Its number is only HELD (fix 2).
  func testTheSuccessorLaunchStagesFirstAndRecordsNothing() throws {
    let successor = try Self.successor
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    try Self.assertOrder("try staging.stage(", "try startStaged(", in: launch)
    let start = try Self.body(after: "private func startStaged(", in: successor)
    for forbidden in [
      "tracker.record(", "persistDescriptor(", "saveDescriptor(", "SuccessorAdoption.save(", "rebuildAndSave(",
      "recordGenerationStart(", "recordLaunch(", "cellReplacements.",
    ] {
      XCTAssertFalse(launch.contains(forbidden) || start.contains(forbidden), "the staged launch calls \(forbidden)")
    }
  }

  /// ⟲ review-i1c fix 2: a staged successor holds its number in the launcher's name reservations, from
  /// before it is staged until it is recorded at adopt or discarded (a failed start releases it too), so
  /// a launch of its kind meanwhile takes another number.
  func testAStagedSuccessorHoldsItsNumberUntilAdoptOrDiscard() throws {
    let successor = try Self.successor
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    try Self.assertOrder("SuccessorAdoption.reserveOrdinal(", "try staging.stage(", in: launch)
    XCTAssertTrue(launch.contains("in: nameReservations)"))
    try Self.assertOrder("try startStaged(", "nameReservations.release(paneID)", in: launch)
    let show = try Self.body(after: "private func show(", in: successor)
    try Self.assertOrder("tracker.record(record)", "nameReservations.release(record.id)", in: show)
    let discard = try Self.body(after: "public func discard(_ paneID: UUID, sparing: [ProcessStartIdentity]) async -> Bool", in: successor)
    XCTAssertTrue(discard.contains("nameReservations.release(paneID)"))
  }

  // MARK: A7, A6a — the kickoff and the headless terminal

  /// ⟲ The kickoff is the argv prompt: it goes to the launch arguments, and the only write into the
  /// staged pane is the headless terminal's cursor report. The pane starts at its predecessor's size,
  /// with the headless terminal as its reader — never hidden first, so the view's attach replays it all.
  func testTheKickoffIsTheArgvPromptAndOnlyTheCursorReportIsWritten() throws {
    let start = try Self.body(after: "private func startStaged(", in: try Self.successor)
    XCTAssertTrue(start.contains("launchDirectory: record.launchDirectory, kickoff: kickoff,"), "the kickoff is not the argv prompt")
    XCTAssertTrue(start.contains("automation: arguments, permissionMode: permissionMode, codexEffort: effort, codexPermissions: codexPermissions)"))
    // Its only write is the headless terminal's answer, through the pane's bounded query-answer path —
    // never a write of automation text (I1b's single-writer rule).
    XCTAssertFalse(start.contains(".write("), "a write into the staged pane")
    XCTAssertEqual(start.components(separatedBy: ".answerCursorPosition(").count - 1, 1)
    XCTAssertTrue(
      start.contains("try? pane?.answerCursorPosition(row: row, column: column, within: Self.answerWriteSeconds)"),
      "an unbounded answer")
    XCTAssertTrue(start.contains("answersCursorPosition: isCodex"), "only a Codex pane gets its cursor report")
    XCTAssertTrue(start.contains("pane.focus(sink: terminal.feed)"))
    XCTAssertFalse(start.contains(".hide()"), "a hidden pane would replay only what came after")
    // At the cell's size from its spawn, never a resize after (review-i1c B6).
    XCTAssertEqual(start.components(separatedBy: "size: cell)").count - 1, 2, "both creates take the cell's size")
    XCTAssertFalse(start.contains("pane.resize("))
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: try Self.successor)
    XCTAssertTrue(launch.contains("let size = predecessorPane.session.windowSize()"), "not at the cell's size")
    XCTAssertTrue(launch.contains("record, sessionID: sessionID, kickoff: request.kickoff, lineage: lineage, size: size,"))
  }

  // MARK: Adopt — I28 seam, A23, the cell swap

  /// ⟲ I28 (corc4's ruling): adopt stops the staged pane's headless terminal and takes its bound in one
  /// step, then tells the views that bound, all before the successor shows. The terminal is registered
  /// for that stop before it reads anything, and a discard stops it too.
  func testAdoptStopsTheHeadlessTerminalThenPassesItsBoundBeforeTheShow() throws {
    let successor = try Self.successor
    let adopt = try Self.body(after: "public func adopt(_ successor: SuccessorHandle", in: successor)
    try Self.assertOrder("if let bound = stopStagedReader(of: record.id)", "replay.dropQueryAnswersInFirstReplay(of: record.id, throughSequence: bound)", in: adopt)
    try Self.assertOrder("replay.dropQueryAnswersInFirstReplay(of: record.id, throughSequence: bound)", "await MainActor.run", in: adopt)
    let stop = try Self.body(after: "private func stopStagedReader(of paneID: UUID) -> UInt64?", in: successor)
    try Self.assertOrder("$0.removeValue(forKey: paneID)", "return stop?()", in: stop)
    let start = try Self.body(after: "private func startStaged(", in: successor)
    try Self.assertOrder("stagedReaders.update { $0[record.id] = terminal.stop }", "pane.focus(sink: terminal.feed)", in: start)
    let discard = try Self.body(after: "public func discard(_ paneID: UUID, sparing: [ProcessStartIdentity]) async -> Bool", in: successor)
    XCTAssertTrue(discard.contains("_ = stopStagedReader(of: paneID)"))
  }

  /// ⟲ corc4's addition to review-i1c: with no view seam wired, a successor never starts (the rotation
  /// rolls back cleanly before anything runs), and an adopt whose staged terminal read frames refuses
  /// before it shows the pane — so no build answers startup queries twice (I28).
  func testNoSuccessorIsShownWithoutTheReplaySeam() throws {
    let successor = try Self.successor
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    try Self.assertOrder("guard canLaunchSuccessor else { throw SuccessorLaunchError.noReplaySeam }", "try staging.stage(", in: launch)
    // review-i1c N-B: adopt asks first of all — before it saves the entry or stops the staged terminal.
    let adopt = try Self.body(after: "public func adopt(_ successor: SuccessorHandle", in: successor)
    let first = adopt.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    XCTAssertEqual(first, "guard let replay = replayGate.value else { return .refused(Self.noReplaySeamReason) }")
    try Self.assertOrder("guard let replay = replayGate.value", "saveAdopted(", in: adopt)
    try Self.assertOrder("guard let replay = replayGate.value", "stopStagedReader(", in: adopt)
    // review-i1c N-D: F3's availability asks the same thing.
    let can = try Self.body(after: "var canLaunchSuccessor: Bool", in: successor)
    XCTAssertEqual(can.trimmingCharacters(in: .whitespacesAndNewlines), "replayGate.value != nil")
  }

  /// ⟲ review-i1c N-B: a hidden successor's conversation is live for an in-run Relaunch — through
  /// `liveConversationIDs`, which `liveDescriptorIDs` takes too — so none resumes a conversation a hidden
  /// successor is writing.
  func testAHiddenSuccessorsConversationIsLiveForARelaunch() throws {
    let launcher = try Self.launcher
    let conversations = try Self.body(after: "public var liveConversationIDs: Set<String>", in: launcher)
    try Self.assertOrder("let staged = stagedConversationIDs", "tracker.allRecords", in: conversations)
    XCTAssertTrue(conversations.contains("return reserved.union(running).union(staged).union(stagedConversationIDs)"))
    let descriptors = try Self.body(after: "public func liveDescriptorIDs(", in: launcher)
    XCTAssertTrue(descriptors.contains("liveConversationIDs: liveConversationIDs"))
    let staged = try Self.body(after: "var stagedConversationIDs: Set<String>", in: try Self.successor)
    XCTAssertTrue(staged.contains("staging.all.compactMap { $0.record.conversation?.sessionID }"))
  }

  /// ⟲ review-i1c N-A (corc4's ruling: the Own-copy lock follows the agent): an exited pane's copy lock
  /// goes where `OwnCopyLockOnExit` says — to a live pane of its agent in the copy, else released — with
  /// the agent read before the pane is forgotten; a replaced predecessor's close finds the copy through
  /// its agent. Adopt's warning names where the lock is. The rule is decided when its task runs.
  func testTheCopyLockFollowsTheAgentWhenAPaneExits() throws {
    let launcher = try Self.launcher
    let ownCopyLock = try Self.ownCopyLock
    let unlock = try Self.body(after: "func unlockAfterExit(_ worktree: AgentWorktree, for id: UUID, agent: AgentID?, mayRelease: Bool = true)", in: ownCopyLock)
    // Decided inside the task, by OrchestrationCore's `carryOut` (I1c residual LOW), over the live panes
    // then; every hand-over's result is mapped, so one that did not move the lock is logged.
    XCTAssertTrue(unlock.contains("livePanes: { [weak self] in self?.liveCopyPanes ?? [] },"))
    XCTAssertTrue(
      unlock.contains("Task { await OwnCopyLockOnExit.carryOut(exitedPane: id, agent: agent, copyPath: worktree.path, steps: steps, mayRelease: mayRelease) }"))
    XCTAssertFalse(unlock.contains("OwnCopyLockOnExit.decide("), "decided before the task runs")
    XCTAssertTrue(unlock.contains("repositoryToplevel: worktree.repositoryToplevel, agentID: pane)"))
    XCTAssertTrue(unlock.contains("path: worktree.path, repositoryToplevel: worktree.repositoryToplevel, from: from, to: to)"))
    XCTAssertTrue(unlock.contains("return result == .lockedForNext ? .moved : .notMoved(\"\\(result)\")"))
    let check = try Self.body(after: "func scheduleExitCheck(_ id: UUID, worktree: AgentWorktree)", in: ownCopyLock)
    XCTAssertTrue(check.contains("unlockAfterExit(worktree, for: id, agent: agentOfPane(id))"))
    let close = try Self.body(after: "public func close(_ id: UUID)", in: launcher)
    try Self.assertOrder("let agent = agentOfPane(id)", "processes.forget(id)", in: close)
    XCTAssertTrue(close.contains("?? agent.flatMap { copy(ofAgent: $0, besides: id) }"))
    let handOver = try Self.body(after: "private func handOver(", in: try Self.successor)
    XCTAssertTrue(handOver.contains("return Self.lockWarning(result)"))
    let warning = try Self.body(after: "static func lockWarning(_ result: WorktreeLocker.HandOverResult) -> String?", in: try Self.successor)
    XCTAssertTrue(warning.contains("case .lockedForNext: nil"))
    XCTAssertEqual(warning.components(separatedBy: ": nil").count - 1, 1, "only a lock that moved goes unsaid")
    for result in [".lockedForPrevious", ".unlocked", ".unknown"] {
      let said = warning.range(of: "case \(result):\n      \"", options: [])
      XCTAssertNotNil(said, "no warning for \(result)")
    }
  }

  /// ⟲ review-i1c fix 1: the saved entry is rebuilt and saved in ONE queue block (one read of the file),
  /// BEFORE the show, then the show, then the Own copy's hand-over. B7, B2: a failed save or a lock that
  /// did not move comes back as the adopt's warning, the text a launch shows for a failed save.
  func testAdoptSavesOnceBeforeTheShowThenHandsTheCopyOver() throws {
    let successor = try Self.successor
    let adopt = try Self.body(after: "public func adopt(_ successor: SuccessorHandle", in: successor)
    try Self.assertOrder("saveAdopted(staged.record, rebuiltFrom: lineage", "await MainActor.run", in: adopt)
    try Self.assertOrder("await MainActor.run", "await handOver(worktree, from: staged.predecessorPaneID, to: record.id)", in: adopt)
    XCTAssertFalse(adopt.contains("descriptorStore."), "adopt reads or writes the saved sessions outside its one block")
    XCTAssertTrue(adopt.contains("let warnings = [saveWarning, lockWarning].compactMap"))
    XCTAssertTrue(adopt.contains("return .adopted(warning: warnings.isEmpty ? nil : warnings.joined(separator: \" \"))"))
    let save = try Self.body(after: "private func saveAdopted(", in: successor)
    XCTAssertEqual(save.components(separatedBy: "descriptorQueue.sync").count - 1, 1, "one queue block")
    XCTAssertTrue(save.contains("SuccessorAdoption.rebuildAndSave("))
    XCTAssertTrue(save.contains("let warning = Self.notSavedWarning(message(for: error))"))
    let handOver = try Self.body(after: "private func handOver(", in: successor)
    XCTAssertTrue(handOver.contains("worktreeLocker.handOver("))
    XCTAssertTrue(handOver.contains("return Self.lockedBySomeoneElseWarning"))
    XCTAssertTrue(handOver.contains("defer { scheduleExitCheck(successorPaneID, worktree: worktree) }"))
  }

  /// ⟲ The show is one main-actor step that takes the successor out of staging, marks the predecessor
  /// retiring, records it and swaps the cell.
  func testAdoptShowsAndSwapsInOneMainActorStep() throws {
    let successor = try Self.successor
    let show = try Self.body(after: "private func show(", in: successor)
    try Self.assertOrder("guard staging.take(record.id) != nil", "retiringPanes.update", in: show)
    try Self.assertOrder("retiringPanes.update", "cellReplacements.record(old: predecessorPaneID, new: record.id", in: show)
    // Nothing is recorded for a pane that a discard took out of staging first (review-i1c M33).
    try Self.assertOrder("guard staging.take(record.id) != nil", "tracker.record(record)", in: show)
    XCTAssertTrue(successor.contains("@MainActor\n  private func show("), "the show must be one main-actor step")
  }

  // MARK: A8, I19 — retire by signal

  /// ⟲ Retire, discard and the close of a replaced predecessor end processes by signal only (the
  /// tracked tree's SIGTERM, grace and sweep), and none of them writes to a pane.
  func testRetirementIsBySignalOnly() throws {
    let successor = try Self.successor
    let retire = try Self.body(after: "func retire(_ agent: AgentRef, sparing: [ProcessStartIdentity] = []) async -> TrackedProcessTree.EndReport", in: successor)
    // Never git (lane-mark13 item 1): retire leaves each direct child of the CLI with a `git` in its tree running.
    XCTAssertTrue(retire.contains("await processes.endReport(paneID, sparing: sparing, neverGit: .eachChild)"))
    // lane-mark14 item 6: a staged successor's end is a discard with the same sparing and the same git rule.
    XCTAssertTrue(retire.contains("await discard(staged.paneID, sparing: sparing)"), retire)
    let endHook = try Self.body(after: "func endHook(process: AgentProcessIdentity) async -> Bool", in: successor)
    // lane-mark16: through `AgentPaneProcesses.endHook`, `.wholeTree` (never a git), true only for a hook that still ran (the done note names it; OrchestrationCore pins both).
    XCTAssertEqual(endHook.trimmingCharacters(in: .whitespacesAndNewlines), "await processes.endHook(process: process)", "Rotate Anyway's end of a hook may stop a git")
    let discard = try Self.body(after: "public func discard(_ paneID: UUID, sparing: [ProcessStartIdentity]) async -> Bool", in: successor)
    XCTAssertTrue(discard.contains("guard wasStaged else { return true }"), "discard closes only a staged pane")
    XCTAssertTrue(discard.contains("await processes.end(paneID, sparing: sparing, neverGit: .eachChild, rootGitWait: 0)"), discard)
    // The launcher protocol's discard (a launch that fails, a run's own discard) is the same end, with nothing to spare.
    let plainDiscard = try Self.body(after: "public func discard(_ paneID: UUID) async -> Bool", in: successor)
    XCTAssertEqual(plainDiscard.trimmingCharacters(in: .whitespacesAndNewlines), "await discard(paneID, sparing: [])")
    // lane-mark14 items 3 and 6: a CLI left running for a `git` is closed only once it is not: its teardown would end that `git` with the CLI's group.
    try Self.assertOrder("guard processes.isRootRunning(ofPane: paneID) else {", "await processes.endKeepingGit(paneID)", in: discard)
    let keeping = try XCTUnwrap(discard.range(of: "Task.detached")).lowerBound
    try Self.assertOrder("await processes.endKeepingGit(paneID)", "pane.close()", in: String(discard[keeping...]))
    // review-i1c B1: out of staging and out of the registry in one main-actor step.
    try Self.assertOrder("let (wasStaged, pane) = await MainActor.run { unstage(paneID) }", "guard wasStaged", in: discard)
    XCTAssertFalse(discard.contains("staging.take(") || discard.contains("registry.detach("), "discard unstages off the main actor")
    let unstage = try Self.body(after: "private func unstage(_ paneID: UUID)", in: successor)
    try Self.assertOrder("guard staging.take(paneID) != nil else { return (false, nil) }", "registry.detach(paneID)", in: unstage)
    XCTAssertTrue(successor.contains("@MainActor\n  private func unstage("))
    let close = try Self.body(after: "public func close(_ id: UUID)", in: try Self.launcher)
    let retiring = try XCTUnwrap(close.range(of: "Task.detached")).lowerBound
    try Self.assertOrder("await processes.endKeepingGit(id)", "pane.close()", in: String(close[retiring...]))
    // lane-mark16 item 3 (review-mark6 R9 F3): the close's task waits for the held CLI's end, past the 15-minute line too, with no way out before `pane.close()`: it holds the
    // pane all that time, so the app's quit (which finds a detached pane only while something holds it) still reaches it. The copy's lock follows the agent before the wait.
    XCTAssertTrue(close.contains("await processes.endKeepingGit(id)\n      pane.close()"), close)
    XCTAssertTrue(discard.contains("await processes.endKeepingGit(paneID)\n      pane.close()"), discard)
    XCTAssertFalse(close.contains("guard await processes.endKeepingGit") || discard.contains("guard await processes.endKeepingGit"), "a close may stop before the CLI ends")
    try Self.assertOrder("unlockAfterExit(worktree, for: id, agent: agent, mayRelease: false)", "Task.detached", in: close)
    for body in [retire, discard, close] {
      XCTAssertFalse(body.contains(".write(") || body.contains(".send("), "a retirement writes to a pane")
    }
  }

  /// ⟲ The bridge's caller check answers the exact generation's tracked pane root.
  func testTheProcessDirectoryAnswersTheTrackedPaneRoot() throws {
    let adapter = try Self.code("AgentProcessDirectoryAdapter.swift")
    let paneRoot = try Self.body(after: "func paneRoot(of agent: AgentRef) async -> AgentProcessIdentity?", in: adapter)
    XCTAssertEqual(paneRoot.trimmingCharacters(in: .whitespacesAndNewlines), "processes.root(of: agent)")
    let start = try Self.body(after: "private func start(", in: try Self.launcher)
    // Right after the pane is created and recorded (corc4, on I1a's merge).
    try Self.assertOrder("tracker.record(record)\n    ", "trackProcess(of: id, agent: decision.identity.agent)", in: start)
    try Self.assertOrder("try registry.create(", "tracker.record(record)\n    ", in: start)
  }

  // MARK: On I1a's merged rules

  /// ⟲ review-i1a MED-5 with a staged successor: its agent is live in this process though no listing
  /// shows it, so a relaunch of the agent's saved entry meanwhile makes a new agent — never a second
  /// generation beside the hidden one.
  func testAStagedSuccessorsAgentIsLiveForARelaunchsDecision() throws {
    let live = try Self.body(after: "private var liveAgentIDs: Set<AgentID>", in: try Self.launcher)
    XCTAssertTrue(live.contains(".union(staging.all.map(\\.agent.agentID))"), "the staged successors' agents are not live")
    let decision = try Self.body(after: "private func relaunchDecision(", in: try Self.launcher)
    XCTAssertTrue(decision.contains("liveAgents: liveAgentIDs.union(launching)"))
  }

  /// ⟲ review-i1a MED-6 with a successor: its launch passes what the agent's lineage allows, so on a
  /// lineage that can't be used the kickoff is refused before anything starts.
  func testASuccessorLaunchPassesWhatItsLineageAllows() throws {
    let successor = try Self.successor
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    try Self.assertOrder("let lineage = SuccessorAdoption.lineageUse(", "try startStaged(", in: launch)
    XCTAssertTrue(launch.contains("kickoff: request.kickoff, lineage: lineage,"))
    let start = try Self.body(after: "private func startStaged(", in: successor)
    XCTAssertTrue(start.contains("kickoff: kickoff,\n        lineage: lineage, runsThroughCodexDaemon:"))
  }

  /// ⟲ The signals see a staged successor (its first turn confirms readiness) with its agent and account,
  /// though no listing shows it.
  func testTheSignalsSeeAStagedSuccessorWithItsAgentAndAccount() throws {
    let launcher = try Self.launcher
    let agent = try Self.body(after: "public func agent(of id: UUID) -> AgentRef?", in: launcher)
    XCTAssertTrue(agent.contains("?? staging.successor(id)?.agent"))
    let subscription = try Self.body(after: "public func subscription(of id: UUID) -> Subscription?", in: launcher)
    XCTAssertTrue(subscription.contains("?? staging.successor(id)?.record.subscription"))
    let panes = try Self.body(after: "var automationPanes: [AutomationPane]", in: try Self.successor)
    XCTAssertTrue(panes.contains("let staged = staging.all.compactMap"))
    XCTAssertTrue(panes.contains("return (shown + staged).map"), "the staged successors are not watched")
    XCTAssertTrue(panes.contains("subscription: record.subscription"))
  }

  // MARK: Integration with I1b

  /// ⟲ The replay seam is wired: the views' store conforms with I1b's nonisolated method, and the app
  /// hands it to the launcher right after the launcher is made — so `canLaunchSuccessor` is true in the
  /// app, and every adopted successor's first replay drops the answers its staged terminal gave (I28).
  func testTheReplaySeamIsWiredInTheApp() throws {
    // In the store's own file: the protocol inherits Sendable, which a class takes only in its own file.
    XCTAssertTrue(try Self.code("../Sessions/TerminalViewStore.swift").contains("extension TerminalViewStore: AdoptedSuccessorReplay {}"))
    XCTAssertFalse(try Self.successor.contains("extension TerminalViewStore: AdoptedSuccessorReplay"))
    let model = ToolbarSourcePin.withoutComments(
      try String(contentsOf: Self.orchestration.deletingLastPathComponent().appendingPathComponent("AppModel.swift"), encoding: .utf8))
    let wiring = try Self.body(after: "private func wireLaneConformers(startsBackgroundServices: Bool)", in: model)
    try Self.assertOrder("self.agentLauncher = agentLauncher", "agentLauncher.adoptedSuccessorReplay = TerminalViewStore.shared", in: wiring)
    try Self.assertOrder("agentLauncher.adoptedSuccessorReplay = TerminalViewStore.shared", "automation?.start()", in: wiring)
    let store = try Self.code("../Sessions/TerminalViewStore.swift")
    XCTAssertTrue(store.contains("nonisolated func dropQueryAnswersInFirstReplay(of id: UUID, throughSequence sequence: UInt64)"))
  }

  /// ⟲ I1b's signals find their panes through `automationPanes` — a hidden successor from its staging
  /// on, with its agent and account — so its first turn is read, and adopt keeps the same pane's monitor.
  /// No separate watch path remains.
  func testTheSignalsWatchThePanesAutomationWatches() throws {
    let service = try Self.code("Signals/AgentSignalsService.swift")
    let discover = try Self.body(after: "private func discoverPanes()", in: service)
    XCTAssertTrue(discover.contains("for watched in launcher.automationPanes {"))
    XCTAssertTrue(discover.contains("startWatching(watched.pane, agent: watched.agent, subscription: watched.subscription)"))
    XCTAssertFalse(discover.contains("allPanes"), "the signals skip a hidden successor")
    XCTAssertFalse(service.contains("pinned"), "a second watch path")
    XCTAssertFalse(service.contains("func unwatch(pane"), "a second watch path")
  }

  /// ⟲ review-i1b on c6c35589 (I7): adopt drops the predecessor from `automationPanes` before the grid's
  /// release takes its view, so the signals stop watching it first. They keep its input lock while the
  /// launcher retires it and clear it once that is done; its view's lock goes at the release. Which panes
  /// stop and which are gone for good is `PaneDepartures`' (review-f1 B3, tested in AgentSignalsCore).
  func testARetiringPaneKeepsItsInputLockUntilItIsEnded() throws {
    let service = try Self.code("Signals/AgentSignalsService.swift")
    let discover = try Self.body(after: "private func discoverPanes()", in: service)
    try Self.assertOrder(
      "let step = departures.look(watched: agents.keys, live: live, isRetiring: launcher.isRetiring)",
      "for id in step.stopped { stopWatching(id) }", in: discover)
    try Self.assertOrder("for id in step.stopped { stopWatching(id) }", "for id in step.gone { leave(id) }", in: discover)
    let stop = try Self.body(after: "private func stopWatching(_ id: UUID)", in: service)
    // Any case: the board's `.inputLock` banner is the lock too (review-hyg8 M7).
    XCTAssertNil(
      stop.range(of: "inputLock", options: .caseInsensitive), "a pane that left the list loses its lock while it retires")
    let leave = try Self.body(after: "private func leave(_ id: UUID)", in: service)
    XCTAssertEqual(leave.components(separatedBy: "InputLock").count - 1, 1)
    XCTAssertTrue(leave.contains("setInputLock(false, pane: id)"))
    XCTAssertTrue(try Self.body(after: "func isRetiring(_ paneID: UUID) -> Bool", in: Self.successor)
      .contains("retiringPanes.value.contains(paneID)"))
    let store = try Self.code("../Sessions/TerminalViewStore.swift")
    XCTAssertTrue(try Self.body(after: "func release(_ id: UUID)", in: store).contains("lockedPanes.remove(id)"))
  }

  /// ⟲ headed-89 U8: the kickoff names the folder the successor starts in, so the fresh session checks this project's processes alone. The launcher answers with the predecessor's own folder or
  /// Own copy, the one `launch` starts it in, and `PlainSuccessorLauncher` forwards it: a stub there would drop the folder from every kickoff.
  func testTheKickoffsFolderIsTheOneTheSuccessorStartsIn() throws {
    let successor = try Self.successor
    let folder = try Self.body(after: "public func launchFolder(replacing predecessor: AgentRef) async -> String?", in: successor)
    XCTAssertTrue(folder.contains("tracker.allRecords.first(where: { $0.agent == predecessor })?.launchDirectory"))
    let plain = try Self.code("Rotation/PlainSuccessorLauncher.swift")
    let forward = try Self.body(after: "func launchFolder(replacing predecessor: AgentRef) async -> String?", in: plain)
    XCTAssertTrue(forward.contains("await launcher.launchFolder(replacing: predecessor)"))
  }

  // MARK: C0b — Codex trust and the daemon route

  /// ⟲ C0b delta 9, review-cxw S4: a Codex successor in a folder the account's Codex does not trust, or one
  /// that would run without `--no-daemon`, is refused (`CodexSuccessorCheck`) — up front when the rotation
  /// asks (`launchRefusal`, forwarded by `PlainSuccessorLauncher`), and again by the launch itself before
  /// anything is staged (the backstop). Trust is read only, from `CodexProjectTrust`.
  func testACodexSuccessorInAnUntrustedFolderIsRefused() throws {
    let successor = try Self.successor
    let refusal = try Self.body(after: "public func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef)", in: successor)
    XCTAssertTrue(refusal.contains("await codexSuccessorRefusal(account: target.account, folder: record.launchDirectory)"))
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    try Self.assertOrder(
      "if let refusal = await codexSuccessorRefusal(account: account, folder: predecessor.launchDirectory) {",
      "try staging.stage(", in: launch)
    XCTAssertTrue(launch.contains("throw SuccessorLaunchError.codexRefused(refusal)"))
    // The rotation reaches the launcher through `PlainSuccessorLauncher`: it must forward the refusal,
    // or the protocol's default (no refusal) answers and the handoff request is typed first.
    let plain = try Self.code("Rotation/PlainSuccessorLauncher.swift")
    let forward = try Self.body(
      after: "func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String?", in: plain)
    XCTAssertTrue(forward.contains("await launcher.launchRefusal(for: target, replacing: predecessor)"))
    let check = try Self.body(
      after: "func codexSuccessorRefusal(account: Subscription, folder: String) async -> String?", in: try Self.launcher)
    // Off the caller's thread, with the reason that fits the folder (review-cx3 S1, L2).
    XCTAssertTrue(
      check.contains("folderRefusal = await CodexProjectTrust.refusal(folder: folder, codexHome: codexHome, usesProfile: usesProfile)"))
    // CX2: the check reads Corc's file as a layer only when the launch will load it, by the launch's own steps, off the
    // caller's thread.
    XCTAssertTrue(check.contains("let usesProfile = await OwnThread.run {"))
    XCTAssertTrue(check.contains("subscription: account, launchDirectory: folder, runsThroughCodexDaemon: !runsWithoutDaemon) ?? false"))
    XCTAssertTrue(check.contains("folderRefusal = CodexProjectTrust.notTrustedReason"), "no Codex home must refuse too")
    XCTAssertTrue(check.contains("folderRefusal: folderRefusal)"))
    // review-cxw S4: a Codex that would run without `--no-daemon` is refused too.
    XCTAssertTrue(check.contains("let runsWithoutDaemon = codexLaunchChoice(.new(sessionID: UUID()), route: nil).withoutDaemon"))
    XCTAssertTrue(check.contains("CodexSuccessorCheck.refusal(runsWithoutDaemon: runsWithoutDaemon, folderRefusal: folderRefusal)"))
  }

  /// ⟲ CT-78, review-f3 B2: a Claude successor in a folder the account's Claude never trusted is refused —
  /// up front when the rotation asks, and again by the launch before anything is staged — with "Open this
  /// folder once with <account> first." — or its own reason when the folder's own settings make Claude ask
  /// again, or the config can't be read for sure (fail closed).
  func testAClaudeSuccessorInAnUntrustedFolderIsRefused() throws {
    let successor = try Self.successor
    let refusal = try Self.body(after: "public func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef)", in: successor)
    XCTAssertTrue(refusal.contains("?? claudeSuccessorRefusal(account: target.account, folder: record.launchDirectory)"))
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    try Self.assertOrder(
      "if let refusal = claudeSuccessorRefusal(account: account, folder: predecessor.launchDirectory) {",
      "try staging.stage(", in: launch)
    XCTAssertTrue(launch.contains("throw SuccessorLaunchError.claudeRefused(refusal)"))
    let check = try Self.body(after: "func claudeSuccessorRefusal(account: Subscription, folder: String) -> String?", in: try Self.launcher)
    XCTAssertTrue(check.contains("let file = ClaudeProjectTrust.configFile(for: account, toolchain: toolchain, home: NSHomeDirectory())"))
    XCTAssertTrue(
      check.contains("return ClaudeProjectTrust.refusal(ClaudeProjectTrust.verdict(folder: folder, configFile: file), account: name)"))
  }

  /// ⟲ review-cx D2: the rotation asks whether the successor gets the message tools before its kickoff
  /// names a message. `PlainSuccessorLauncher` forwards the question (no protocol default); the launcher
  /// asks with the daemon route its staged launch takes; the planner answers by `prepareLaunch`'s steps.
  func testTheKickoffAsksWhetherTheSuccessorGetsTheMessageTools() throws {
    let plain = try Self.code("Rotation/PlainSuccessorLauncher.swift")
    let forward = try Self.body(
      after: "func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool", in: plain)
    XCTAssertTrue(forward.contains("await launcher.launchesWithMessageTools(for: target, replacing: predecessor)"))
    let ask = try Self.body(after: "public func launchesWithMessageTools(for target: RotationTarget", in: try Self.successor)
    XCTAssertTrue(ask.contains("let runsThroughCodexDaemon = isCodex && !(codexLaunch?.withoutDaemon ?? false)"))
    XCTAssertTrue(ask.contains("[launchDirectory = record.launchDirectory]"))
    XCTAssertTrue(
      ask.contains(
        "subscription: target.account, launchDirectory: launchDirectory, runsThroughCodexDaemon: runsThroughCodexDaemon)"))
    let planner = try Self.code("Automation/AgentAutomationLaunchPlanner.swift")
    let answer = try Self.body(after: "func launchesWithMessageTools(subscription: Subscription", in: planner)
    let prepare = try Self.body(after: "func prepareLaunch(", in: planner)
    for step in [
      "let version = launchVersion(provider)",
      "let versionGate = writeGate(provider, version: version)",
      "cliVersion: version,",
      "let readsServerCheck = settings.messagesEnabled && (provider == .claude || versionGate.isAllowed)",
      "? userServerCheck(",
      "CodexDaemonRoute.parts(parts, withoutDaemon: !runsThroughCodexDaemon)",
    ] {
      XCTAssertTrue(answer.contains(step), step)
      XCTAssertTrue(prepare.contains(step), "prepareLaunch changed: \(step)")
    }
    XCTAssertTrue(answer.contains("return routed.mcpServer"))
    XCTAssertFalse(answer.contains("makeAgentFolders"), "the question makes nothing")
    XCTAssertFalse(answer.contains("toolNotes["), "the question keeps nothing")
  }

  /// ⟲ review-f3b MF-2: the kickoff went by one answer about the tools; a staged launch whose prepared
  /// arguments carry no MCP server, though the kickoff expected one, never starts.
  func testALaunchWithoutTheToolsTheKickoffExpectsNeverStarts() throws {
    let successor = try Self.successor
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    XCTAssertTrue(launch.contains("expectsMessageTools: request.expectsMessageTools,"))
    XCTAssertTrue(launch.contains("permissionMode: request.permissionMode,"))
    let start = try Self.body(after: "private func startStaged(", in: successor)
    // K1: the launch carries the kickoff's one answer exactly — a mismatch either way never starts.
    let refusal =
      "if let mismatch = KickoffToolsMismatch.of(kickoffNamesTools: expectsMessageTools, launch: arguments.parts) {\n"
      + "      throw SuccessorLaunchError.messageToolsChanged(mismatch)\n    }"
    try Self.assertOrder("automation?.prepareLaunch(", refusal, in: start)
    try Self.assertOrder(refusal, "resolver.resolve(", in: start)
    XCTAssertFalse(start.contains("if expectsMessageTools, !arguments.parts.mcpServer"), "the one-way check is back")
  }

  /// ⟲ K1: the kickoff's question and every launch decision read the CLI's version through one rule —
  /// `AgentCLIChecks.launchVersion`, waiting only off the main thread — never a bare cache read, which a Claude that
  /// rewrote itself would answer "unknown". ⟲ K1c: a New Session's launch runs on a thread of its own, so it reads
  /// the version as it is now; its three call sites await it.
  func testEveryLaunchDecisionReadsTheVersionAsItIsNow() throws {
    let planner = try Self.code("Automation/AgentAutomationLaunchPlanner.swift")
    let read = try Self.body(after: "func launchVersion(_ provider: Provider) -> String?", in: planner)
    XCTAssertTrue(read.contains("return cliChecks.launchVersion(executablePath: path, mayWait: !Thread.isMainThread) {"))
    for decision in ["func prepareLaunch(", "func launchesWithMessageTools(subscription: Subscription"] {
      let body = try Self.body(after: decision, in: planner)
      XCTAssertTrue(body.contains("let version = launchVersion(provider)"), decision)
      XCTAssertFalse(body.contains("cachedVersion("), "\(decision) reads the cache")
    }
    let launch = try Self.body(
      after: "public func launch(\n    subscription: Subscription, model: String, project: ProjectContext\n  ) async throws",
      in: try Self.launcher)
    try Self.assertOrder("return try await OwnThread.run { [self] in", "try start(", in: launch)
    XCTAssertFalse(launch.contains("return try start("), "a New Session reads the cache")
    // review-kickoff MUST-1: a pane's signals start from the version its launch's gate read, never the cache again.
    let signals = try Self.code("Signals/AgentSignalsService.swift")
    XCTAssertFalse(signals.contains("cachedVersion("), "a pane's signals read the version cache again")
    XCTAssertTrue(
      try Self.body(after: "private func startWatching(", in: signals)
        .contains("launchVersion: hub.planner.launchedVersion(of: agent, provider: subscription.provider),"))
    let launched = try Self.body(after: "func launchedVersion(of agent: AgentRef, provider: Provider) -> String?", in: planner)
    XCTAssertTrue(launched.contains("if let facts = lock.withLock({ launches[agent] }) { return facts.cliVersion }"))
    XCTAssertTrue(try Self.body(after: "func prepareLaunch(", in: planner).contains("hasTeamHooks: parts.teamHooks, cliVersion: version)"))
    let lane = try Self.code("../Sessions/SessionsLane.swift")
    XCTAssertTrue(lane.contains("let outcome = try await agentLauncher.launch(subscription: subscription, model: model, project: project)"))
    let form = try Self.code("AgentLaunchView.swift")
    XCTAssertTrue(form.contains("let outcome = try await launcher.launch(subscription: subscription, model: model, project: project)"))
    let sheet = try Self.code("AgentSessionsView.swift")
    XCTAssertTrue(sheet.contains("outcome = try await launcher.launch(\n            subscription: ask.subscription,"))
  }

  /// ⟲ review-kickoff SHOULD-1: every Relaunch path hands the name its entry saved to the one naming step
  /// (`AgentName.reserve`, tested in OrchestrationCore), and none of them defaults it away.
  func testARelaunchKeepsTheNameItsEntrySaved() throws {
    let launcher = try Self.launcher
    XCTAssertTrue(try Self.body(after: "public func relaunch(_ id: UUID)", in: launcher).contains("nameModel: record.nameModel)"))
    XCTAssertTrue(
      try Self.body(after: "public func relaunch(descriptor saved: AgentSessionDescriptor)", in: launcher)
        .contains("nameModel: descriptor.nameModel, replacesCell: pane != nil)"))
    XCTAssertTrue(
      try Self.body(after: "public func resumeFromHistory(", in: launcher).contains("nameModel: saved.nameModel, asNewAgent: true)"))
    let resume = try Self.body(after: "private func resume(", in: launcher)
    XCTAssertTrue(resume.contains("nameModel: nameModel, replacesCell: replacesCell, isRelaunch: !asNewAgent)"))
    let resumed = try Self.body(after: "private func startResumed(", in: launcher)
    XCTAssertEqual(resumed.components(separatedBy: "preferredOrdinal: nameOrdinal, nameModel: nameModel,").count - 1, 2)
    let start = try Self.body(after: "private func start(", in: launcher)
    XCTAssertTrue(start.contains("id, subscription: subscription, model: model, nameModel: nameModel, projectID: project.id,"))
    XCTAssertTrue(start.contains("nameOrdinal: name.ordinal,"))
    XCTAssertTrue(start.contains("nameModel: name.nameModel)"))
    XCTAssertFalse(launcher.contains("nameModel: String? = nil"), "a pass-through may drop the name silently")
  }

  /// ⟲ review-kickoff LOW-3: each launch's kind decides how long its launch lookups may take — a New Session none
  /// (corc4's B9 rule, as on the main thread), every other start its bound — and the kickoff's question reads them as
  /// the successor's launch does. ⟲ LOW-5: every start, and the question, run on a thread of their own.
  func testEachLaunchKindHasItsLookupRuleAndItsOwnThread() throws {
    let launcher = try Self.launcher
    let newSession = try Self.body(
      after: "public func launch(\n    subscription: Subscription, model: String, project: ProjectContext\n  ) async throws",
      in: launcher)
    XCTAssertTrue(newSession.contains("nameModel: nil, lookupWait: .never)"))
    let copy = try Self.body(after: "spawn: ", in: launcher)
    try Self.assertOrder("let outcome = try await OwnThread.run { [self] in", "try start(", in: copy)
    XCTAssertTrue(copy.contains("nameModel: nil, lookupWait: .briefly)"))
    let resumed = try Self.body(after: "private func startResumed(", in: launcher)
    XCTAssertEqual(resumed.components(separatedBy: "return try await OwnThread.run { [self] in").count - 1, 2)
    XCTAssertEqual(resumed.components(separatedBy: "lookupWait: .briefly").count - 1, 2)
    XCTAssertFalse(resumed.contains("return try start("))
    let start = try Self.body(after: "private func start(", in: launcher)
    XCTAssertTrue(start.contains("lookupWait: lookupWait)"))
    let successor = try Self.successor
    let staged = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: successor)
    try Self.assertOrder("try await OwnThread.run { [self] in", "try startStaged(", in: staged)
    XCTAssertTrue(try Self.body(after: "private func startStaged(", in: successor).contains("lookupWait: .briefly)"))
    let ask = try Self.body(after: "public func launchesWithMessageTools(for target: RotationTarget", in: successor)
    try Self.assertOrder("return await OwnThread.run {", "automation.launchesWithMessageTools(", in: ask)
    let planner = try Self.code("Automation/AgentAutomationLaunchPlanner.swift")
    XCTAssertTrue(try Self.body(after: "func prepareLaunch(", in: planner).contains("let wait = Thread.isMainThread ? nil : lookupWait.seconds"))
    XCTAssertTrue(
      try Self.body(after: "func launchesWithMessageTools(subscription: Subscription", in: planner)
        .contains("waitingUpTo: Thread.isMainThread ? nil : LaunchLookupWait.briefly.seconds)"))
    XCTAssertFalse(planner.contains("launchWait"), "a lookup rule by thread came back")
  }

  /// ⟲ review-kickoff LOW-4: a folder start in the Agents sheet keeps Launch Agent off while it runs, says so when it
  /// is slow, and a project removed from Recents meanwhile never gets the pane.
  func testTheAgentsSheetFolderStartIsBusyUntilItIsUp() throws {
    let form = try Self.code("AgentLaunchView.swift")
    XCTAssertTrue(form.contains("|| folderLaunch.isBusy)"), "Launch Agent stays on while an agent starts")
    XCTAssertTrue(form.contains("if let launchStatus = ownCopyLaunch.statusText ?? folderLaunch.statusText {"))
    let start = try Self.body(after: "private func launchInFolder()", in: form)
    XCTAssertTrue(start.contains("guard !pick.holdsLaunch, !folderLaunch.isBusy, let subscription = startableSubscription() else { return }"))
    try Self.assertOrder("state.begin()", "Task {\n      defer { state.finish() }", in: start)
    try Self.assertOrder(
      "guard app.recentProjects.contains(where: { $0.id == project.id }) else {\n          launcher.close(outcome.id)",
      "didLaunch(outcome)", in: start)
    let lane = try Self.code("../Sessions/SessionsLane.swift")
    XCTAssertTrue(lane.contains("isLaunching: isStartingShell || ownCopyLaunch.isBusy || folderLaunch.isBusy)"))
    XCTAssertTrue(lane.contains("ownCopyLaunch.statusText ?? folderLaunch.statusText ?? (isStartingShell ? \"Starting shell…\" : nil)"))
  }

  /// ⟲ K2: the successor's name keeps the predecessor's when the rotation carried the session's own model
  /// (`SuccessorAdoption.nameModel`, tested in OrchestrationCore); its number goes by that name.
  func testASuccessorKeepsTheNameItsRotationCarried() throws {
    let launch = try Self.body(after: "public func launch(_ request: SuccessorLaunchRequest)", in: try Self.successor)
    XCTAssertTrue(
      launch.contains(
        "let nameModel = SuccessorAdoption.nameModel(\n      keepsName: request.keepsName, account: account, model: model, replacing: predecessor)"))
    XCTAssertTrue(launch.contains("for: paneID, account: account, model: nameModel, replacing: predecessor,"))
    XCTAssertTrue(launch.contains("paneID: paneID, successor: request.successor, account: account, model: model, nameModel: nameModel,"))
  }

  /// ⟲ C0b delta 11 (corc1's ruling): both launch paths pass their automation through the daemon route —
  /// a Codex launch without `--no-daemon` gets no `commandos` server — before the one resolver call.
  func testEveryCodexLaunchTakesTheDaemonRoute() throws {
    let routed = "runsThroughCodexDaemon: isCodex && !(codexLaunch?.withoutDaemon ?? false),"
    let start = try Self.body(after: "private func startStaged(", in: try Self.successor)
    try Self.assertOrder(routed, "resolver.resolve(", in: start)
    let launcher = try Self.launcher
    let main = try Self.body(after: "private func start(", in: launcher)
    try Self.assertOrder(routed, "resolver.resolve(", in: main)
    XCTAssertTrue(main.contains("automation: automationArguments, codexEffort: effort)"))
    // review-cxw S5, review-cx D1: the planner makes such a launch reads only, keeps why, logs it, and
    // gives it the no-tools note that holds its messages.
    let planner = try Self.code("Automation/AgentAutomationLaunchPlanner.swift")
    let prepare = try Self.body(after: "func prepareLaunch(", in: planner)
    try Self.assertOrder(
      "let routed = CodexDaemonRoute.parts(parts, withoutDaemon: !runsThroughCodexDaemon)",
      "let note = MessageToolsNote.forLaunch(", in: prepare)
    XCTAssertTrue(prepare.contains("throughCodexDaemon: readsOnlyReason != nil)"))
    XCTAssertTrue(prepare.contains("Self.log.notice(\"reads only: "), "the reason is not logged")
    XCTAssertTrue(prepare.contains("lineage: lineage, readsOnlyReason: readsOnlyReason,"))
  }
}
