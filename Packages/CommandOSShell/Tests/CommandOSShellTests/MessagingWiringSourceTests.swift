import Foundation
import XCTest

/// The App has no test target: pins of the messaging glue (core-three F2). The rules — the tools, the
/// delivery loop, Deliver Now, the restart search, the fail-closed pre-approval — are tested in
/// OrchestrationCore and SessionMessaging; these pin that the App uses exactly those. Comments are
/// removed before anything is matched, so a comment can neither trip a pin nor satisfy one.
final class MessagingWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Orchestration")

  private static let service = "Messaging/MessagingService.swift"
  private static let actions = "Messaging/MessagingService+Actions.swift"
  private static let seams = "Messaging/MessagingSeams.swift"
  private static let view = "Messaging/MessagesView.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// `code` with every run of white space as one space, trimmed.
  private static func oneLine(_ code: String) -> String {
    code.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// The text of the first `marker`'s body, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.lowerBound...index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced \(marker)")
  }

  /// ⟲ (F2 #1, A12, A14) The service serves the bridge under its lock with the peer check over THIS
  /// process's panes and OrchestrationCore's handler; another CommandOS serving makes it read-only.
  func testTheServiceServesTheBridgeWithThePeerCheck() throws {
    let service = try Self.code(Self.service)
    XCTAssertTrue(service.contains("PeerVerifier(directory: launcher.processDirectory)"))
    XCTAssertTrue(service.contains("BridgeServer.start(layout: layout, verifier: verifier, handler: handler)"))
    XCTAssertTrue(service.contains("MessagingBridgeHandler(directory: AppMessagingDirectory(service: self))"))
    let claim = try Self.body(after: "private func claimBridge(", in: service)
    XCTAssertTrue(claim.contains("case .anotherCommandOSServes:\n        mode = .readOnly\n        return false"), claim)
    XCTAssertTrue(try Self.body(after: "func stop()", in: service).contains("server?.stop()"))
  }

  /// ⟲ (F2 #7, Review Focus 5) A second CommandOS lists and changes nothing: it delivers only while it
  /// serves, its ledgers get no loop and no prompt observer, and every action asks first.
  func testASecondCommandOSTypesAndChangesNothing() throws {
    let service = try Self.code(Self.service)
    XCTAssertTrue(service.contains("var isDelivering: Bool { mode == .serving && hub.offReason == nil && hub.planner.currentSettings.messagesEnabled }"))
    XCTAssertTrue(service.contains("var writesLedgers: Bool { mode == .serving && hub.offReason == nil }"))
    let open = try Self.body(after: "func ledger(for project: ProjectKey) async", in: service)
    XCTAssertTrue(open.contains("let writing = writesLedgers"), open)
    XCTAssertTrue(open.contains("await shelf.ledger(for: project, writing: writing)"), open)
    XCTAssertTrue(open.contains("if isWriter {\n      writerProjects.insert(project)\n      if let panes { loops[project]"), open)
    XCTAssertTrue(try Self.body(after: "func start()", in: service).contains("if isServing {\n      observer = hub.signals.addObserver"))
    XCTAssertTrue(try Self.body(after: "private func tick()", in: service).contains("guard isDelivering else { return }"))
    let actions = try Self.code(Self.actions)
    for action in ["func deliverNow(message id: UUID, confirmed: [String] = [])", "func keepDelivering(pane: UUID)", "func retry(message id: UUID, then done:", "func cancel(message id: UUID)"] {
      XCTAssertTrue(try Self.body(after: action, in: actions).contains("isDelivering"), action)
    }
    XCTAssertTrue(try Self.body(after: "func callFacts(for caller: AgentRef)", in: actions).contains("guard mode == .serving else { return .off(offText) }"))
    XCTAssertFalse(actions.contains("opened["), "an action writes through a ledger this process may only read")
    XCTAssertTrue(try Self.body(after: "private func refreshLedgers()", in: service).contains("if !writerProjects.contains(project) { try? await ledger.refresh() }"))
  }

  /// ⟲ (I1b #3, review-i1c N-C) Every message goes through the one injector, into a SHOWN pane of the
  /// agent's newest generation that is not being retired — never a staged successor.
  func testDeliveriesGoThroughTheOneInjectorToShownPanesOnly() throws {
    let seams = try Self.code(Self.seams)
    let write = try Self.body(after: "func write(", in: seams)
    XCTAssertTrue(write.contains("hub.injector.inject(write, into: pane, lease: lease, writeAhead: writeAhead)"), write)
    // review-f2 B5: the pane must still be the shown one AND run the attempt's generation.
    XCTAssertTrue(
      write.contains("guard Self.shownPane(of: agent.agentID, hub: hub)?.id == pane, hub.signals.agent(of: pane) == agent else {"),
      write)
    let shown = try Self.body(after: "static func shownPane(of agent: AgentID", in: seams)
    XCTAssertTrue(shown.contains("launcher.sessions().map(\\.record)"), shown)
    XCTAssertTrue(shown.contains("!launcher.isRetiring($0.id)"), shown)
    for file in [Self.service, Self.actions, Self.seams, Self.view] {
      XCTAssertFalse(try Self.code(file).contains("automationPanes"), "\(file) reaches staged panes")
      XCTAssertFalse(try Self.code(file).contains("staging"), "\(file) reaches staged panes")
    }
  }

  /// ⟲ (A11, A13) The signals observer feeds each recorded prompt to the ledger with OrchestrationCore's
  /// origin rule; the restart search runs before any delivery.
  func testPromptsReachTheLedgerAndRecoveryRunsFirst() throws {
    let service = try Self.code(Self.service)
    let found = try Self.body(after: "private func signalsFound(", in: service)
    XCTAssertTrue(found.contains("MessagingEvidence.recordedPrompts(in: events, of: agent)"), found)
    XCTAssertTrue(found.contains("_ = try await ledger.record(prompt)"), found)
    XCTAssertTrue(service.contains("let search = promptSearch(layout)"))
    XCTAssertTrue(service.contains("recoverAfterRestart(search: search, now: Date())"))
  }

  /// ⟲ review-cxw L6: Retry and the restart search read a Codex recipient's rollout — the one its pane
  /// follows — as well as the hook spool and the Claude transcripts.
  func testTheSearchReadsACodexRecipientsRollout() throws {
    let actions = try Self.code(Self.actions)
    let search = Self.oneLine(
      try Self.body(after: "func promptSearch(_ layout: AgentDataLayout) -> SpoolPromptSearch", in: actions))
    XCTAssertTrue(
      search.contains(
        "SpoolPromptSearch(layout: layout) { [hub] agent, since in "
          + "guard let followed = await MainActor.run(body: { hub.signals.codexRollout(of: agent, seenSince: since) }) else { "
          + "return nil } "
          + "let heldOpen = await OwnThread.run { CodexConversationLocator.pathsOfOpenRollouts(heldBy: followed.root) } "
          + "return SpoolPromptSearch.CodexRollout(followed: followed.path, heldOpen: heldOpen, seenOpen: followed.seenOpen)"),
      "review-pol2 MF-1, review-cx6: the rollouts the CLI holds open, read off the main thread, and every one it held "
        + "open since the attempt: \(search)")
    let retry = try Self.body(after: "func retry(message id: UUID, then done:", in: actions)
    XCTAssertTrue(retry.contains("ledger.retry(id, search: promptSearch(layout), now: Date())"))
    XCTAssertFalse(try Self.code(Self.service).contains("SpoolPromptSearch(layout: layout)"), "a search without the rollout")
    let signals = try Self.code("Signals/AgentSignalsService.swift")
    let rollout = try Self.body(
      after: "func codexRollout(of agent: AgentRef, seenSince since: Date) -> "
        + "(path: String, root: pid_t, seenOpen: CodexRolloutFinder.SeenOpen)?",
      in: signals)
    XCTAssertTrue(rollout.contains("signals.provider == .codex"))
    XCTAssertTrue(rollout.contains("let root = session(of: pane)?.session.childPID, root > 0"))
    XCTAssertTrue(
      rollout.contains("return (path, root, rollouts.seenOpen(pane: pane, since: since))"),
      "the finder's record, or why it can't say (review-flag1 SHOULD-2)")
  }

  /// ⟲ (F2 #4, A18) The `✉` badge and the `.messages` banners go through the board: the breaker's
  /// "couldn't confirm" (I1b B11) and the loop guard's Keep Delivering.
  func testTheBadgeAndTheBannersGoThroughTheBoard() throws {
    let service = try Self.code(Self.service)
    let marks = try Self.body(after: "private func publishMarks()", in: service)
    XCTAssertTrue(marks.contains("PaneAutomationBadge(source: .messages, text: \"✉ \\(waiting)\", help: help)"), marks)
    XCTAssertTrue(marks.contains("hub.board.publishBadge(badge, pane: pane)"), marks)
    XCTAssertTrue(marks.contains("hub.board.clearBadge(.messages, pane: pane)"), marks)
    XCTAssertTrue(marks.contains("hub.board.publish(banner, pane: pane)"), marks)
    XCTAssertTrue(marks.contains("hub.board.clear(.messages, pane: pane)"), marks)
    let banner = try Self.body(after: "private func banner(pane: UUID, agent: AgentID)", in: service)
    XCTAssertTrue(banner.contains("isBreakerOpen == true"), banner)
    XCTAssertTrue(banner.contains("MessagingText.inputUnconfirmed"), banner)
    XCTAssertTrue(banner.contains("action: .keepDelivering"), banner)
    XCTAssertTrue(banner.contains("buttons: [keep]"), banner)
  }

  /// ⟲ (PF9) Deliver Now asks the pane's verdict for BOTH write kinds: its own refuses it, the plain one
  /// says what the confirm must name; the sheet confirms before it runs.
  func testDeliverNowChecksBothVerdictsAndTheSheetConfirms() throws {
    let check = try Self.body(after: "func deliverNowCheck(message id: UUID)", in: try Self.code(Self.actions))
    XCTAssertTrue(check.contains("hub.signals.verdict(pane: pane.id, kind: .deliverNow)"), check)
    XCTAssertTrue(check.contains("hub.signals.verdict(pane: pane.id, kind: .message)"), check)
    // review-cxw R4: Deliver Now's availability and confirm ask the recipient the loop sees, so a
    // reads-only pane or one without message tools offers none.
    XCTAssertTrue(check.contains("let recipient = AppMessageDeliveryPanes.recipient(pane, holds: now.holds, hub: hub)"), check)
    XCTAssertTrue(check.contains("DeliverNowCheck.of(recipient: recipient, messageHolds: plain.holds)"), check)
    // review-cxr NIT: Deliver Now finds its pane as the loop finds its recipient — the shown pane, and only
    // while the signals service watches that same generation in it — so the two answers match.
    XCTAssertTrue(check.contains("guard let pane = AppMessageDeliveryPanes.watchedPane(of: message.recipient, hub: hub),"), check)
    XCTAssertFalse(check.contains("shownPane("), check)
    let seams = try Self.code(Self.seams)
    let recipient = try Self.body(after: "func recipient(_ agent: AgentID, kind: WriteKind) async -> MessageRecipient?", in: seams)
    XCTAssertTrue(recipient.contains("guard let pane = Self.watchedPane(of: agent, hub: hub),"), recipient)
    let watched = try Self.body(after: "static func watchedPane(of agent: AgentID, hub: AgentAutomationHub)", in: seams)
    XCTAssertTrue(
      watched.contains("guard let pane = shownPane(of: agent, hub: hub), hub.signals.agent(of: pane.id) == pane.agent else { return nil }"),
      watched)
    let view = try Self.body(after: "private func deliverNow(", in: try Self.code(Self.view))
    XCTAssertTrue(view.contains("case .confirm(let lines): confirming = PendingDeliverNow(id: message.id, lines: lines)"), view)
    XCTAssertTrue(view.contains("case .refused(let reason): messaging.refuse(message: message.id, reason: reason)"), view)
    let sheet = try Self.code(Self.view)
    XCTAssertTrue(sheet.contains("Button(\"Deliver Now\") { messaging?.deliverNow(message: pending.id, confirmed: pending.lines) }"))
    XCTAssertTrue(sheet.contains("Button(\"Cancel\", role: .cancel) {}"), "Cancel must send no write")
    let loop = try String(contentsOf: Self.app.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("Packages/OrchestrationCore/Sources/OrchestrationCore/Messaging/MessageDeliveryLoop.swift"), encoding: .utf8)
    XCTAssertTrue(loop.contains("DeliverNowCheck.of(deliverNowHolds: [], messageHolds: plain)"), "prewrite uses the click's confirmation rule")
  }

  /// ⟲ (headed-1108g) A refusal line about a message outlived its cause: it showed after the message was Confirmed
  /// and after the sheet closed and opened again. It goes when its message leaves `queued`, and when the sheet opens.
  func testARefusalLineGoesWithItsMessageAndWhenTheSheetOpens() throws {
    let actions = try Self.code(Self.actions)
    let shown = try Self.body(after: "var shownActionProblem: String?", in: actions)
    XCTAssertTrue(shown.contains("return find(id)?.1.state == .queued ? problem : nil"), shown)
    let view = try Self.code(Self.view)
    XCTAssertTrue(view.contains("if let problem = messaging.shownActionProblem {"), view)
    XCTAssertFalse(view.contains("messaging.actionProblem"), view)
    XCTAssertTrue(view.contains("if isShown { messaging?.clearActionProblem() }"), view)
    XCTAssertTrue(try Self.body(after: "func deliverNow(message id: UUID", in: actions).contains("clearActionProblem()"))
  }

  /// ⟲ (MED-4, fail closed) A launch whose user setup may already name an MCP server `commandos` gets no
  /// pre-approval, and the Messages tab says so.
  func testTheLaunchFailsClosedOnAUserCommandosServer() throws {
    let planner = try Self.code("Automation/AgentAutomationLaunchPlanner.swift")
    XCTAssertTrue(planner.contains("lineage: lineage, userMayDefineServer: mayDefineServer)"))
    let check = String(try Self.body(after: "private func userServerCheck(", in: planner))
    XCTAssertTrue(check.contains("guard let account = claudeAccount(subscription) else { return .unchecked }"), check)
    XCTAssertTrue(
      check.contains(
        "return lookups.claudeServer(account: account, launchDirectory: launchDirectory, waitingUpTo: wait)"),
      check)
    // review-f2 B11: a Codex launch asks the same of the user's Codex config (no server at all on yes).
    XCTAssertTrue(
      check.contains("guard let codexHome = toolchain.codexHomeByWorkspace[subscription.workspace] else { return .unchecked }"),
      check)
    XCTAssertTrue(
      check.contains(
        "return lookups.codexServer(codexHome: codexHome, launchDirectory: launchDirectory, waitingUpTo: wait)"),
      check)
    let prepare = String(try Self.body(after: "func prepareLaunch(", in: planner))
    XCTAssertTrue(
      prepare.contains("let readsServerCheck = settings.messagesEnabled && (provider == .claude || versionGate.isAllowed)"),
      prepare)
    XCTAssertTrue(prepare.contains("let mayDefineServer = serverCheck.mayDefineServer"), prepare)
    // review-f6 B5: the notice says the true reason — a server found, or one CommandOS couldn't check — for
    // a Claude launch's tools not pre-approved, and a Codex launch's tools withheld (B11).
    XCTAssertTrue(
      try Self.code(Self.view).contains(
        "ForEach(messaging.messageToolsNotices(projectRoot: project.url), id: \\.self) { notice($0) }"))
    let notices = String(try Self.body(after: "func messageToolsNotices(projectRoot: URL)", in: try Self.code(Self.actions)))
    XCTAssertTrue(
      notices.contains("MessagingText.messageToolsNotices(records.compactMap { hub.planner.messageToolsNote($0.agent) })"),
      notices)
    // review-cx D1: ONE note per launch, from its final parts (`MessageToolsNote.forLaunch`, tested in
    // OrchestrationCore): every launch without our server — B11, Messages off, Codex's background server —
    // and Claude's tools not pre-approved.
    XCTAssertTrue(
      prepare.contains(
        "let note = MessageToolsNote.forLaunch(\n      provider: provider, messagesEnabled: settings.messagesEnabled, serverCheck: serverCheck, parts: parts,"),
      prepare)
    XCTAssertTrue(prepare.contains("lock.withLock { toolNotes[agent] = note }"), prepare)
    XCTAssertEqual(prepare.components(separatedBy: "toolNotes[agent] =").count - 1, 1, "one place sets the note")
  }

  /// ⟲ (review-cx S3) The delivery loop's recipient is OrchestrationCore's `MessageRecipient.shown`, given
  /// both holds that stop every message: reads only (MED-6) and a Codex launch without CommandOS's message
  /// tools (B11) — nothing is typed into either.
  func testTheRecipientHoldsAReadsOnlyOrToollessPane() throws {
    let seams = try Self.code(Self.seams)
    let loop = String(try Self.body(after: "func recipient(_ agent: AgentID, kind: WriteKind)", in: seams))
    XCTAssertTrue(loop.contains("return Self.recipient(pane, holds: verdict.holds, hub: hub)"), loop)
    let recipient = String(
      try Self.body(after: "static func recipient(_ pane: AgentSessionRecord, holds: [InjectionHold], hub: AgentAutomationHub)", in: seams))
    XCTAssertTrue(recipient.contains("MessageRecipient.shown("), recipient)
    XCTAssertTrue(
      recipient.contains(
        "automationHold: hub.automationUse(of: pane.agent).reason, tools: hub.planner.messageToolsNote(pane.agent),"),
      recipient)
    XCTAssertFalse(recipient.contains("verdict: verdict)"), "a recipient built past the holds: \(recipient)")
    XCTAssertEqual(seams.components(separatedBy: "MessageRecipient.shown(").count - 1, 1, "one builder")
  }

  /// ⟲ The Retry and Deliver Now hovers are MessagingText's (tested in OrchestrationCore): Retry's says it
  /// searches and requeues — never "type it again" — and Deliver Now's names the manual override.
  func testTheRetryAndDeliverNowHoversSayWhatTheyDo() throws {
    let view = try Self.code(Self.view)
    let retry = try XCTUnwrap(view.range(of: "Button(\"Retry\")"))
    XCTAssertTrue(view[retry.upperBound...].prefix(200).contains(".help(MessagingText.retryHelp)"))
    let deliverNow = try XCTUnwrap(view.range(of: "Button(\"Deliver Now\") { deliverNow(message, messaging: messaging) }"))
    XCTAssertTrue(view[deliverNow.upperBound...].prefix(200).contains(".help(MessagingText.deliverNowHelp)"))
    XCTAssertFalse(view.contains("type it again"))
    XCTAssertFalse(view.contains("It still waits mid-turn"))
  }

  /// ⟲ (review-f2 A6) The rotation's view of the messages reaches a ledger only while this process
  /// serves them, and only one it writes.
  func testTheRotationSeamUsesOnlyAWrittenLedger() throws {
    let rotation = try Self.code("Messaging/MessagingService+Rotation.swift")
    let lookup = try Self.body(after: "private func ledger(ofRotatingAgent agent: AgentID)", in: rotation)
    XCTAssertTrue(lookup.contains("guard mode == .serving,"), lookup)
    XCTAssertTrue(lookup.contains("return writingLedger(key)"), lookup)
  }

  /// ⟲ (review-f2 B9) A launch on the main thread never waits on the user's config files: the planner
  /// reads both lookups from their cache, warmed at start and when a project opens, and calls no bounded
  /// lookup itself. Every launch runs off the main thread now (K1c), so its kind decides (`LaunchLookupWait`:
  /// a New Session waits for none, review-kickoff LOW-3); the main thread still never waits.
  func testLaunchLookupsNeverBlockTheMainThread() throws {
    let planner = try Self.code("Automation/AgentAutomationLaunchPlanner.swift")
    XCTAssertFalse(planner.contains("ClaudeMCPServerCheck.lookUp("), "a launch waits on the MED-4 check")
    XCTAssertFalse(planner.contains("ClaudeStatusLineResolver.lookUp("), "a launch waits on the status line")
    XCTAssertTrue(planner.contains("let wait = Thread.isMainThread ? nil : lookupWait.seconds"))
    XCTAssertTrue(planner.contains("waitingUpTo: Thread.isMainThread ? nil : LaunchLookupWait.briefly.seconds)"))
    XCTAssertTrue(
      planner.contains(
        "return lookups.claudeStatusLine(account: account, launchDirectory: launchDirectory, waitingUpTo: wait)"))
    // corc4's follow-up: an Own copy's lookups are read ahead as soon as the copy exists.
    let launcher = try Self.code("AgentLauncher.swift")
    XCTAssertTrue(launcher.contains("automation?.warmLaunchLookups(launchDirectories: [worktree.launchDirectory])"))
    // review-f2 N1: an answer over 30 s old is unknown, so every form that launches on the main thread keeps
    // its folder's lookups fresh while it shows, re-reading them every 10 s.
    let warming = try Self.code("LaunchLookupsWarming.swift")
    let loop = String(try Self.body(after: "func keepingLaunchLookupsFresh(", in: warming))
    XCTAssertTrue(loop.contains("launcher.warmLaunchLookups(launchDirectory: directory)"), loop)
    XCTAssertTrue(loop.contains("try? await Task.sleep(for: .seconds(LaunchLookupFreshness.rewarmInterval))"), loop)
    let form = try Self.code("AgentLaunchView.swift")
    XCTAssertTrue(form.contains(".keepingLaunchLookupsFresh(launcher, directory: project.url.path)"))
    let sessions = try Self.code("AgentSessionsView.swift")
    let sessionsAsk = String(try Self.body(after: "private var relaunchAskView: some View", in: sessions))
    XCTAssertTrue(sessionsAsk.contains(".keepingLaunchLookupsFresh(launcher, directory: descriptor.project.url.path)"))
    let lane = try Self.code("../Sessions/SessionsLane.swift")
    XCTAssertTrue(lane.contains("newSessionForm.keepingLaunchLookupsFresh(agentLauncher, directory: project.url.path)"))
    let laneAsk = String(try Self.body(after: "private var relaunchAskView: some View", in: lane))
    XCTAssertTrue(laneAsk.contains(".keepingLaunchLookupsFresh(agentLauncher, directory: project.url.path)"))
    let hub = try Self.code("Automation/AgentAutomationHub.swift")
    XCTAssertTrue(hub.contains("planner.warmLaunchLookups(launchDirectories: projectRoots.map(\\.path))"))
    XCTAssertTrue(hub.contains("planner.warmLaunchLookups(launchDirectories: [folder.path])"))
  }

  /// (F2 #4) The Agents sheet has the Messages tab.
  func testTheAgentsSheetHasAMessagesTab() throws {
    let sheet = try Self.code("AgentsSheet.swift")
    XCTAssertTrue(sheet.contains("case messages = \"Messages\""))
    XCTAssertTrue(sheet.contains("MessagesView(project: project, isShown: isShown)"))
  }

  /// ⟲ (§5, review-f2 B6) Only Failed and Expired post a notification, and only from the process that
  /// writes the ledger.
  func testOnlyFailedAndExpiredNotify() throws {
    let service = try Self.code(Self.service)
    let notify = try Self.body(after: "private func notifyNewlyClosed(", in: service)
    XCTAssertTrue(notify.contains("$0.state == .failed || $0.state == .expired"), notify)
    XCTAssertEqual(service.components(separatedBy: "AgentNotice.post(").count, 2)
    XCTAssertEqual(service.components(separatedBy: "notifyNewlyClosed(in:").count, 2)
    XCTAssertTrue(
      try Self.body(after: "private func refreshLedgers()", in: service)
        .contains("if writerProjects.contains(project) { notifyNewlyClosed(in: state) }"))
  }

  /// ⟲ (review-f2 B3, B7) Deliver Now always says why it typed nothing, and a prompt record the ledger
  /// refused is logged, never dropped silently.
  func testDeliverNowSaysWhyAndRecordErrorsAreLogged() throws {
    let service = try Self.code(Self.service)
    let stepped = try Self.body(after: "private func stepped(", in: service)
    XCTAssertTrue(stepped.contains("actionProblem = MessagingText.deliverNowProblem(result)"), stepped)
    XCTAssertTrue(stepped.contains("actionProblemMessage = deliverNow"), stepped)
    let found = try Self.body(after: "private func signalsFound(", in: service)
    XCTAssertFalse(found.contains("try? await ledger.record("), found)
    XCTAssertTrue(found.contains("Self.log.error(\"a recorded prompt didn't reach the messages"), found)
  }

  /// ⟲ Chase, 2026-11-05: what the loop knows of a message that went after 30 quiet minutes reaches its row, and the seam tells the loop. The rest is `MessageDeliveryLoopTests`.
  func testAMessageThatWentAfterTheQuietSaysSoOnItsRow() throws {
    let view = try Self.code(Self.view)
    XCTAssertTrue(view.contains("return messaging.wentOnAfterQuiet.contains(message.id) ? MessagingText.wentOnAfterQuiet : nil"))
    let service = try Self.code("Messaging/MessagingService.swift")
    XCTAssertTrue(service.contains("if case .step(.typed) = result { wentOnAfterQuiet.formUnion(await loop.wentOnAfterQuiet) }"))
    let seams = try Self.code(Self.seams)
    XCTAssertTrue(seams.contains("isSubAgentDoubtLetGo: hub.signals.monitor(of: pane.id)?.isCodexSubAgentDoubtLetGo ?? false,"))
    XCTAssertTrue(seams.contains("screen: pane.subscription.provider == .codex ? hub.signals.screen(of: pane.id) : nil)"), "the display reason sees only the recipient's Codex screen")
  }

}
