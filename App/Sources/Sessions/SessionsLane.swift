import AppKit
import CommandOSShell
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SettingsCore
import SwiftUI
import TerminalCore
import ThemeCoreSwiftUI

/// WS-B's `SessionPaneHosting` conformer. `launchEnvironment` is injected by the integration lane
/// (AppModel's real `ProcessLaunchEnvironment` instance) — this type never resolves its own
/// environment, matching the wiring contract in `_SessionsLane.swift`.
///
/// One `SessionRegistry` is shared across every project for shell sessions; each pane carries its
/// project, and `ProjectSessionsView` lists only its own project's panes. Agents go through the app's
/// one shared `AgentLauncher` (injected, the same instance the "Agents…" sheet uses) so they are
/// tracked and persisted for relaunch no matter where they were launched. `TerminalViewStore.shared`
/// holds the one persistent terminal view per pane, across projects. All session/launcher/scrollback/status
/// logic lives in `SessionPaneCore` and is unit-tested there; this type only builds the dependencies
/// and hands back a view.
public final class SessionsLane: SessionPaneHosting {
  private let registry: SessionRegistry
  private let agentLauncher: AgentLauncher
  /// The app-wide monitor (started by `AppModel` at launch); grids tell it when a pane is focused.
  private let waitingAlerts: WaitingAlertMonitor
  private let launchEnvironment: ProcessLaunchEnvironment
  /// The app's live usage (AppModel's one instance) — for the New Session popover's routing advice (S4).
  private let usage: UsageStore
  /// The recent projects' folders (AppModel's recents): the Worktrees sheet never removes a copy holding one.
  private let recentProjectFolders: @MainActor () -> [String]

  init(
    launchEnvironment: ProcessLaunchEnvironment, agentLauncher: AgentLauncher, waitingAlerts: WaitingAlertMonitor,
    usage: UsageStore, recentProjectFolders: @escaping @MainActor () -> [String]
  ) {
    // Shell panes answer color queries too, like agents: a codex started by hand in a shell pane
    // otherwise never draws (see `TerminalColorQueryResponder`).
    self.registry = SessionRegistry(
      launcher: SessionLauncher(
        launchEnvironment: launchEnvironment, environmentAtLaunch: TerminalThemeState.launchEnvironment),
      answeringColorQueriesFrom: TerminalThemeState.liveColors)
    self.agentLauncher = agentLauncher
    self.waitingAlerts = waitingAlerts
    self.launchEnvironment = launchEnvironment
    self.usage = usage
    self.recentProjectFolders = recentProjectFolders
  }

  /// The New Session form's last pick, shared by every project's pane. Built on first use (the
  /// Settings defaults it reads are main-actor state). A provider change re-picks the account in the
  /// draft itself, with this Mac's accounts and the live usage advice, so it also happens while no
  /// project is open.
  @MainActor private lazy var draft: NewSessionDraft = {
    let toolchain = AgentToolchainConfiguration.current
    return NewSessionDraft(
      settings: .shared, selection: AgentToolchainConfiguration.defaultLaunchSelection,
      accounts: NewSessionAccounts(
        seed: { toolchain.workspaceSelection(for: $0, keeping: $1) },
        suggestion: { [usage] provider, anchor, model in
          usage.launchAdvice(provider: provider, pick: anchor, model: model, toolchain: toolchain).suggestion
        }),
      refreshUsage: { [usage] in Task { await usage.refresh() } })
  }()

  /// Panes to focus when their project shows: "Go to “A”" in the sign-in alert (R15) switches projects,
  /// so A's grid takes the request when it is built.
  @MainActor private lazy var focusRequests = PaneFocusRequests()

  /// Corc's bubble ("Show" on a pane ask): focus pane `paneID` when `projectID`'s grid shows. The same request
  /// R15's "Go to" makes; the caller selects or opens the project too.
  @MainActor
  func requestFocus(_ paneID: UUID, in projectID: ProjectContext.ID) {
    focusRequests.request(paneID, in: projectID)
  }

  /// Every shell pane, across all projects (running or exited).
  var shellPanes: [SessionPane] {
    registry.activeSessionIDs.compactMap(registry.pane)
  }

  /// Snapshot runs only (`Snapshot/`): a shell pane running a scripted command in `project`, shown
  /// like a shell launched from the New Session popover.
  @discardableResult
  func launchScripted(_ request: SessionLaunchRequest, label: String, project: ProjectContext) throws -> UUID {
    try registry.create(
      request: request, metadata: SessionPaneMetadata(kind: .shell, label: label, projectID: project.id))
  }

  /// The Agents… sheet's "Sign in" (PP4): the provider's own sign-in command in a shell pane of
  /// `project` — in its grid, and shown in the sheet like a launched agent.
  @MainActor
  func launchSignIn(_ subscription: Subscription, project: ProjectContext) throws -> SessionPane? {
    registry.pane(try SignInPane.launch(subscription, project: project, registry: registry, usage: usage))
  }

  /// A shell pane by id, while it is registered.
  func shellPane(_ id: UUID) -> SessionPane? {
    registry.pane(id)
  }

  @MainActor
  public func sessionPane(for project: ProjectContext) -> AnyView {
    // `.id`: a different project gets a fresh view (and grid state), never the last project's.
    AnyView(
      ProjectSessionsView(
        project: project, registry: registry, agentLauncher: agentLauncher, waitingAlerts: waitingAlerts,
        store: .shared, launchEnvironment: launchEnvironment, usage: usage, draft: draft,
        focusRequests: focusRequests, recentProjectFolders: recentProjectFolders
      )
      .id(project.id))
  }
}

