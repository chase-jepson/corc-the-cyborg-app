import Foundation
import XCTest

/// Step 6 U2: the App glue of Corc's asks. The decisions are CorcAsksCore's (`CorcAskFold`, `AskDispatch`,
/// `CorcNoticeMap`, `CorcBubbleModel`, `CorcConfirmPlacement`), tested there; these pin that the App routes every
/// click through them, posts every agent notice through the one poster, sweeps without reading back, and keeps
/// Send Again the owner's click only. Source text only, comments removed first.
final class CorcAsksWiringSourceTests: XCTestCase {
  private static let root = CorcPin.root
  private static let bubble = "App/Sources/Corc/Bubble"
  private static let service = "\(bubble)/CorcAsksService.swift"
  private static let dispatcher = "\(bubble)/CorcAskDispatcher.swift"
  private static let reader = "\(bubble)/CorcAskSourcesReader.swift"

  /// ⟲ The bubble's ask for a held message reads the monitor's stood-a-while gate, and only with messages delivering (Chase, 2026-11-03).
  func testTheSubAgentAskReadsTheGateAndAWaitingMessage() throws {
    let source = try Self.code(Self.reader)
    XCTAssertTrue(source.contains("signals.monitor(of: pane.id)?.isCodexSubAgentAskDue == true"))
    XCTAssertTrue(source.contains("guard messaging.isDelivering, let signals"))
    // Its words promise Deliver Now, so only where Deliver Now can go: typing on, a pane launched with its writes (review-m3 F2).
    XCTAssertTrue(source.contains("signals.mayTypeIntoCodex(pane: pane.id)"))
    let service = try Self.code("App/Sources/Orchestration/Signals/AgentSignalsService.swift")
    XCTAssertTrue(service.contains("guard signalSupport.isCodexWriteEnabled, let agent = agents[pane] else { return false }"))
    XCTAssertTrue(service.contains("return hub.automationUse(of: agent).reason == nil"))
    XCTAssertTrue(service.contains("$0.isCodex && mayTypeIntoCodex(pane: $0.paneID)"))
    XCTAssertTrue(source.contains("next.messageHeldForSubAgent = messaging.firstQueuedMessage(to: agent.agentID)"))
  }
  private static let view = "\(bubble)/CorcBubbleView.swift"
  private static let grid = "App/Sources/Sessions/SessionGridView.swift"
  private static let notice = "App/Sources/Orchestration/AgentNotice.swift"
  private static let confirm = "App/Sources/Orchestration/Failover/FailoverConfirm.swift"
  private static let messaging = "App/Sources/Orchestration/Messaging/MessagingService.swift"
  private static let actions = "App/Sources/Orchestration/Messaging/MessagingService+Actions.swift"
  private static let waiting = "App/Sources/Sessions/WaitingAlertMonitor.swift"
  private static let bubbleService = "\(bubble)/CorcBubbleService.swift"
  private static let workspace = "App/Sources/WorkspaceView.swift"
  private static let agentsSheet = "App/Sources/Orchestration/AgentsSheet.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8))
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.lowerBound..<code.endIndex))
    var (depth, index) = (0, open.lowerBound)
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

  private static func count(_ text: String, in code: String) -> Int {
    code.components(separatedBy: text).count - 1
  }

  /// Every Swift file under `App/Sources`, with its code.
  private static func appSources() throws -> [(path: String, code: String)] {
    try CorcPin.swiftFiles(under: "App/Sources").map { ($0, try code($0)) }
  }

  // MARK: One dispatcher (U2 #2)

  /// ⟲ The cell's banner button goes through Corc's one dispatcher, not straight to the services: the grid keeps only
  /// its own sheet and focus.
  func testTheCellsBannerClickGoesThroughTheOneDispatcher() throws {
    let click = try Self.body(after: "private func bannerClicked(", in: Self.code(Self.grid))
    XCTAssertTrue(click.contains("app.corc?.asks.cellClicked(action, on: banner, pane: pane.id, cell: cell)"), click)
    for bypass in ["presenter.perform(", "presenter.dismiss(", "PaneBannerClick", ".perform(action"] {
      XCTAssertFalse(click.contains(bypass), "the cell bypasses the dispatcher: \(bypass)")
    }
    XCTAssertTrue(click.contains("openSheet: {"))
    XCTAssertTrue(click.contains("failureNotice: RotationHistoryNotice.failure(in: [banner])"))
    XCTAssertTrue(click.contains("focus: { grid.focus(pane.id) }"))
  }

  /// ⟲ Every click — the bubble's and the cell's — folds first, then plans through `AskDispatch.plan` (which runs
  /// `AskAnswer.perform`) with a FRESH snapshot and the run's book, keeps the plan's book, then runs its steps.
  func testEveryClickPlansWithAFreshSnapshotAndKeepsTheBook() throws {
    let code = try Self.code(Self.dispatcher)
    let dispatch = try Self.body(after: "private func dispatch(", in: code)
    let lines = dispatch.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    XCTAssertEqual(lines.first, "refresh()")
    XCTAssertTrue(dispatch.contains("let isSheetUp = AppDelegate.appModel?.mainWindowSheets.isSheetUp ?? false"))
    XCTAssertFalse(dispatch.contains("attachedSheet"), "nil when no pane is drawn (review-u2 R2-SHOULD-1)")
    XCTAssertTrue(
      dispatch.contains(
        "click, from: surface, live: snapshot(), book: book, isWorkspaceSheetUp: isSheetUp, isConfirmUp: FailoverConfirm.isUp"))
    let keeps = try XCTUnwrap(dispatch.range(of: "book = plan.book"))
    let runs = try XCTUnwrap(dispatch.range(of: "for step in plan.steps { run(step, from: surface, cell: cell) }"))
    XCTAssertTrue(keeps.lowerBound < runs.lowerBound, "the latch is kept before any handler runs")
    XCTAssertEqual(Self.count("AskDispatch.plan(", in: code), 1)
    XCTAssertTrue(try Self.body(after: "func bubbleClicked(", in: code).contains("dispatch(.bubble(id, route), from: .bubble, cell: nil)"))
    XCTAssertTrue(
      try Self.body(after: "func cellClicked(", in: code)
        .contains("dispatch(.cell(action, drawn: banner, pane: pane, live: live), from: .cell, cell: cell)"))
  }

  /// ⟲ The availability check is the seam's, by `PaneAutomationPresenter.seamAction`: nil for Not Now, Rotate Anyway,
  /// Cancel and Try Again, so they always reach the coordinator.
  func testTheRefusalIsTheSeamsAvailability() throws {
    let refusal = try Self.body(after: "private func refusal(", in: Self.code(Self.dispatcher))
    XCTAssertTrue(refusal.contains("let seam = PaneAutomationPresenter.seamAction(for: action)"))
    XCTAssertTrue(refusal.contains("automation.availability(seam, pane: pane)"))
  }

  /// ⟲ The bubble's panel gives key back before a sheet, a confirm or a window (plan §4.7), and Hand Off's confirm
  /// answer releases the latch on Chase's no or when no confirm opened.
  func testTheStepsResignKeyAndReleaseAHandOffNo() throws {
    let run = try Self.body(after: "private func run(_ step: AskDispatchStep", in: Self.code(Self.dispatcher))
    XCTAssertTrue(run.contains("case .resignKey:\n      panel.resignKeyFocus()"))
    XCTAssertTrue(
      run.contains(
        "FailoverConfirm.reporting(to: { [weak self] isYes in\n        self?.confirmAnswered(isYes, action: action, pane: pane, ask: ask)"))
    XCTAssertTrue(run.contains("if !isReached { book = book.released(ask) }"))
    let answered = try Self.body(after: "private func confirmAnswered(", in: Self.code(Self.dispatcher))
    XCTAssertTrue(answered.contains("isYes: isYes, refusal: isYes ? refusal(action, pane: pane) : nil, ask: ask, book: book)"))
    XCTAssertTrue(answered.contains("book = finish.book"))
    // review-u2 MUST-1's residual: the ear hears the yes BEFORE the move goes, so the availability it checks is go()'s.
    let ask = try Self.body(after: "static func ask(", in: Self.code(Self.confirm))
    XCTAssertTrue(ask.contains("sink?(isYes)\n      if isYes { go() }"))
    XCTAssertTrue(ask.contains("sink?(true)\n      go()"))
  }

  // MARK: Send Again (Chase's click only)

  /// ⟲ One click, one send: the dispatcher calls the Send Again wrapper once, only for `.messageResend`, and Retry
  /// once, for `.messageRetry`.
  func testSendAgainIsCalledOnceFromItsOwnCase() throws {
    let code = try Self.code(Self.dispatcher)
    XCTAssertEqual(Self.count("resend(message:", in: code), 1)
    XCTAssertEqual(Self.count("retry(message:", in: code), 1)
    let service = try Self.body(after: "private func runService(", in: code)
    XCTAssertTrue(service.contains("case .messageResend:\n      messaging.resend(message: message)"), service)
    XCTAssertTrue(service.contains("case .messageRetry:\n      messaging.retry(message: message)"), service)
  }

  /// ⟲ A loop step only while this process delivers: `kick(_:in:)` guards `isDelivering` itself, so a Send Again or a
  /// Retry stored while delivery turned off waits for the tick.
  func testKickGuardsIsDelivering() throws {
    let kick = try Self.body(after: "func kick(_ recipient: AgentID, in project: ProjectKey", in: Self.code(Self.messaging))
    XCTAssertTrue(kick.contains("guard isDelivering, let loop = loops[project] else { return }"), kick)
  }

  /// ⟲ Send Again builds the project's book off the main actor and passes the same search Retry does.
  func testTheSendAgainWrapperSearchesAsRetryDoes() throws {
    let resend = try Self.body(after: "func resend(message id: UUID", in: Self.code(Self.actions))
    XCTAssertTrue(resend.contains("guard isDelivering, let layout = hub.layout else { return done(.notRun(offText)) }"))
    XCTAssertTrue(resend.contains("await OwnThread.run { AgentAddressBook(project: project, agents: agents.map(\\.messagingAgent)) }"))
    XCTAssertTrue(resend.contains("try await ledger.resend(id, book: book, search: promptSearch(layout), now: Date())"))
    XCTAssertTrue(resend.contains("kick(stored.recipient, in: project)"))
    let retry = try Self.body(after: "func retry(message id: UUID", in: Self.code(Self.actions))
    XCTAssertTrue(retry.contains("try await ledger.retry(id, search: promptSearch(layout), now: Date())"))
  }

  // MARK: The one poster and the sweep (U2 #5)

  /// ⟲ Every agent notice goes through `AgentNotice.post` with what it is about; nothing else in the App posts one.
  func testEveryAgentNoticeGoesThroughTheOnePosterWithItsOwner() throws {
    var posts = 0
    for (path, code) in try Self.appSources() where path != Self.notice {
      let count = Self.count("AgentNotice.post(", in: code)
      posts += count
      XCTAssertEqual(Self.count("about: .", in: code) >= count, true, "\(path): a post without its owner")
      XCTAssertFalse(code.contains("AgentNoticeCategory.identifier"), "\(path) posts an agent notice by itself")
    }
    XCTAssertEqual(posts, 7, "rotation ×3, limit, failover, message, Codex conversation")
    let post = try Self.body(after: "static func post(", in: Self.code(Self.notice))
    XCTAssertTrue(post.contains("map = map.posting(id: id, post)"))
  }

  /// ⟲ The sweep never reads delivered notifications back, and it takes EVERY ask of the fold — not only the visible
  /// ones, so Later or Dismiss in the bubble never removes a notice.
  func testTheSweepUsesTheMapAndEveryAskNeverReadingBack() throws {
    let notice = try Self.code(Self.notice)
    XCTAssertFalse(notice.contains("getDeliveredNotifications"))
    let sweep = try Self.body(after: "static func sweep(", in: notice)
    XCTAssertTrue(sweep.contains("let sweep = map.sweep(liveAsks: liveAsks)"))
    XCTAssertTrue(sweep.contains("removeDeliveredNotifications(withIdentifiers: sweep.remove)"))
    let refresh = try Self.body(after: "func refresh()", in: Self.code(Self.service))
    XCTAssertTrue(refresh.contains("AgentNotice.sweep(liveAsks: Set(fold.asks.map(\\.id)))"))
  }

  /// ⟲ A sweep follows EVERY board publish or clear, one main-actor turn later (a post and its banner's publish in one
  /// turn are never split): the board's change observer asks for a coalesced refresh, never a synchronous one.
  func testEveryBoardChangeAsksForOneLaterRefresh() throws {
    let code = try Self.code(Self.service)
    let start = try Self.body(after: "func start()", in: code)
    XCTAssertTrue(start.contains("addChangeObserver { [weak self] _ in self?.sourcesChanged() }"))
    XCTAssertTrue(start.contains("onAlertsChanged = { [weak self] in self?.sourcesChanged() }"))
    let changed = try Self.body(after: "func sourcesChanged()", in: code)
    XCTAssertTrue(changed.contains("guard isStarted, gate.changed() else { return }"))
    XCTAssertTrue(changed.contains("Task { @MainActor [weak self] in\n      self?.gate.running()\n      self?.refresh()"))
    XCTAssertTrue(try Self.body(after: "func stop()", in: code).contains("removeChangeObserver(boardObserver)"))
  }

  // MARK: Cues (U2 #6)

  /// ⟲ Per snapshot: `asksWaiting` first, then the fold's cues, then ONE sound call with the fold's new count.
  func testTheCuesFollowTheFoldInOrder() throws {
    let refresh = try Self.body(after: "func refresh()", in: Self.code(Self.service))
    XCTAssertTrue(refresh.contains("let fold = CorcAskFold.fold("))
    XCTAssertEqual(Self.count("sounds.policy.newAsksAppeared(count: fold.newCount, isEnabled: sounds.isEnabled)", in: refresh), 1)
    let waiting = try XCTUnwrap(refresh.range(of: "panel.asksWaiting(fold.visible.count)"))
    let cues = try XCTUnwrap(refresh.range(of: "if let cue = fold.cue { play(cue) }"))
    XCTAssertTrue(waiting.lowerBound < cues.lowerBound)
  }

  // MARK: FailoverConfirm (U2 #4)

  /// ⟲ The confirm targets the workspace window or runs app-modal, never the key window (Corc's panel may be it), and
  /// one confirm at a time.
  func testTheConfirmTargetsTheWorkspaceWindowOrRunsAppModal() throws {
    let code = try Self.code(Self.confirm)
    XCTAssertFalse(code.contains("NSApp.keyWindow"))
    XCTAssertFalse(code.contains("NSApp.mainWindow"))
    let ask = try Self.body(after: "static func ask(", in: code)
    XCTAssertTrue(ask.contains("if let window, CorcConfirmPlacement.of(workspace: facts(window)) == .sheetOnWorkspaceWindow {"))
    XCTAssertTrue(ask.contains("guard !isAsking else {"))
    XCTAssertTrue(try Self.body(after: "private static func workspaceWindow()", in: code).contains("corc?.asks.workspaceWindow"))
    XCTAssertTrue(try Self.code(Self.waiting).contains("var workspaceWindow: NSWindow? { shownGrid?.window }"))
  }

  // MARK: The sources

  /// The waiting asks read the policy's alerted panes; the failed-message asks cover this run (the ids the notice
  /// posted), and only the bubble's view closing cancels a question.
  func testTheSourcesReadWhatTheFieldMapSays() throws {
    let reader = try Self.code(Self.reader)
    XCTAssertTrue(reader.contains("dependencies.waitingAlerts.policy.alertedPanes"))
    XCTAssertTrue(reader.contains("let isThisRun = messaging.closedThisRun.contains(message.id)"))
    XCTAssertTrue(reader.contains("closedThisRun: isThisRun,"))
    XCTAssertTrue(try Self.code(Self.waiting).contains("private(set) var policy = WaitingAlertPolicy()"))
    let notify = try Self.body(after: "private func notifyNewlyClosed(", in: Self.code(Self.messaging))
    XCTAssertTrue(notify.contains("closedThisRun.insert(message.id)"))
  }

  // MARK: The places (corc1, 2026-10-28: open the existing places)

  /// ⟲ ✓ Show on a message opens the Agents sheet at Messages, in the message's project, once that project shows (a
  /// switch would close it otherwise); the workspace takes the request once, and not over another sheet.
  func testShowOnAMessageOpensTheMessagesTab() throws {
    let show = try Self.body(after: "private func showMessage(", in: Self.code(Self.dispatcher))
    XCTAssertTrue(show.contains("selectProject(root)"))
    XCTAssertTrue(
      show.contains(
        "whenProjectShows(root, orSay: .messagesNotOpened) {\n      AgentsSheetRequests.shared.open(.messages, projectID: root, at: Date())"))
    let workspace = try Self.code(Self.workspace)
    XCTAssertTrue(workspace.contains(".onChange(of: AgentsSheetRequests.shared.pending, initial: true) { takeAgentsSheetRequest() }"))
    let take = try Self.body(after: "private func takeAgentsSheetRequest()", in: workspace)
    XCTAssertTrue(take.contains("guard let tab = AgentsSheetRequests.shared.take(for: project.id, at: Date()) else { return }"))
    XCTAssertTrue(take.contains("guard model.agentLauncher != nil, !model.mainWindowSheets.isSheetUp else { return }"))
    XCTAssertTrue(take.contains("agentsTab = tab\n    showingAgentLaunch = true"))
    XCTAssertTrue(workspace.contains("onDismiss: { agentsTab = .launch }"))
    XCTAssertTrue(workspace.contains("AgentsSheet(project: project, launcher: agentLauncher, usage: model.usage, initialTab: agentsTab)"))
    XCTAssertTrue(try Self.code(Self.agentsSheet).contains("_tab = State(initialValue: initialTab)"))
    let request = try Self.body(after: "func take(for projectID: ProjectContext.ID, at now: Date)", in: workspace)
    XCTAssertTrue(request.contains("pending = nil"), "taken once")
    XCTAssertTrue(request.contains("now.timeIntervalSince(request.at) < Self.lifetime ? request.tab : nil"), "never late")
  }

  /// ⟲ ✓ Review on a playbook goes through the playbook notification's own route, which selects the row.
  func testReviewOnAPlaybookTakesThePlaybookRoute() throws {
    let review = try Self.body(after: "private func reviewPlaybook(", in: Self.code(Self.dispatcher))
    XCTAssertTrue(review.contains("PlaybookNotificationRoute.open(run: row.lastRun?.run ?? PlaybookRunRef(playbook: row.key, runID: \"\"))"))
    let open = try Self.body(after: "private func open(_ route: CorcAskRoute)", in: Self.code(Self.dispatcher))
    XCTAssertTrue(open.contains("case .openPlaybook(let key):\n      reviewPlaybook(key)"))
  }

  // MARK: The bubble's parts (corc1's ruling and addendum 4)

  /// ⟲ A click on Corc, Escape and the panel resigning key go through the model; only its explicit close cancels the
  /// question (never `onDisappear`: U1 hides the bubble, it does not remove it).
  func testTheQuestionPartOpensAndClosesThroughTheModel() throws {
    let service = try Self.code(Self.bubbleService)
    XCTAssertTrue(try Self.body(after: "func avatarClicked()", in: service).contains("questionPart(.avatarClicked)"))
    let part = try Self.body(after: "func questionPart(_ event: CorcQuestionPartEvent)", in: service)
    XCTAssertTrue(part.contains("if asks.questionPart(event, state: questionPartState) { questions.cancel() }"))
    let view = try Self.code(Self.view)
    XCTAssertFalse(view.contains(".onDisappear"), "U1 hides the bubble: onDisappear may never fire")
    XCTAssertTrue(view.contains("questions.questionView()"))
    let exit = try Self.body(after: ".onExitCommand", in: view)
    XCTAssertTrue(exit.contains("CorcPanelWindow.acceptsQuestionExitCommand(for: NSApp.currentEvent)"))
    XCTAssertTrue(exit.contains("bubble.questionPart(.escape)"))
    XCTAssertTrue(view.contains("if old == .key, new != .key { bubble.questionPart(.resignedKey) }"))
    XCTAssertTrue(view.contains("if layout.isEmpty {\n      Color.clear.frame(width: 0, height: 0)"), "nothing to draw measures zero")
    XCTAssertTrue(view.contains("if layout.showsQuestion {"))
  }

  /// ⟲ The panel is told after every model change that can change the bubble's size — a fold, "N more", a question-part
  /// event — and when the bubble's own size changes (U3's answer); never from a view's body.
  func testThePanelHearsEverySizeChange() throws {
    let service = try Self.code(Self.service)
    XCTAssertTrue(try Self.body(after: "func refresh()", in: service).contains("contentMaybeChanged()"))
    let part = try Self.body(after: "func questionPart(_ event: CorcQuestionPartEvent, state:", in: service)
    XCTAssertTrue(part.contains("bubble = change.model\n    contentMaybeChanged()"))
    XCTAssertTrue(try Self.body(after: "func stackToggled(", in: Self.code(Self.dispatcher)).contains("contentMaybeChanged()"))
    let told = try Self.body(after: "func contentMaybeChanged()", in: service)
    XCTAssertTrue(told.contains("guard now != toldLayout else { return }"))
    XCTAssertTrue(told.contains("onContentChange?()"))
    let observe = try Self.body(after: "func observeContentChanges(", in: Self.code(Self.bubbleService))
    XCTAssertTrue(observe.contains("asks.onContentChange = onChange\n    followQuestionPart()"))
    let follow = try Self.body(after: "private func followQuestionPart()", in: Self.code(Self.bubbleService))
    XCTAssertTrue(follow.contains("if questionPartState != toldState { asks.contentGeometryChanged() }"), "an answer shown or cleared")
    let body = try Self.body(after: "var body: some View", in: Self.code(Self.view))
    XCTAssertFalse(body.contains("contentMaybeChanged") || body.contains("onContentChange"), "never from a body")
    XCTAssertTrue(
      try Self.code(Self.view).contains(".onGeometryChange(for: CGSize.self) { $0.size } action: { _ in asks.contentGeometryChanged() }"))
  }

  /// ⟲ The question part's state is U3's read-only members (corc1's addendum 6): computed gets over the draft, composition and
  /// phase, no setter, no side effect. The bubble reads them through `CorcQuestionPartReading`.
  func testTheQuestionPartReadIsReadOnly() throws {
    let answers = try Self.code("App/Sources/Corc/Answers/CorcAnswersService.swift")
    XCTAssertTrue(
      answers.contains(
        "extension CorcAnswersService: CorcQuestionPartReading {\n"
          + "  var isTypingOrWaiting: Bool { flow.isTypingOrWaiting }\n"
          + "  var isShowingAnswer: Bool { if case .shown = flow.phase { true } else { false } }\n}"))
    XCTAssertEqual(Self.count("var isTypingOrWaiting:", in: answers), 1)
    XCTAssertEqual(Self.count("var isShowingAnswer:", in: answers), 1)
    let reading = try Self.code("\(Self.bubble)/CorcQuestionPartReading.swift")
    XCTAssertTrue(reading.contains("var isTypingOrWaiting: Bool { get }"))
    XCTAssertTrue(reading.contains("var isShowingAnswer: Bool { get }"))
    let state = try Self.body(after: "private var questionPartState: CorcQuestionPartState", in: Self.code(Self.bubbleService))
    XCTAssertTrue(
      state.contains(
        "return CorcQuestionPartState(isTypingOrWaiting: reader.isTypingOrWaiting, isShowingAnswer: reader.isShowingAnswer)"))
  }

  /// ⟲ "New ask: {words}" is Corc's only new-ask announcement, from the fold (an ask waiting at launch included).
  func testTheNewAskAnnouncementComesFromTheFoldOnly() throws {
    let refresh = try Self.body(after: "func refresh()", in: Self.code(Self.service))
    XCTAssertTrue(refresh.contains("if let announcement = fold.announcement { announce(announcement) }"))
    var posts = 0
    for (_, code) in try Self.appSources() { posts += Self.count(".announcementRequested", in: code) }
    XCTAssertEqual(posts, 1, "one new-ask announcement in the App")
  }

  // MARK: review-u2 fix round 1

  /// ⟲ SHOULD-2 and #81: expanded asks move in a clipped viewport without a native scroll hit surface.
  /// The cap still protects the question part and Show less stays reachable outside the viewport.
  func testTheExpandedStackScrollsWithShowLessOutside() throws {
    let view = try Self.code(Self.view)
    let stack = try Self.body(after: "private struct CorcAskStackView: View", in: view)
    let expanded = try Self.body(after: "if layout.canCollapse {", in: stack)
    XCTAssertTrue(expanded.contains(".corcAskViewport(bound: scrollCap"), "only expanded asks use the clipped viewport")
    XCTAssertFalse(view.contains("forcesScroll"))
    XCTAssertFalse(view.contains("ScrollView("), "no native scroll view in the ask bubble")
    XCTAssertTrue(view.contains("scrollCap: min(baseCap, split.asks)"), "the budget still caps the expanded stack")
    let scroll = try XCTUnwrap(stack.range(of: ".corcAskViewport(bound: scrollCap"))
    let footer = try XCTUnwrap(stack.range(of: "      footer\n"))
    XCTAssertTrue(scroll.lowerBound < footer.lowerBound)
    XCTAssertFalse(expanded.contains("footer"), "Show less inside the viewport")
    XCTAssertTrue(view.contains("static let stackCap: CGFloat = 300"))
  }

  /// The host test moves a focused button after a reorder. The production ask rows must keep each ask's
  /// identity across that move and notify the focus helper that its position changed.
  func testExpandedAskFocusFollowsAskIdentityAndOrder() throws {
    let view = try Self.code(Self.view)
    XCTAssertTrue(view.contains("ForEach(Array(layout.asks.enumerated()), id: \\.element.id)"))
    XCTAssertTrue(view.contains("orderKey: AnyHashable(layout.asks.map(\\.id))"))
    XCTAssertEqual(Self.count(".corcRevealOnKeyboardFocus(in: innerViewport, revealOn: orderKey)", in: view), 3)
  }

  /// ⟲ LOW-4, LOW-6, LOW-7, LOW-8: the unreadable-playbooks ask opens through the menu bar's opener; every note is
  /// said to VoiceOver once, when set; a sheet route runs showPane once and a give-up says so; a file in a project the
  /// app does not list is never opened.
  func testTheLowFixesAreWired() throws {
    let dispatcher = try Self.code(Self.dispatcher)
    let open = try Self.body(after: "private func open(_ route: CorcAskRoute)", in: dispatcher)
    let banner = try XCTUnwrap(open.range(of: "case .openPlaybooksBanner:"))
    let settings = try XCTUnwrap(open.range(of: "case .openNotificationSettings:"))
    XCTAssertTrue(open[banner.upperBound..<settings.lowerBound].contains("PlaybookNotificationRoute.showWindow()"))
    for path in try CorcPin.swiftFiles(under: Self.bubble) {
      XCTAssertFalse(try Self.code(path).contains("openWindow"), "\(path) holds a window opener of its own")
    }
    let say = try Self.body(after: "func say(_ note: String?)", in: Self.code(Self.service))
    XCTAssertTrue(say.contains("if let note { announce(note) }"))
    XCTAssertFalse(try Self.body(after: "private func openSheet(", in: dispatcher).contains("showPane("))
    let wait = try Self.body(after: "private func whenProjectShows(", in: dispatcher)
    XCTAssertTrue(wait.contains("self?.say(giveUp.filled())"))
    // review-u2 R2-N2: a pane route and a Messages route each say their own give-up.
    XCTAssertTrue(try Self.body(after: "private func openSheet(", in: dispatcher).contains("whenProjectShows(project, orSay: .paneNotOpened)"))
    XCTAssertTrue(try Self.body(after: "private func showMessage(", in: dispatcher).contains("whenProjectShows(root, orSay: .messagesNotOpened)"))
    XCTAssertTrue(open.contains("guard dependencies.projects().contains(where: { $0.id == tab.projectID }) else {"))
    XCTAssertTrue(open.contains("return say(CorcBubbleWords.fileNotOpened.filled())"))
  }

  /// ⟲ LOW-11: refreshDisplay and the notices use ONE pane rule.
  func testTheBannerPaneRuleIsShared() throws {
    let agents = try Self.code("App/Sources/Orchestration/Rotation/RotationService+Agents.swift")
    XCTAssertTrue(try Self.body(after: "func refreshDisplay(_ agent: AgentID)", in: agents).contains("let pane = bannerPane(of: agent)"))
    XCTAssertTrue(try Self.body(after: "private func statusChanged(", in: agents).contains("let pane = bannerPane(of: agent)"))
    XCTAssertEqual(Self.count(".flatMap { hub.agent(ofPane: $0) != nil ? $0 : nil }", in: agents), 1)
  }

  /// ⟲ (lane-raise K2) "N more", "Show less" and an ask's other choices are drawn by SwiftUI in the bubble host
  /// (`CorcLinkButtonStyle`). SwiftUI's `.link` style is an AppKit button that takes the press itself, so a press on
  /// it raised the docked workspace window. No Corc file uses `.link`.
  func testTheBubblesLinkButtonsAreDrawnInTheHost() throws {
    let view = try Self.code(Self.view)
    XCTAssertEqual(Self.count(".buttonStyle(CorcLinkButtonStyle())", in: view), 3)
    XCTAssertTrue(view.contains("Button(more) { onToggle(true) }\n              .buttonStyle(CorcLinkButtonStyle())"))
    XCTAssertTrue(view.contains("Button(CorcBubbleWords.less.filled()) { onToggle(false) }.buttonStyle(CorcLinkButtonStyle())"))
    XCTAssertTrue(view.contains("button(other, mark: \"\").buttonStyle(CorcLinkButtonStyle())"))
    for path in try CorcPin.swiftFiles(under: "App/Sources/Corc") {
      XCTAssertFalse(try Self.code(path).contains(".buttonStyle(.link)"), "\(path) uses SwiftUI's AppKit link button")
    }
  }
}
