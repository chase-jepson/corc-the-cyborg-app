import AppKit
import CommandOSShell
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SettingsCore
import SwiftUI
import ThemeCoreSwiftUI

/// WS-E v1: a minimal picker to launch a REAL claude/codex agent (provider + account + model) in the
/// open project's directory, then show its live pane. Deliberately small — provider/account/model
/// pickers and a Launch button; no session tabs, no steering controls (that is `SessionsLane`'s shell
/// pane — untouched by this file).
struct AgentLaunchView: View {
  let project: ProjectContext
  let launcher: AgentLauncher
  /// Live usage per account, for the routing advice (S4).
  let usage: UsageStore

  /// The provider and model, and what the sheet asks about the provider when it is known not ready
  /// (PP4 #4, plan §5.3; Chase's R11–R14): decided when the sheet opens, again on Chase's provider picks,
  /// never added mid-view.
  @State private var pick = AgentSheetPick(
    provider: AgentToolchainConfiguration.defaultProvider,
    model: AgentToolchainConfiguration.defaultModel(for: AgentToolchainConfiguration.defaultProvider))
  /// The account pick, seeded from the accounts this Mac actually has (`nil` when the provider has
  /// none). Advice may set it only when the sheet opens or the provider changes (A9).
  @State private var selection = AgentToolchainConfiguration.defaultLaunchSelection
  /// The sheet keeps both tabs built; while this one is hidden it lets the grid have its agent's
  /// terminal back (`TerminalHolds`).
  var isShown = true
  /// A Relaunch ask's Sign In from the Sessions tab (R23): this tab shows that account's sign-in, as its
  /// own Sign In does, then clears it.
  var signInRequest: Binding<Subscription?> = .constant(nil)
  @State private var launchedPaneID: UUID?
  /// The ask's Sign in pane (PP4), a shell pane in the project's grid shown here like a launched agent.
  @State private var signInPaneID: UUID?
  @Environment(AppModel.self) private var app
  @State private var launchError: String?
  /// Why Sign In… could not open a sign-in session, under the ask (review L4).
  @State private var signInError: String?
  /// Non-blocking: the agent launched, but saving it for relaunch did not work.
  @State private var launchWarning: String?
  /// P7: launching into a folder another live agent works in asks New Session's question first, here in the
  /// sheet. Each ask is a new presentation (`askSharedFolder`, review-hres SH2).
  @State private var sharedFolder = SharedFolderQuestion<SharedFolderStart>()
  /// One Own copy is made at a time: while one is, Launch is off.
  @State private var ownCopyLaunch = OwnCopyLaunchState()
  /// An agent starting in the folder, off the main thread (K1c): Launch Agent is off until it is up or has failed.
  @State private var folderLaunch = FolderLaunchState()
  /// False while the project's folder is missing (QA pass 5 B6): the sheet may have been open before
  /// it went, and Launch Agent and Sign In… are then off (review LOW-2).
  @Environment(\.offersNewSessions) private var offersNewSessions

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      if let launchWarning {
        Text(launchWarning)
          .font(.caption)
          .foregroundStyle(ThemeRoleStyle(.warning))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 8)
          .padding(.bottom, 6)
      }
      Divider()
      content
    }
    .frame(minWidth: 480, minHeight: 320)
    // The theme's text colors, inside this view so its pick, messages and launched agent survive a
    // theme switch; before `onAppear`, so a switch never runs the sheet-open advice again.
    .cockpitContentForeground()
    // `presenting:` hands each button its start, even if SwiftUI clears the state before the action runs
    // (review-hres L10). The Launch tab is a fresh start, as New Session is, so Use Own Copy fits. Cancel
    // starts nothing.
    .confirmationDialog(
      WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: sharedFolder.start
    ) { _ in
      Button(WorkspaceOverlap.useOwnCopyTitle) { launchInOwnCopy() }
      Button(WorkspaceOverlap.launchInFolderAnywayTitle) { launchInFolder() }
      Button("Cancel", role: .cancel) { sharedFolder.closed() }
    } message: { _ in
      Text(WorkspaceOverlap.warningMessage)
    }
    // The sheet opening is one of the two moments advice may pre-select (A9); new facts later never
    // move the pick. It is also when the sheet decides what to ask about its provider (PP4); an ask
    // reads usage again, so a stale "not signed in" does not stand (R2).
    .onAppear {
      if pick.opened(readiness: readiness) {
        Task { await usage.refresh() }
      }
      selection.barOpened(suggestion: advice.suggestion)
    }
    .onChange(of: advice.suggestion) { _, suggestion in
      selection.adviceChanged(suggestion: suggestion)
    }
    .onChange(of: readiness) { _, readiness in
      pick.readinessChanged(readiness)
    }
    .onChange(of: signInRequest.wrappedValue) { _, request in
      guard let request else { return }
      signInRequest.wrappedValue = nil
      signIn(request)
    }
    // The launch's config lookups (status line, MED-4) are read ahead for this folder, off the main
    // thread, and kept fresh while the form shows, so a launch from here finds them (review-f2 B9, N1).
    .keepingLaunchLookupsFresh(launcher, directory: project.url.path)
  }

  /// Each provider's readiness and usage limit now: what the sheet asks (R11, R12), and what a "Use
  /// Codex" click checks (R13).
  private var readiness: LaunchReadiness {
    ProviderReadinessSource(usage: usage).launchReadiness
  }

  /// Routing advice for the current pick (S4): badges, hints, and the at-limit warning.
  private var advice: LaunchAdvice {
    usage.launchAdvice(
      provider: pick.provider, pick: selection.workspace, model: pick.model,
      toolchain: AgentToolchainConfiguration.current)
  }

  private var toolbar: some View {
    VStack(spacing: 8) {
      HStack(spacing: 12) {
        Picker("Provider", selection: Binding(get: { pick.provider }, set: pickProvider)) {
          Text("Claude").tag(Provider.claude)
          Text("Codex").tag(Provider.codex)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 140)

        accountPicker

        TextField("Model", text: Binding(get: { pick.model }, set: { pick.typeModel($0) }))
          .frame(width: 120)
          .textFieldStyle(.roundedBorder)

        Spacer()
      }

      if case .ask(let ask) = pick.start {
        ProviderAskView(
          ask: ask, currentDefault: app.settings.defaultProvider, canSignIn: folderBlockedReason == nil,
          onFix: { fix(ask) }, onSwitch: startOnOther)
        // Why Sign In… could not open a session, or why "Use Codex" did not switch (R13).
        ForEach([signInError, pick.switchFailure].compactMap { $0 }, id: \.self) { problem in
          Text(problem)
            .font(.caption)
            .foregroundStyle(ThemeRoleStyle(.errorText))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }

      if let adviceLine = advice.adviceLine(suggested: selection.suggestedWorkspace) {
        Text(adviceLine)
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      // At the limit, Launch stays enabled: the CLI itself reports the limit.
      if let limitWarning = advice.limitWarning {
        Text(limitWarning)
          .font(.caption)
          .foregroundStyle(ThemeRoleStyle(.errorText))
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      // Launch is a prominent full-width button on its own row so a narrow sheet can never clip it
      // off the end of the picker row (that was the WS-E v1 live-drive bug).
      // While the ask shows, its fix is the one default button (review-ask MED a), and Launch Agent is
      // off (MED b). Two branches, not a computed shortcut: the shortcut lint takes literal keys only.
      if pick.holdsLaunch {
        launchAgentButton
      } else {
        launchAgentButton.keyboardShortcut(.return, modifiers: [])
      }
      if let launchStatus = ownCopyLaunch.statusText ?? folderLaunch.statusText {
        Text(launchStatus).font(.caption).foregroundStyle(.secondary)
      }
      // A start that failed shows here, also while an earlier agent's pane fills the content below.
      if let launchError {
        Text("Launch failed: \(launchError)")
          .font(.caption)
          .foregroundStyle(ThemeRoleStyle(.errorText))
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      // A Relaunch ask's sign-in that failed, while this tab asks nothing (R23).
      if let signInError, !pick.start.isAsk {
        Text(signInError)
          .font(.caption)
          .foregroundStyle(ThemeRoleStyle(.errorText))
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      // Whatever else shows: nothing can start here.
      if let folderBlockedReason {
        Text(folderBlockedReason).font(.caption).foregroundStyle(.secondary)
      }
      // The ask already says why the provider cannot launch.
      if let launchBlockedReason, pick.start == .quiet {
        Text(launchBlockedReason).font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding(8)
  }

  private var launchAgentButton: some View {
    Button("Launch Agent", action: launch)
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .frame(maxWidth: .infinity)
      .disabled(
        folderBlockedReason != nil || launchBlockedReason != nil || pick.holdsLaunch || ownCopyLaunch.isBusy
          || folderLaunch.isBusy)
  }

  /// Only accounts that exist on this Mac (AgentToolchain.workspaces) — never a Work account on a
  /// personal-only Mac. With usage on, each item carries its badge and the picker takes its natural
  /// width; with usage off it is the fixed-width picker it always was.
  @ViewBuilder
  private var accountPicker: some View {
    let picker = Picker("Account", selection: Binding(get: { selection.workspace }, set: { selection.picked($0) })) {
      ForEach(AgentToolchainConfiguration.current.workspaces(for: pick.provider), id: \.self) { account in
        Text(advice.pickerTitle(for: account)).tag(Optional(account))
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    if advice.badges.isEmpty {
      picker.frame(width: 140)
    } else {
      picker.fixedSize()
    }
  }

  @ViewBuilder
  private var content: some View {
    if !isShown {
      // Hidden: no terminal host, so none holds the agent's terminal.
      Color.clear
    } else if let signInPaneID, let pane = sessions?.shellPane(signInPaneID) {
      // The sign-in runs in the grid too; the sheet keeps its terminal while open, as for an agent.
      SessionTerminalView(pane: pane, store: .shared, isFocused: true, onClick: {}, holdsTerminal: true)
    } else if let launchedPaneID, let pane = launcher.pane(launchedPaneID) {
      // The grid behind the sheet shows this agent too; the sheet keeps its terminal while open.
      SessionTerminalView(pane: pane, store: .shared, isFocused: true, onClick: {}, holdsTerminal: true)
    } else {
      Text("Launch an agent here to show its pane in this tab.")
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// Why nothing can start here: the project's folder is missing (review LOW-2). nil while it is there.
  private var folderBlockedReason: String? {
    MissingFolderLaunchGate.blockedReason(offersNewSessions: offersNewSessions, projectName: project.name)
  }

  /// Why this provider cannot launch here (shown under the disabled Launch button); `nil` when it can.
  private var launchBlockedReason: String? {
    AgentToolchainConfiguration.current.launchBlockedReason(for: pick.provider)
  }

  /// The Sessions lane, which owns the project's shell panes (the sign-in pane is one).
  private var sessions: SessionsLane? {
    app.sessionHost as? SessionsLane
  }

  /// Chase picked a provider (the one shown is no pick, review L3). A new one re-picks the account.
  private func pickProvider(_ newProvider: Provider) {
    if pick.pickProvider(newProvider, defaultModel: AgentToolchainConfiguration.defaultModel(for:)) {
      providerChanged(to: newProvider)
    }
  }

  /// The ask's "Use <other>": that provider with its default model, after a check of the facts now
  /// (R13); with the checkbox, also the Settings default (R14).
  private func startOnOther(makeDefault: Bool) {
    if let other = pick.startOnOther(now: readiness, makeDefault: makeDefault, settings: app.settings) {
      providerChanged(to: other)
    }
  }

  /// The ask's primary action (R11): sign in, or open the provider's install or setup page in the
  /// browser — Corc runs no installer itself.
  private func fix(_ ask: LaunchProviderAsk) {
    switch ask.fix {
    case .signIn: signIn()
    case .install, .setUp: NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))
    }
  }

  /// A new provider re-picks the account: the toolchain's seed, or the advice's suggestion on the old
  /// pick's personal/work side (A9).
  private func providerChanged(to newProvider: Provider) {
    let toolchain = AgentToolchainConfiguration.current
    let anchor = selection.workspace
    selection.providerChanged(
      to: newProvider, seeded: toolchain.workspaceSelection(for: newProvider, keeping: anchor),
      suggestion: usage.launchAdvice(provider: newProvider, pick: anchor, model: pick.model, toolchain: toolchain)
        .suggestion)
  }

  /// The ask's Sign in (PP4): the provider's own sign-in command for the picked account, in a shell pane
  /// shown here — or the one already running for that account (review L4). Its end reads the account
  /// again (review M1). Corc never sees a credential.
  private func signIn() {
    guard let provider = pick.signInProvider, let workspace = selection.workspace else { return }
    signIn(Subscription(provider: provider, workspace: workspace))
  }

  /// `subscription`'s sign-in: the sheet's ask's, or a Relaunch ask's from the Sessions tab (R23).
  private func signIn(_ subscription: Subscription) {
    if let folderBlockedReason {
      signInError = folderBlockedReason
      return
    }
    guard let sessions else {
      signInError = "Couldn't open a sign-in session from this sheet. Use Sign In… in New Session instead."
      return
    }
    do {
      guard let pane = try sessions.launchSignIn(subscription, project: project) else {
        signInError = "The sign-in session closed before it could show here. Click Sign In… again."
        return
      }
      signInPaneID = pane.id
      launchedPaneID = nil
      launchError = nil
      signInError = nil
    } catch {
      signInError = "Sign in failed: \(launcher.message(for: error))"
    }
  }

  /// The Launch click. Into a folder another live agent works in, New Session's question comes first, here
  /// in the sheet, never after it closes (P7, review-hres S7, SH2); Cancel starts nothing.
  private func launch() {
    guard !pick.holdsLaunch, startableSubscription() != nil else { return }
    let start = UseOtherStart.of(
      inOwnCopy: false, folder: project.url.path, liveLaunchDirectories: launcher.liveLaunchDirectories())
    switch start {
    case .at:
      launchInFolder()
    case .confirmSharedFolder:
      askSharedFolder(.form)
    }
  }

  /// P7's question for `start`. One still marked up — a question SwiftUI dropped, which no button closed —
  /// goes down first, and this one goes up on the next run-loop turn, as a new presentation (review-hres SH2).
  private func askSharedFolder(_ start: SharedFolderStart) {
    guard !sharedFolder.ask(start) else { return }
    DispatchQueue.main.async { askSharedFolder(start) }
  }

  private var isConfirmingSharedFolder: Binding<Bool> {
    Binding(get: { sharedFolder.start != nil }, set: { if !$0 { sharedFolder.closed() } })
  }

  /// The pick as a subscription, or nil. Every start begins here, so an earlier start's error goes first. A
  /// missing folder says nothing more: its caption under Launch Agent already says why. A provider with no
  /// account puts the reason in `launchError`.
  private func startableSubscription() -> Subscription? {
    launchError = nil
    if folderBlockedReason != nil { return nil }
    guard let workspace = selection.workspace else {
      launchError = launchBlockedReason
      return nil
    }
    return Subscription(provider: pick.provider, workspace: workspace)
  }

  /// Starts the pick in the project's folder, off the main thread (`AgentLauncher.launch`, K1c); Launch Agent is off
  /// until it is up or has failed (`FolderLaunchState`).
  private func launchInFolder() {
    sharedFolder.closed()
    guard !pick.holdsLaunch, !folderLaunch.isBusy, let subscription = startableSubscription() else { return }
    let model = pick.model
    let state = folderLaunch
    state.begin()
    Task {
      defer { state.finish() }
      do {
        let outcome = try await launcher.launch(subscription: subscription, model: model, project: project)
        // Removed from Recents while it started: no grid shows its pane, so it ends at once; its saved entry
        // stays in Previous sessions (review-kickoff LOW-4).
        guard app.recentProjects.contains(where: { $0.id == project.id }) else {
          launcher.close(outcome.id)
          return
        }
        didLaunch(outcome)
      } catch {
        didFail(error)
      }
    }
  }

  /// P7's Use Own Copy: the pick in a new copy of the repository. One copy is made at a time.
  private func launchInOwnCopy() {
    sharedFolder.closed()
    guard !pick.holdsLaunch, let subscription = startableSubscription() else { return }
    guard !ownCopyLaunch.isBusy else {
      launchError = "Another Own copy is still being made. Try again when it is done."
      return
    }
    let state = ownCopyLaunch
    state.begin()
    Task {
      defer { state.finish() }
      do {
        let outcome = try await launcher.launchInOwnCopy(
          subscription: subscription, model: pick.model, project: project, taskName: nil,
          onQueued: { state.markQueued() })
        didLaunch(outcome)
        NotificationCenter.default.post(name: .ownCopyStartedFromAgentsSheet, object: nil)
      } catch {
        didFail(error)
      }
    }
  }

  private func didLaunch(_ outcome: AgentLaunchOutcome) {
    launchedPaneID = outcome.id
    signInPaneID = nil
    launchError = nil
    launchWarning = outcome.persistenceWarning
  }

  private func didFail(_ error: Error) {
    launchError = launcher.message(for: error)
    launchWarning = nil
  }
}

/// What the Launch tab's shared-folder question (P7) starts once answered: the tab's pick.
private enum SharedFolderStart {
  case form
}