/// Per-project Sessions pane: `SessionGridView`, which shows every pane of the project (shells and
/// agents) with a status header, and the New Session toolbar popover (`NewSessionForm`). Sessions can be a configurable LOCAL process
/// (untracked, via `registry`) or a REAL claude/codex CLI launched via `agentLauncher` — the ONE
/// agent-launch path, the same launcher the "Agents…" toolbar sheet
/// (`App/Sources/Orchestration/AgentLaunchView.swift`) uses, so it lands in the multi-agent list and the
/// relaunch store. The form starts on the Settings defaults (kind, shell program, provider, model); a
/// changed default never changes a form this pane already showed.
struct ProjectSessionsView: View {
  let project: ProjectContext
  let registry: SessionRegistry
  let agentLauncher: AgentLauncher
  /// Live usage per account, for the routing advice (S4).
  let usage: UsageStore
  /// What a shell inherits — read for what an inherited agent marker brought along.
  private let launchEnvironment: ProcessLaunchEnvironment

  @State private var grid: SessionGridModel
  /// The New Session form's kind, command, provider, account and model — one for every project, so
  /// the form keeps the last pick.
  @Bindable var draft: NewSessionDraft
  /// Panes to focus when this project shows (R15's "Go to").
  let focusRequests: PaneFocusRequests
  @State private var launchError: String?
  /// Non-blocking: the agent launched, but something (e.g. saving it for relaunch) did not work.
  @State private var launchWarning: String?
  /// The user's Where pick; nil follows the P1 default (see `LaunchLocation.resolved`).
  @State private var locationChoice: LaunchLocation?
  /// Optional name for an Own copy — becomes its `cos/<name>` branch and folder.
  @State private var copyName = ""
  /// Another agent is live in this folder right now (re-read on every refresh).
  @State private var isFolderOccupied = false
  @State private var ownCopyLaunch = OwnCopyLaunchState()
  /// An agent starting in this folder, off the main thread (K1c): Launch is off until it is up or has failed.
  @State private var folderLaunch = FolderLaunchState()
  /// A shell launch waiting for the login environment (only in the first seconds after app launch, with
  /// a slow rc file): Launch is off and the bar says so until the shell starts or fails, so a second
  /// click cannot make a second shell (review-lows LOW-2).
  @State private var isStartingShell = false
  /// P7: launching into a folder another agent is working in asks first — the form's launch, or a cell's
  /// Relaunch ask's "Use <other>" (review-hres S7). Each ask is a new presentation (`askSharedFolder`, SH2).
  @State private var sharedFolder = SharedFolderQuestion<SharedFolderStart>()
  /// R15: Sign In… while the account's sign-in is open in another project asks what to do.
  @State private var signInElsewhere: SignInElsewhereAsk?
  /// P5: this project's Own copies — listed, reviewed, and removed from the "Worktrees (N)" sheet.
  @State private var worktrees: WorktreesModel
  /// Its Playbooks service: playbook runs' copies count as this project's in "Worktrees (N)" (O7).
  @Environment(AppModel.self) private var app
  @State private var isShowingWorktrees = false
  /// The New Session popover (toolbar + button, Sessions ▸ New Session…, ⌘T).
  @State private var isShowingNewSession = false
  /// False while the project's folder is missing: New Session and ⌘T are off (QA pass 5 B6), and a
  /// popover already open launches nothing (review LOW-2).
  @Environment(\.offersNewSessions) private var offersNewSessions

  private let toolchain = AgentToolchainConfiguration.current
  /// How often the grid re-reads the registries and re-classifies every header.
  private static let refreshInterval = Duration.seconds(1)

  init(
    project: ProjectContext, registry: SessionRegistry, agentLauncher: AgentLauncher,
    waitingAlerts: WaitingAlertMonitor, store: TerminalViewStore, launchEnvironment: ProcessLaunchEnvironment,
    usage: UsageStore, draft: NewSessionDraft, focusRequests: PaneFocusRequests,
    recentProjectFolders: @escaping @MainActor () -> [String]
  ) {
    self.project = project
    self.draft = draft
    self.focusRequests = focusRequests
    self.registry = registry
    self.agentLauncher = agentLauncher
    self.usage = usage
    self.launchEnvironment = launchEnvironment
    _worktrees = State(
      initialValue: WorktreesModel(
        project: project, agentLauncher: agentLauncher, launchEnvironment: launchEnvironment,
        recentProjectFolders: recentProjectFolders))
    _grid = State(
      initialValue: SessionGridModel(
        project: project, registry: registry, agentLauncher: agentLauncher, waitingAlerts: waitingAlerts,
        store: store, relaunchReadiness: { ProviderReadinessSource(usage: usage).relaunchReadiness(for: $0) },
        refreshUsage: { Task { await usage.refresh() } }))
  }

  /// Why the current launch cannot start (shown beside the disabled Launch button); `nil` when it can.
  /// A shell's Command follows Settings ▸ General's rule — one program name, no arguments, no path —
  /// so a blank field never launches a dead session.
  private var launchBlockedReason: String? {
    switch draft.launchKind {
    case .agent:
      return toolchain.launchBlockedReason(for: draft.provider)
    case .shell:
      guard case .failure(let problem) = ShellProgramRule.validate(draft.commandName) else { return nil }
      return problem.message
    }
  }

  /// Why nothing can start here: the project's folder is missing (review LOW-2). The popover, or the P7
  /// question, may have been up before it went. nil while the folder is there.
  private var folderBlockedReason: String? {
    MissingFolderLaunchGate.blockedReason(offersNewSessions: offersNewSessions, projectName: project.name)
  }

  private var location: LaunchLocation {
    LaunchLocation.resolved(choice: locationChoice, isFolderOccupied: isFolderOccupied)
  }

  private var isOwnCopyAgent: Bool {
    draft.launchKind == .agent && location == .ownCopy
  }

  /// Routing advice for the current pick (S4): badges, hints, and the at-limit warning.
  private var advice: LaunchAdvice {
    usage.launchAdvice(
      provider: draft.provider, pick: draft.selection.workspace, model: draft.model, toolchain: toolchain)
  }

  /// Each provider's readiness and usage limit now, for what New Session asks (R11, R12) and for a
  /// "Use Codex" click's check (R13).
  private var readiness: LaunchReadiness {
    ProviderReadinessSource(usage: usage).launchReadiness
  }

  /// The facts for the account a cell's Relaunch ask is about (R23), while one shows.
  private var relaunchAskReadiness: LaunchReadiness? {
    grid.relaunchAsk.subscription.map { ProviderReadinessSource(usage: usage).relaunchReadiness(for: $0) }
  }

  /// The agent controls opened (PP4, A8; Chase's Q2 answer): first the form decides what to ask about
  /// its provider — which may put a provider the last ask switched back on its default — then the first
  /// opening, app-wide, may take usage advice's pick (S4).
  private func agentControlsOpened() {
    draft.agentControlsOpened(readiness: readiness)
    draft.selection.opened(suggestion: advice.suggestion)
  }

  var body: some View {
    VStack(spacing: 0) {
      // An Own-copy launch (creating the copy takes seconds), or a shell waiting for the login
      // environment, runs on after the popover closes: say so here until it is up or has failed.
      if let status = launchStatusText {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          metadataText(status, isWarning: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
      }
      // Banners, not a `content` branch: a failed launch must stay visible while another pane is
      // selected (otherwise the Launch click looks dead). Each can be dismissed.
      if let launchError {
        SessionBanner(text: "Launch failed: \(launchError)", tint: ThemeRoleStyle(.errorText)) { self.launchError = nil }
      }
      if let launchWarning {
        SessionBanner(text: launchWarning, tint: ThemeRoleStyle(.warning)) { self.launchWarning = nil }
      }
      if let actionMessage = grid.actionBanner.message {
        SessionBanner(text: actionMessage, tint: ThemeRoleStyle(.errorText)) { grid.dismissActionBanner() }
      }
      SessionGridView(
        grid: grid, onNewSession: openNewSession,
        isLaunching: isStartingShell || ownCopyLaunch.isBusy || folderLaunch.isBusy)
        // History's Resume ask (CT-151, R23) signs in and switches as a cell's Relaunch ask does.
        .environment(
          \.historyResumeAskActions,
          HistoryResumeAskActions(
            isOwnCopy: { [agentLauncher] in agentLauncher.worktree(of: $0) != nil }, signIn: signInAfterPopover,
            useOtherStart: { useOtherStart(agentOf: $0, replacing: nil) }, useOther: useOtherFromHistory))
    }
    // The theme's text colors, inside this view so its grid and launch state survive a theme switch.
    // Before `.toolbar`: toolbar items and the New Session popover keep the system's (A14.1).
    .cockpitContentForeground()
    // A cell's Relaunch popover (R23), presented here — outside the content colors, so it keeps the
    // system's (A14.1, corc LOW-1) — at that cell's Relaunch button.
    .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
      RelaunchAskPresenter(anchors: anchors, session: grid.relaunchAsk.session, onDismiss: grid.relaunchAskClosed) {
        relaunchAskView
      }
    }
    // No always-on bar: the layout switch, Worktrees and New Session are window toolbar items, and
    // each is also in the Sessions menu.
    .toolbar { sessionsToolbar }
    .focusedSceneValue(\.newSessionPopover, offersNewSessions ? $isShowingNewSession : nil)
    .focusedSceneValue(\.worktreesSheet, $isShowingWorktrees)
    .focusedSceneValue(\.sessionGrid, grid)
    // The agent controls "open" when the popover shows on Agent, or switches to Agent while it shows.
    // Only the first opening, app-wide, may take usage advice's pick; after that the form keeps the
    // last pick (owner ruling 2026-09-30). New facts never move it.
    .onChange(of: isShowingNewSession) { _, isShowing in
      if isShowing {
        // A new showing starts closed: a project switch while the last one showed may have left it open.
        draft.closed()
        if draft.launchKind == .agent { agentControlsOpened() }
      } else {
        draft.closed()
      }
    }
    // The draft outlives this view: a project switch (⌃⌘1–9) while the popover shows tears the view down
    // with no `onChange`, so close the draft's form here too (review M2).
    .onDisappear { draft.closed() }
    .onChange(of: draft.launchKind) { _, kind in
      if isShowingNewSession, kind == .agent { agentControlsOpened() }
    }
    .onChange(of: advice.suggestion) { _, suggestion in
      draft.selection.adviceChanged(suggestion: suggestion)
    }
    // A reading while the form shows may only withdraw a stale ask (R2); it never adds one.
    .onChange(of: readiness) { _, readiness in
      draft.readinessChanged(readiness)
    }
    // The same for a cell's Relaunch ask, about its session's own account (R23).
    .onChange(of: relaunchAskReadiness) { _, readiness in
      if let readiness { grid.relaunchReadinessChanged(readiness) }
    }
    // Its own task: the count's git calls never hold up the grid's first refresh.
    .task { await worktrees.refreshCount(playbooks: app.playbooks) }
    // An Own copy started from the Agents… sheet: the count reads the copies again, as after New Session's.
    .onReceive(NotificationCenter.default.publisher(for: .ownCopyStartedFromAgentsSheet)) { _ in
      Task { await worktrees.refreshCount(playbooks: app.playbooks) }
    }
    .task {
      while !Task.isCancelled {
        grid.refresh()
        // After the refresh, which puts the pane in the grid (R15's "Go to").
        if let id = focusRequests.take(for: project.id) { grid.focus(id) }
        isFolderOccupied = WorkspaceOverlap.isOccupied(
          project.url.path, byAnyOf: agentLauncher.liveLaunchDirectories())
        try? await Task.sleep(for: Self.refreshInterval)
      }
    }
    .sheet(isPresented: $isShowingWorktrees, onDismiss: {
      Task { await worktrees.refreshCount(playbooks: app.playbooks) }
    }) {
      WorktreesSheet(model: worktrees)
    }
    // `presenting:` hands each button its start, even if SwiftUI clears the state before the action runs
    // (review-hres L10). Cancel starts nothing.
    .confirmationDialog(
      WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: sharedFolder.start
    ) { start in
      Button(WorkspaceOverlap.useOwnCopyTitle) { launchInOwnCopy(start) }
      Button(WorkspaceOverlap.launchInFolderAnywayTitle) { launchInFolder(start) }
      Button("Cancel", role: .cancel) { sharedFolder.closed() }
    } message: { _ in
      Text(WorkspaceOverlap.warningMessage)
    }
    // R15: the account's sign-in is open in another project. "Go to" first: it starts nothing.
    .alert(
      signInElsewhere?.alert.title ?? "",
      isPresented: Binding(get: { signInElsewhere != nil }, set: { if !$0 { signInElsewhere = nil } }),
      presenting: signInElsewhere
    ) { ask in
      Button(ask.alert.goToTitle) { goToSignIn(ask) }
      Button(SignInElsewhere.startNewTitle) { startNewSignIn(ask) }
      Button("Cancel", role: .cancel) {}
    } message: { ask in
      Text(ask.alert.message)
    }
  }

  /// Grid / Single (a value choice, so segmented), Worktrees with its count, and the one prominent
  /// primary action, New Session, trailing. Its popover holds what the Sessions bar used to show.
  @ToolbarContentBuilder
  private var sessionsToolbar: some ToolbarContent {
    ToolbarItem {
      Picker("Layout", selection: $grid.mode) {
        // Named for VoiceOver: a bare symbol reads as its image name ("Grid View", "Rectangle").
        Image(systemName: "square.grid.2x2").accessibilityLabel("Grid").tag(SessionGridLayout.Mode.grid)
        Image(systemName: "rectangle").accessibilityLabel("Single").tag(SessionGridLayout.Mode.single)
      }
      .pickerStyle(.segmented)
      .help("Show every session, or only the focused one")
    }
    ToolbarItem {
      Button {
        isShowingWorktrees = true
      } label: {
        // Named "Worktrees"; only the count is drawn. The overflow menu and Text Only read
        // "Worktrees (N)" (`CountLabel`).
        CountLabel("Worktrees", systemImage: "square.on.square", count: worktrees.copyCount)
      }
      .accessibilityValue(worktrees.copyCount == 1 ? "1 own copy" : "\(worktrees.copyCount) own copies")
      .help("Worktrees: review and remove this project's Own copies (\(worktrees.copyCount))")
    }
    if #available(macOS 26.1, *) {
      newSessionItem.visibilityPriority(.high)
    } else {
      newSessionItem
    }
  }

  /// The popover hangs on this button for the toolbar click and for Sessions ▸ New Session… (⌘T)
  /// alike. It is the last toolbar item to move into the overflow menu.
  private var newSessionItem: some ToolbarContent {
    ToolbarItem(placement: .primaryAction) {
      Button("New Session", systemImage: "plus") { presentPopover($isShowingNewSession) }
        .labelStyle(.titleAndIcon)
        .primaryActionStyle()
        .help("Start a shell or an agent in this project (⌘T)")
        .disabled(!offersNewSessions)
        .popover(isPresented: $isShowingNewSession, arrowEdge: .bottom) {
          // A launch from the form runs on the main thread: its config lookups are kept fresh while it
          // shows (review-f2 N1).
          newSessionForm.keepingLaunchLookupsFresh(agentLauncher, directory: project.url.path)
        }
    }
  }

  private var newSessionForm: some View {
    NewSessionForm(
      kind: $draft.launchKind, commandName: $draft.commandName, provider: $draft.provider,
      accounts: toolchain.workspaces(for: draft.provider),
      account: Binding(get: { draft.selection.workspace }, set: { draft.selection.picked($0) }),
      accountTitle: { advice.pickerTitle(for: $0) },
      model: $draft.model,
      location: Binding(get: { location }, set: { locationChoice = $0 }),
      isFolderOccupied: isFolderOccupied, copyName: $copyName, providerStart: draft.providerStart,
      defaultProvider: app.settings.defaultProvider, canSignIn: folderBlockedReason == nil,
      onFix: fixFromPopover,
      onStartOnOther: { draft.startOnOtherProvider(now: readiness, makeDefault: $0) }, notes: formNotes,
      canLaunch: canLaunch, onLaunch: launchFromPopover)
  }

  /// Launch is on: the folder is there, the pick can launch, nothing is still starting, and no ask shows
  /// (corc, review-ask MED b: a CLI that is not ready would start a second login outside the sign-in
  /// sessions, never read readiness again, and could bill API credit through a key in the environment).
  private var canLaunch: Bool {
    folderBlockedReason == nil && launchBlockedReason == nil && !ownCopyLaunch.isBusy && !isStartingShell
      && !folderLaunch.isBusy && !draft.holdsLaunch
  }

  /// Why Launch is off, then — for an agent — why "Use Codex" did not switch (R13), the routing advice
  /// and the at-limit warning (S4). A missing folder comes first, whatever else shows. The ask already
  /// says why the provider cannot launch, so the "isn't installed on this Mac" line is not repeated
  /// under it.
  private var formNotes: [NewSessionForm.Note] {
    var notes: [NewSessionForm.Note] = []
    if let folderBlockedReason {
      notes.append(.init(text: folderBlockedReason, isWarning: false))
    }
    let isAgent = draft.launchKind == .agent
    if let launchBlockedReason, !isAgent || draft.providerStart == .quiet {
      notes.append(.init(text: launchBlockedReason, isWarning: false))
    }
    guard isAgent else { return notes }
    if let switchFailure = draft.switchFailure {
      notes.append(.init(text: switchFailure, isWarning: true))
    }
    if let adviceLine = advice.adviceLine(suggested: draft.selection.suggestedWorkspace) {
      notes.append(.init(text: adviceLine, isWarning: false))
    }
    // At the limit, Launch stays enabled: the CLI itself reports the limit.
    if let limitWarning = advice.limitWarning {
      notes.append(.init(text: limitWarning, isWarning: true))
    }
    return notes
  }

  /// Closes the popover, then launches on the next run-loop turn, so the new pane can take focus and
  /// a P7 "another agent is working here" question can present once the popover has gone.
  private func launchFromPopover() {
    guard canLaunch else { return }
    isShowingNewSession = false
    DispatchQueue.main.async { launch() }
  }

  /// The ask's primary action (R11): sign in, or open the provider's install or setup page in the
  /// browser — Corc runs no installer itself.
  private func fixFromPopover() {
    guard case .ask(let ask) = draft.providerStart else { return }
    switch ask.fix {
    case .signIn: signInFromPopover()
    case .install, .setUp: NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))
    }
  }

  /// What a cell's Relaunch popover shows (R23), while one does. Sign In starts its session in the
  /// project's folder, as New Session's does.
  @ViewBuilder
  private var relaunchAskView: some View {
    if let shown = grid.relaunchAsk.shown, let id = grid.relaunchAsk.session, let old = grid.relaunchAsk.subscription {
      let blocked = grid.relaunchBlockedReason(
        of: id, offersNewSessions: offersNewSessions, missingFolders: app.missingRepositoryFolders)
      RelaunchAskView(
        shown: shown, currentDefault: app.settings.defaultProvider, canSignIn: folderBlockedReason == nil,
        canRelaunch: blocked == nil, relaunchHelp: blocked ?? "Resume this conversation",
        isOwnCopy: agentLauncher.worktree(of: id) != nil,
        otherSideAccount: ProviderReadinessSource(usage: usage).otherSideAccount(for: shown, from: old),
        switchFailure: grid.relaunchAsk.switchFailure, makesDefault: $grid.relaunchAskMakesDefault,
        onFix: fixFromRelaunchAsk, onSwitch: useOtherFromRelaunchAsk, onRelaunch: grid.relaunchFromAsk)
      // "Use <other>" launches in this folder on the main thread (review-f2 N1).
      .keepingLaunchLookupsFresh(agentLauncher, directory: project.url.path)
    }
  }

  /// The ask's Sign in (PP4): closes the popover, then opens the provider's own sign-in command in a
  /// new shell pane here, for the form's account.
  private func signInFromPopover() {
    guard let subscription = draft.signIn() else { return }
    isShowingNewSession = false
    signInAfterPopover(subscription)
  }

  /// A Relaunch ask's primary action (R23, R11): sign in to the session's own account — the path New
  /// Session's Sign In takes, so a sign-in open in another project asks (R15) — or open the provider's
  /// install or setup page. The ask closes either way; the next Relaunch click decides again.
  private func fixFromRelaunchAsk() {
    guard case .ask(let ask) = grid.relaunchAsk.shown else { return }
    switch ask.fix {
    case .signIn:
      guard let subscription = grid.relaunchAskSignIn() else { return }
      signInAfterPopover(subscription)
    case .install, .setUp:
      grid.closeRelaunchAsk()
      NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))
    }
  }

  /// A Relaunch ask's "Use <other>" (R23): a NEW session on the other provider in the same kind of place
  /// (`startOther`). The exited session stays, with its Relaunch. The click checks the facts now (R13). The
  /// exited session never counts as another agent in the folder: the new one takes its place.
  private func useOtherFromRelaunchAsk(makeDefault: Bool) {
    guard let old = grid.relaunchAsk.subscription else { return }
    let source = ProviderReadinessSource(usage: usage)
    guard let change = grid.relaunchAskUseOther(now: source.relaunchReadiness(for: old)) else { return }
    startOther(change, at: useOtherStart(agentOf: change.session, replacing: change.session), makeDefault: makeDefault)
  }

  /// History's Resume ask's "Use <other>" (CT-151, R23), once its sheet has closed: the start a cell's ask
  /// makes, at `place`. The sheet asked P7 itself first, before it closed, so no question is lost while the
  /// sheet goes and none comes twice (review-hres SH2). The old session stays in History.
  private func useOtherFromHistory(_ change: RelaunchSwitch, place: UseOtherPlace, makeDefault: Bool) {
    startOther(change, at: .at(place), makeDefault: makeDefault)
  }

  /// Where an ask's "Use <other>" for the agent of `pane` starts now (`UseOtherStart`): a new Own copy for an
  /// agent that ran in one, else this folder — after P7's question while another live agent works in it
  /// (review-hres S7). `replacing`: the exited pane a cell's ask takes the place of, which never counts.
  /// History's passes nil: the agent's running session counts, as the new one starts beside it.
  private func useOtherStart(agentOf pane: UUID, replacing: UUID?) -> UseOtherStart {
    UseOtherStart.of(
      inOwnCopy: agentLauncher.worktree(of: pane) != nil, folder: project.url.path,
      liveLaunchDirectories: agentLauncher.liveLaunchDirectories(excluding: replacing))
  }

  /// An ask's "Use <other>" start: a NEW session on the other provider, as a conversation belongs to one
  /// CLI, where `start` says (its copy keeps an Own-copy agent's work). Its account is a ready one on the
  /// same personal/work side first, and its model the Settings default. Checked, the box also makes that
  /// provider the default (R14) — once the new session has started, never for a start that failed or a
  /// question cancelled.
  private func startOther(_ change: RelaunchSwitch, at start: UseOtherStart, makeDefault: Bool) {
    let source = ProviderReadinessSource(usage: usage)
    let model = app.settings.launchDefaults.model(for: change.to)
    guard let workspace = source.newSessionAccount(on: change.to, keeping: change.from.workspace) else {
      launchError = toolchain.launchBlockedReason(for: change.to)
      launchWarning = nil
      return
    }
    let subscription = Subscription(provider: change.to, workspace: workspace)
    let settings = app.settings
    let makesDefault = { if makeDefault { settings.defaultProvider = change.to } }
    // The next run-loop turn: a cell's popover goes first (History's sheet has closed already), so the new
    // pane can take focus (R2) and P7's question can present.
    DispatchQueue.main.async {
      switch start {
      case .at(.ownCopy):
        launchAgentInOwnCopy(subscription, model: model, taskName: nil, onStarted: makesDefault)
      case .at(.folder):
        launchAgentInFolder(subscription, model: model, onStarted: makesDefault)
      case .confirmSharedFolder:
        askSharedFolder(.useOther(subscription, model: model, onStarted: makesDefault))
      }
    }
  }

  /// Opens `subscription`'s own sign-in command in a new shell pane here, on the next run-loop turn,
  /// once the popover that asked has gone. Corc never sees a credential. One runs per account: one
  /// already running here is focused; one running in another project, which this grid cannot show,
  /// asks what to do (R15).
  private func signInAfterPopover(_ subscription: Subscription) {
    DispatchQueue.main.async {
      guard isFolderThere() else { return }
      if let running = SignInPane.running(subscription, registry: registry) {
        let runsIn = registry.pane(running)?.metadata.projectID ?? project.id
        switch SignInPanePlace.of(
          sessionProjectID: runsIn, askingProjectID: project.id, provider: subscription.provider,
          projectName: RecentProjects.menuTitles(app.recentProjects)[runsIn])
        {
        case .here:
          break
        case .elsewhere(let alert):
          signInElsewhere = SignInElsewhereAsk(alert: alert, subscription: subscription, paneID: running)
          return
        }
      }
      startSignIn(subscription)
    }
  }

  /// The account's sign-in session here — the running one, or a new one — shown and focused, taking
  /// typing (R2).
  private func startSignIn(_ subscription: Subscription) {
    let focus = NewPaneFocus()
    do {
      let id = try SignInPane.launch(subscription, project: project, registry: registry, usage: usage)
      didLaunch(id, warning: nil, focus: focus)
    } catch {
      focus.cancel()
      didFail(error)
    }
  }

  /// R15's "Go to “A”": switches to project A — opening its folder again when it has left recents — and
  /// focuses its sign-in session there. Nothing starts or stops.
  private func goToSignIn(_ ask: SignInElsewhereAsk) {
    focusRequests.request(ask.paneID, in: ask.alert.projectID)
    switch ask.alert.destination(recents: app.recentProjects) {
    case .select(let id): app.select(id)
    case .reopen(let url): app.open(url)
    }
  }

  /// R15's "Start a New Sign-In Here": closes A's sign-in session first, then starts a new one here —
  /// only once the old one has stopped (`SignInPane.replace`).
  private func startNewSignIn(_ ask: SignInElsewhereAsk) {
    guard isFolderThere() else { return }
    let focus = NewPaneFocus()
    Task {
      do {
        guard
          let id = try await SignInPane.replace(
            ask.paneID, with: ask.subscription, project: project, registry: registry, usage: usage)
        else {
          focus.cancel()
          launchError = nil
          launchWarning = ask.alert.didNotStopMessage
          return
        }
        didLaunch(id, warning: nil, focus: focus)
      } catch {
        focus.cancel()
        didFail(error)
      }
    }
  }

  /// The empty pane's New Shell starts the shell program from Settings ▸ General at once (R3); the
  /// form's pick is left as it was. New Agent counts as Chase's pick (the form keeps the last pick),
  /// then the toolbar's New Session popover opens on it: agents and models are picked there.
  private func openNewSession(_ kind: LaunchKind) {
    switch kind {
    case .shell:
      launchShell(app.settings.launchDefaults.shellProgram)
    case .agent:
      draft.launchKind = kind
      presentPopover($isShowingNewSession)
    }
  }

  private func metadataText(_ text: String, isWarning: Bool) -> some View {
    Text(text)
      .font(CockpitStyle.metadata)
      .foregroundStyle(isWarning ? AnyShapeStyle(ThemeRoleStyle(.errorText)) : AnyShapeStyle(.secondary))
  }

  /// A shell goes to `registry.create`; an agent goes to `agentLauncher` — into this folder, or into
  /// its own copy — which also tracks and persists it. Launching into a folder another agent is live
  /// in asks first (P7). Any failure surfaces via `launchError` in plain words; nothing falls back to
  /// a shell, or from an Own copy to this folder, silently.
  private func launch() {
    switch draft.launchKind {
    case .shell:
      launchShell(draft.commandName)
    case .agent where location == .ownCopy:
      launchAgentInOwnCopy()
    case .agent:
      let isOccupied = WorkspaceOverlap.isOccupied(project.url.path, byAnyOf: agentLauncher.liveLaunchDirectories())
      if isOccupied {
        askSharedFolder(.form)
      } else {
        launchAgentInFolder()
      }
    }
  }

  /// P7's question for `start`. One still marked up — a question SwiftUI dropped, which no button closed —
  /// goes down first, and this one goes up on the next run-loop turn, so it is a new presentation and never
  /// blocked (review-hres SH2).
  private func askSharedFolder(_ start: SharedFolderStart) {
    guard !sharedFolder.ask(start) else { return }
    DispatchQueue.main.async { askSharedFolder(start) }
  }

  private var isConfirmingSharedFolder: Binding<Bool> {
    Binding(get: { sharedFolder.start != nil }, set: { if !$0 { sharedFolder.closed() } })
  }

  /// P7's Use Own Copy: the form's pick in a new copy (its name field), or the ask's start in one.
  private func launchInOwnCopy(_ start: SharedFolderStart) {
    switch start {
    case .form:
      launchAgentInOwnCopy()
    case .useOther(let subscription, let model, let onStarted):
      launchAgentInOwnCopy(subscription, model: model, taskName: nil, onStarted: onStarted)
    }
  }

  /// P7's Launch in Your Folder Anyway.
  private func launchInFolder(_ start: SharedFolderStart) {
    switch start {
    case .form:
      launchAgentInFolder()
    case .useOther(let subscription, let model, let onStarted):
      launchAgentInFolder(subscription, model: model, onStarted: onStarted)
    }
  }

  /// Launches the trimmed `command`: the form's, or the empty pane's New Shell's. Launch is off for a
  /// name the rule refuses; a refusal that slips past it still says why rather than launching. Almost
  /// always the login shell has answered, and the shell starts at once. Until it has (the first seconds
  /// after app launch, with a slow rc file), the wait runs on a thread of its own (`resolution()`), never
  /// the main thread, which it would freeze (review-harden L3), and the bar says "Starting shell…"
  /// (review-lows LOW-2). The new pane takes typing unless the user moves on meanwhile (R2).
  private func launchShell(_ command: String) {
    guard isFolderThere() else { return }
    guard !isStartingShell else { return }
    let commandName: String
    switch ShellProgramRule.validate(command) {
    case .success(let name):
      commandName = name
    case .failure(let problem):
      launchError = problem.message
      launchWarning = nil
      return
    }
    let focus = NewPaneFocus()
    if let answer = launchEnvironment.answer {
      startShell(commandName, baseEnvironment: answer.environment, focus: focus)
      return
    }
    isStartingShell = true
    Task {
      let baseEnvironment = await launchEnvironment.resolution().environment
      isStartingShell = false
      startShell(commandName, baseEnvironment: baseEnvironment, focus: focus)
    }
  }

  /// Creates the shell's pane over the login environment in hand: the request's rule and the spawn use
  /// that one read, even if a second try at a slow login shell switches the base in between
  /// (review-envretry L2).
  private func startShell(_ commandName: String, baseEnvironment: [String: String], focus: NewPaneFocus) {
    do {
      let id = try registry.create(
        request: .shell(commandName: commandName, projectDirectory: project.url.path, baseEnvironment: baseEnvironment),
        metadata: SessionPaneMetadata(kind: .shell, label: commandName, projectID: project.id),
        baseEnvironment: baseEnvironment)
      didLaunch(id, warning: nil, focus: focus)
    } catch {
      focus.cancel()
      didFail(error)
    }
  }

  /// What a launch still running after the popover closed is doing: an Own copy being made, or a shell
  /// waiting for the login environment. nil while none is.
  private var launchStatusText: String? {
    ownCopyLaunch.statusText ?? folderLaunch.statusText ?? (isStartingShell ? "Starting shell…" : nil)
  }

  private func launchAgentInFolder() {
    guard isFolderThere(), let subscription = selectedSubscription() else { return }
    launchAgentInFolder(subscription, model: draft.model)
  }

  /// An agent in this folder: the form's pick, or a Relaunch ask's "Use <other>" (R23), which `onStarted`
  /// then makes the default when asked to. It starts off the main thread (`AgentLauncher.launch`, K1c), and
  /// its pane shows when it is up — in milliseconds; meanwhile Launch is off (`FolderLaunchState`). The focus
  /// claim begins at the click and lasts through the wait: the pane takes focus unless the owner moved on.
  private func launchAgentInFolder(
    _ subscription: Subscription, model: String, onStarted: @escaping () -> Void = {}
  ) {
    guard isFolderThere() else { return }
    guard !folderLaunch.isBusy else {
      launchError = Self.agentStillStarting
      launchWarning = nil
      return
    }
    let state = folderLaunch
    state.begin()
    let focus = NewPaneFocus()
    Task {
      defer { state.finish() }
      do {
        let outcome = try await agentLauncher.launch(subscription: subscription, model: model, project: project)
        // Removed from Recents while it started: no grid shows its pane, so it ends at once; its saved entry
        // stays in Previous sessions (review-kickoff LOW-4).
        guard app.recentProjects.contains(where: { $0.id == project.id }) else {
          focus.cancel()
          agentLauncher.close(outcome.id)
          return
        }
        onStarted()
        didLaunch(outcome.id, warning: outcome.persistenceWarning, focus: focus)
      } catch {
        focus.cancel()
        didFail(error)
      }
    }
  }

  static let agentStillStarting = "Another agent is still starting. Try again when it is up."

  /// Creating the copy runs git (seconds, or longer behind another copy), so it is async: Launch stays
  /// disabled and the bar says "Creating copy…" until the agent is up or the launch has failed.
  private func launchAgentInOwnCopy() {
    guard isFolderThere(), let subscription = selectedSubscription(), !ownCopyLaunch.isBusy else { return }
    let name = copyName.trimmingCharacters(in: .whitespacesAndNewlines)
    launchAgentInOwnCopy(subscription, model: draft.model, taskName: name.isEmpty ? nil : name) {
      copyName = ""
      locationChoice = nil
    }
  }

  /// An agent in a new Own copy: the form's pick, which `onStarted` then clears, or a Relaunch ask's "Use
  /// <other>" (R23), which `onStarted` makes the default when asked to. One copy is made at a time: while
  /// one is, another start says so.
  private func launchAgentInOwnCopy(
    _ subscription: Subscription, model: String, taskName: String?, onStarted: @escaping () -> Void = {}
  ) {
    guard isFolderThere() else { return }
    guard !ownCopyLaunch.isBusy else {
      launchError = "Another Own copy is still being made. Try again when it is done."
      launchWarning = nil
      return
    }
    let state = ownCopyLaunch
    state.begin()
    let focus = NewPaneFocus()
    Task {
      defer { state.finish() }
      do {
        let outcome = try await agentLauncher.launchInOwnCopy(
          subscription: subscription, model: model, project: project, taskName: taskName,
          onQueued: { state.markQueued() })
        onStarted()
        didLaunch(outcome.id, warning: outcome.persistenceWarning, focus: focus)
      } catch {
        focus.cancel()
        didFail(error)
      }
    }
  }

  /// Launch and Sign In… are off while the folder is known missing. A start that still runs (the P7
  /// question was up, or the next run-loop turn) checks again here and says why in the project's words.
  /// This reads the app's cached folder check, not the disk: the real backstop is `SessionLauncher`,
  /// which checks the folder before it spawns and refuses with "The folder … no longer exists."
  private func isFolderThere() -> Bool {
    guard let folderBlockedReason else { return true }
    launchError = folderBlockedReason
    launchWarning = nil
    return false
  }

  private func selectedSubscription() -> Subscription? {
    guard let workspace = draft.selection.workspace else {
      launchError = toolchain.launchBlockedReason(for: draft.provider)
      return nil
    }
    return Subscription(provider: draft.provider, workspace: workspace)
  }

  /// `focus`: the claim the start's click began, which decides whether the pane takes typing (R2).
  private func didLaunch(_ id: UUID, warning: String?, focus: NewPaneFocus) {
    grid.didLaunch(id, focus: focus)
    Task { await worktrees.refreshCount(playbooks: app.playbooks) }
    launchError = nil
    launchWarning = warning
  }

  private func didFail(_ error: Error) {
    launchError = agentLauncher.message(for: error)
    launchWarning = nil
  }
}

/// What P7's question starts once answered: the form's pick, or an ask's "Use <other>" (R23) with its
/// account, its model and what its start does once the session runs (the box's default).
private enum SharedFolderStart {
  case form
  case useOther(Subscription, model: String, onStarted: () -> Void)
}

/// The R15 alert's state: what it says, and the sign-in it is about.
private struct SignInElsewhereAsk {
  let alert: SignInElsewhere
  let subscription: Subscription
  /// The sign-in session open in the other project.
  let paneID: UUID
}

extension Notification.Name {
  /// The Agents… sheet started an agent in a new Own copy: the Worktrees (N) toolbar count is stale.
  static let ownCopyStartedFromAgentsSheet = Notification.Name("CommandOS.ownCopyStartedFromAgentsSheet")
}
