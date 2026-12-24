import AgentSignalsCore
import AppKit
import CommandOSShell
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SwiftUI
import ThemeCoreSwiftUI

/// WS-agent-depth v1: a management surface over every agent session `AgentLauncher` has launched THIS
/// APP RUN (list, switch, status, stop) plus previously launched sessions offered for a one-tap
/// RELAUNCH on this app open. NOT mounted onto `WorkspaceView` by this lane — see the wiring note in
/// the hand-off report. `needs live-drive`: SwiftUI rendering/interaction cannot be verified headlessly.
struct AgentSessionsView: View {
  let project: ProjectContext
  let launcher: AgentLauncher
  /// Each account's readiness, for a Relaunch that asks first (R23).
  let usage: UsageStore
  /// The sheet keeps both tabs built: the lists are read again each time this tab shows.
  var isShown = true
  /// A Relaunch ask's Sign In: the sheet shows the account's sign-in session in its Launch tab, as the
  /// Launch tab's own Sign In does, wherever that session runs.
  var onSignIn: (Subscription) -> Void = { _ in }

  @State private var items: [AgentSessionListItem] = []
  @State private var previousDescriptors: [AgentSessionDescriptor] = []
  /// Built off the main thread (it checks every saved session's folder on disk) by `refresh`.
  @State private var previousSessions: PreviousSessionsList?
  /// Only the newest refresh's list lands.
  @State private var previousSessionsGeneration = 0
  @State private var previousLoadError: String?
  /// Saved sessions running right now in a live pane, or still launching into an Own copy — Relaunch
  /// is disabled for them.
  @State private var liveDescriptorIDs: Set<UUID> = []
  /// Saved sessions whose Relaunch is still running — a second click must not start a second process.
  @State private var relaunchingIDs: Set<UUID> = []
  @State private var actionError: String?
  /// A row's Relaunch that asks first (Chase's R23): the saved session's account is known not ready.
  @State private var relaunchAsk = RelaunchProviderPrompt()
  /// `↻ N` beside each running agent's name (core-three §4).
  @State private var takeovers = AgentTakeoverCounts()
  /// P7: a "Use <other>" into a folder another live agent works in asks New Session's question first, here
  /// in the sheet. Each ask is a new presentation (`askSharedFolder`, review-hres SH2).
  @State private var sharedFolder = SharedFolderQuestion<UseOtherAsk>()
  @Environment(AppModel.self) private var app
  /// False while the project's folder is missing (QA pass 5 B6): this project's saved sessions can't
  /// Relaunch, as on the grid. An Own-copy row's resume locks the copy with git in the repository's
  /// folder, the missing one, so it only failed at the click (re-review MED-1).
  @Environment(\.offersNewSessions) private var offersNewSessions

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          liveSessionsSection
          Divider()
          previousSessionsSection
        }
      }
      if let actionError {
        Text(actionError)
          .font(.caption)
          .foregroundStyle(ThemeRoleStyle(.errorText))
          .padding(8)
      }
    }
    .frame(minWidth: 480, minHeight: 360)
    // The theme's text colors, inside this view so its lists survive a theme switch.
    .cockpitContentForeground()
    // A row's Relaunch popover (R23), presented here — outside the content colors, so it keeps the
    // system's (A14.1, corc LOW-1) — at that row's Relaunch button.
    .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
      RelaunchAskPresenter(anchors: anchors, session: relaunchAsk.session, onDismiss: relaunchAskClosed) {
        relaunchAskView
      }
    }
    // `presenting:` hands each button its ask, even if SwiftUI clears the state before the action runs
    // (review-hres L10). Both places fit: the new session starts a new conversation. Cancel starts nothing.
    .confirmationDialog(
      WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: sharedFolder.start
    ) { ask in
      Button(WorkspaceOverlap.useOwnCopyTitle) { startOther(ask, at: .ownCopy) }
      Button(WorkspaceOverlap.launchInFolderAnywayTitle) { startOther(ask, at: .folder) }
      Button("Cancel", role: .cancel) { sharedFolder.closed() }
    } message: { _ in
      Text(WorkspaceOverlap.warningMessage)
    }
    .onAppear(perform: refresh)
    .onChange(of: isShown) { _, shown in
      if shown { refresh() } else { relaunchAsk.closed() }
    }
    // ↻ N moves on while this tab shows, as the grid's does, not only when the list is read again
    // (review-f1 B14).
    .task(id: isShown) { [launcher, takeovers, automation = app.automation] in
      guard isShown else { return }
      await takeovers.follow(panes: { launcher.sessions().map(\.id) }, automation: automation)
    }
    // Newer facts for the asked session's account: the ask may gain "Use <other>" (R13), or turn into
    // "… is ready now." or "Corc can't tell …", and back to the ask (R2, review-relaunch2 MED-1).
    .onChange(of: relaunchAskReadiness) { _, readiness in
      if let readiness { relaunchAsk.readinessChanged(readiness) }
    }
  }

  private var header: some View {
    HStack {
      Text("Agents — \(project.name)").font(.headline)
      Spacer()
      Button("Refresh", action: refresh)
    }
    .padding(8)
  }

  // MARK: Running this app session

  private var liveSessionsSection: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Running this session").font(.subheadline).foregroundStyle(.secondary)
      if items.isEmpty {
        Text("No agents launched yet.").foregroundStyle(.secondary)
      } else {
        // The meter's age ("· 12 min") moves on while the sheet shows.
        TimelineView(.periodic(from: .now, by: Self.meterRefreshSeconds)) { timeline in
          Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            // The Context column's heading (core-three §4), over each row's meter.
            GridRow {
              Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
              Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
              Text("Context")
                .font(.caption)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
              Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
              Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            ForEach(items) { item in
              liveSessionRow(item, now: timeline.date)
            }
          }
        }
      }
    }
    .padding(8)
  }

  private static let meterRefreshSeconds: TimeInterval = 15

  private func liveSessionRow(_ item: AgentSessionListItem, now: Date) -> some View {
    GridRow {
      statusDot(item.status)
      VStack(alignment: .leading) {
        HStack(spacing: 4) {
          Text(item.record.name)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(item.record.name)
            .accessibilityLabel(item.record.name)
          takeoverMark(takeovers.count(pane: item.id, automation: app.automation))
        }
        Text("\(item.record.project.name) · \(item.status.rawValue)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      .frame(width: 180, alignment: .leading)
      contextCell(item, now: now)
      if launcher.selectedID == item.id {
        Text("Selected").font(.caption).foregroundStyle(ThemeRoleStyle(.accent))
      } else {
        Button("Select") {
          launcher.select(item.id)
          refresh()
        }
      }
      Button("Stop") {
        launcher.close(item.id)
        refresh()
      }
      .foregroundStyle(ThemeRoleStyle(.errorText))
    }
  }

  /// `↻ N` beside a rotated agent's name, as its cell header shows it.
  @ViewBuilder
  private func takeoverMark(_ count: Int) -> some View {
    if count > 0 {
      Text("↻ \(count)")
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .help(count == 1 ? "A fresh session took over once." : "A fresh session took over \(count) times.")
        .accessibilityLabel(count == 1 ? "Rotated once" : "Rotated \(count) times")
    }
  }

  /// The agent's context meter (core-three §4 "The Agents list gets a Context column"): the header chip's
  /// words, grey when stale or unavailable; empty for an agent Corc does not read.
  @ViewBuilder
  private func contextCell(_ item: AgentSessionListItem, now: Date) -> some View {
    let meter = app.automation?.hub.signals.snapshots[item.id].map { ContextMeterText(reading: $0.reading, now: now) }
    Text(meter?.chip ?? "")
      .font(.caption)
      .monospacedDigit()
      .lineLimit(1)
      .foregroundStyle(meter?.tone == .muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
      .fixedSize()
      .help(meter?.help ?? "")
      .accessibilityLabel(meter?.accessibilityLabel ?? "Context: not read")
  }

  private func statusDot(_ status: AgentSessionStatus) -> some View {
    Circle()
      .fill(ThemeRoleStyle(status == .running ? .success : .idle))
      .frame(width: 8, height: 8)
  }

  // MARK: Previous sessions — relaunch only, never "reconnect" (see AgentSessionDescriptor's doc)

  private var previousSessionsSection: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Previous sessions").font(.subheadline).foregroundStyle(.secondary)
      if let previousLoadError {
        Text(previousLoadError)
          .font(.caption)
          .foregroundStyle(ThemeRoleStyle(.errorText))
      } else if previousDescriptors.isEmpty {
        Text("Nothing saved yet.").foregroundStyle(.secondary)
      } else if let sessions = previousSessions {
        ForEach(sessions.thisProject) { row in
          previousSessionRow(row, folderBlockedReason: folderBlockedReason)
        }
        if !sessions.otherProjects.isEmpty {
          Text("Other projects").font(.caption).foregroundStyle(.secondary).padding(.top, 6)
          ForEach(sessions.otherProjects) { row in
            previousSessionRow(row, folderBlockedReason: nil)
          }
        }
      }
    }
    .padding(8)
  }

  /// `folderBlockedReason`: why no session of this row's project can start (its folder is missing);
  /// nil for another project's row, which keeps its own folder check (`row.unavailable`).
  private func previousSessionRow(_ row: PreviousSessionRow, folderBlockedReason: String?) -> some View {
    let descriptor = row.descriptor
    return HStack {
      VStack(alignment: .leading) {
        Text(row.name)
          .lineLimit(1)
          .truncationMode(.middle)
          .help(row.name)
          .accessibilityLabel(row.name)
        Text(row.place).font(.caption).foregroundStyle(.secondary).truncationMode(.middle).lineLimit(1)
      }
      .frame(width: 200, alignment: .leading)
      Spacer()
      if let unavailable = row.unavailable {
        Text(unavailable.label).font(.caption).foregroundStyle(.secondary)
      }
      // "Relaunch", never "Reconnect" — the original PTY child is gone; this starts a new process that
      // resumes the same conversation (or says plainly why it can't). Disabled while a live pane runs
      // the conversation: a second process on it would write over the first.
      if liveDescriptorIDs.contains(descriptor.id) {
        Text("Running").font(.caption).foregroundStyle(.secondary)
      }
      Button("Relaunch") { relaunchClicked(descriptor) }
        .disabled(!canRelaunch(row, folderBlockedReason: folderBlockedReason))
        .help(folderBlockedReason ?? relaunchHelp(row))
        .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { [descriptor.id: $0] }
    }
    .padding(.vertical, 2)
  }

  /// Why nothing of this project can start: its folder is missing (review LOW-2). nil while it is there.
  private var folderBlockedReason: String? {
    MissingFolderLaunchGate.blockedReason(offersNewSessions: offersNewSessions, projectName: project.name)
  }

  /// A row's Relaunch can run: its project's folder is there (`folderBlockedReason`, this project's rows
  /// only), so is its own folder or copy, no live pane runs its conversation — a second process on it
  /// would write over the first — and its relaunch is not already running. The popover's Relaunch keeps
  /// the same gates (review-relaunch2 LOW-1).
  private func canRelaunch(_ row: PreviousSessionRow, folderBlockedReason: String?) -> Bool {
    folderBlockedReason == nil && row.unavailable == nil && !liveDescriptorIDs.contains(row.descriptor.id)
      && !relaunchingIDs.contains(row.descriptor.id)
  }

  private func relaunchHelp(_ row: PreviousSessionRow) -> String {
    if let unavailable = row.unavailable { return unavailable.help }
    if liveDescriptorIDs.contains(row.descriptor.id) { return "Already running in Corc" }
    return "Resume this conversation"
  }

  // MARK: Relaunch, and its ask (R23)

  /// What a Relaunch of `subscription`'s session reads now: that account's readiness.
  private func readiness(for subscription: Subscription) -> LaunchReadiness {
    ProviderReadinessSource(usage: usage).relaunchReadiness(for: subscription)
  }

  /// The facts for the account the Relaunch ask is about, while one shows.
  private var relaunchAskReadiness: LaunchReadiness? {
    relaunchAsk.subscription.map(readiness(for:))
  }

  /// A row's Relaunch click (R23): as the grid's. A ready or unknown account relaunches at once; a known
  /// not-ready one asks first, on the row's Relaunch button, and the relaunch never runs while the ask
  /// shows. An ask that opens reads usage again (R2). It names the account when its provider has more
  /// than one on this Mac. A row whose copy or folder is gone never gets here: its Relaunch is off.
  private func relaunchClicked(_ descriptor: AgentSessionDescriptor) {
    let accounts = AgentToolchainConfiguration.current.workspaces(for: descriptor.subscription.provider).count
    switch relaunchAsk.clicked(
      descriptor.id, subscription: descriptor.subscription, providerAccounts: accounts,
      readiness: readiness(for: descriptor.subscription))
    {
    case .relaunch:
      relaunch(descriptor)
    case .ask(let opened):
      if opened { Task { await usage.refresh() } }
    }
  }

  /// The row the popover is about, while one shows, and the folder reason that applies to it: only this
  /// project's rows take the project's (`previousSessionsSection`).
  private var askedRow: (row: PreviousSessionRow, folderBlockedReason: String?)? {
    guard let id = relaunchAsk.session, let sessions = previousSessions else { return nil }
    if let row = sessions.thisProject.first(where: { $0.descriptor.id == id }) { return (row, folderBlockedReason) }
    return sessions.otherProjects.first { $0.descriptor.id == id }.map { ($0, nil) }
  }

  /// What the row's Relaunch popover shows, while one does. Sign In shows in the Launch tab. Its
  /// Relaunch is off, and says why, while the row's is (review-relaunch2 LOW-1).
  @ViewBuilder
  private var relaunchAskView: some View {
    if let shown = relaunchAsk.shown, let asked = askedRow {
      let descriptor = asked.row.descriptor
      RelaunchAskView(
        shown: shown, currentDefault: app.settings.defaultProvider, canSignIn: folderBlockedReason == nil,
        canRelaunch: canRelaunch(asked.row, folderBlockedReason: asked.folderBlockedReason),
        relaunchHelp: asked.folderBlockedReason ?? relaunchHelp(asked.row),
        isOwnCopy: descriptor.worktree != nil,
        otherSideAccount: ProviderReadinessSource(usage: usage).otherSideAccount(for: shown, from: descriptor.subscription),
        switchFailure: relaunchAsk.switchFailure, makesDefault: $relaunchAsk.makesDefault, onFix: fixFromRelaunchAsk,
        onSwitch: { useOtherFromRelaunchAsk(descriptor, makeDefault: $0) },
        onRelaunch: relaunchFromAsk)
      // "Use <other>" launches in the session's folder on the main thread (review-f2 N1).
      .keepingLaunchLookupsFresh(launcher, directory: descriptor.project.url.path)
    }
  }

  /// Session `id`'s popover closed (Esc, a click outside): its ask closes — only its own, never one a
  /// click on another row's Relaunch has just opened (review-relaunch2 MED-2).
  private func relaunchAskClosed(_ id: UUID) {
    if relaunchAsk.isShowing(about: id) { relaunchAsk.closed() }
  }

  /// The popover's Relaunch once it says "ready now" or "can't tell" (corc MED-2): the user's own click,
  /// checked against the facts of now (review-relaunch2 MED-1) — an account known not ready asks again,
  /// and reads usage again (R2). The click reads the saved list again, not the sheet's last read (nits
  /// review): a session that has left it since says so, as the sheet's other failures do, and the list
  /// is read again (review-relaunch2 r3 NIT: the click did nothing).
  private func relaunchFromAsk() {
    guard let id = relaunchAsk.session, let subscription = relaunchAsk.subscription,
      let click = relaunchAsk.relaunchNow(now: readiness(for: subscription))
    else { return }
    switch click {
    case .relaunch:
      let saved: AgentSessionDescriptor?
      do {
        saved = try launcher.previousDescriptors().first { $0.id == id }
      } catch {
        actionError = "Relaunch failed: \(launcher.message(for: error))"
        refresh()
        return
      }
      guard let saved else {
        actionError = "Relaunch failed: This session is no longer in Previous sessions."
        refresh()
        return
      }
      relaunch(saved)
    case .ask(let opened):
      if opened { Task { await usage.refresh() } }
    }
  }

  /// The ask's primary action (R11): Sign In shows the session's own account's sign-in in the Launch
  /// tab; Install and Set Up open the provider's page. The ask closes either way.
  private func fixFromRelaunchAsk() {
    guard case .ask(let ask) = relaunchAsk.shown else { return }
    switch ask.fix {
    case .signIn:
      guard let subscription = relaunchAsk.signIn() else { return }
      onSignIn(subscription)
    case .install, .setUp:
      relaunchAsk.closed()
      NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))
    }
  }

  /// The ask's "Use <other>" (R23): a NEW session on the other provider in the saved session's project —
  /// in its folder, or in a new Own copy for a session that ran in one — as a conversation belongs to one
  /// CLI; the saved session stays, with its Relaunch. A ready account on the same side first, the
  /// Settings default model. It joins its project's grid without focus, as a relaunch from here does.
  /// The click checks the facts now (R13); checked, the box also makes that provider the default (R14)
  /// once the new session has started.
  private func useOtherFromRelaunchAsk(_ descriptor: AgentSessionDescriptor, makeDefault: Bool) {
    let source = ProviderReadinessSource(usage: usage)
    guard let change = relaunchAsk.useOther(now: source.relaunchReadiness(for: descriptor.subscription)) else { return }
    let model = app.settings.launchDefaults.model(for: change.to)
    guard let workspace = source.newSessionAccount(on: change.to, keeping: change.from.workspace) else {
      actionError = AgentToolchainConfiguration.current.launchBlockedReason(for: change.to)
      return
    }
    let ask = UseOtherAsk(
      descriptor: descriptor, subscription: Subscription(provider: change.to, workspace: workspace), model: model,
      makeDefault: makeDefault)
    // The saved session never counts as another agent in the folder: the new one takes its place. Into a
    // folder another live agent works in, New Session's question comes first, here in the sheet, never after
    // it closes (P7, review-hres S7, SH2). It goes up on the next run-loop turn, once the popover has gone.
    let start = UseOtherStart.of(
      inOwnCopy: descriptor.worktree != nil, folder: descriptor.project.url.path,
      liveLaunchDirectories: launcher.liveLaunchDirectories(excluding: descriptor.id))
    switch start {
    case .at(let place):
      startOther(ask, at: place)
    case .confirmSharedFolder:
      DispatchQueue.main.async { askSharedFolder(ask) }
    }
  }

  /// P7's question for `ask`. One still marked up — a question SwiftUI dropped, which no button closed — goes
  /// down first, and this one goes up on the next run-loop turn, as a new presentation (review-hres SH2).
  private func askSharedFolder(_ ask: UseOtherAsk) {
    guard !sharedFolder.ask(ask) else { return }
    DispatchQueue.main.async { askSharedFolder(ask) }
  }

  private var isConfirmingSharedFolder: Binding<Bool> {
    Binding(get: { sharedFolder.start != nil }, set: { if !$0 { sharedFolder.closed() } })
  }

  /// The new session, in the project's folder or in a new Own copy, with no second question.
  private func startOther(_ ask: UseOtherAsk, at place: UseOtherPlace) {
    sharedFolder.closed()
    let descriptor = ask.descriptor
    guard relaunchingIDs.insert(descriptor.id).inserted else { return }
    Task {
      defer { relaunchingIDs.remove(descriptor.id) }
      do {
        let outcome: AgentLaunchOutcome
        switch place {
        case .folder:
          outcome = try await launcher.launch(
            subscription: ask.subscription, model: ask.model, project: descriptor.project)
        case .ownCopy:
          outcome = try await launcher.launchInOwnCopy(
            subscription: ask.subscription, model: ask.model, project: descriptor.project, taskName: nil,
            onQueued: {})
        }
        if place == .ownCopy { NotificationCenter.default.post(name: .ownCopyStartedFromAgentsSheet, object: nil) }
        if ask.makeDefault { app.settings.defaultProvider = ask.subscription.provider }
        actionError = outcome.persistenceWarning
      } catch {
        actionError = "Launch failed: \(launcher.message(for: error))"
      }
      refresh()
    }
  }

  private func relaunch(_ descriptor: AgentSessionDescriptor) {
    guard relaunchingIDs.insert(descriptor.id).inserted else { return }
    Task {
      defer { relaunchingIDs.remove(descriptor.id) }
      do {
        let outcome = try await launcher.relaunch(descriptor: descriptor)
        // Non-blocking: the relaunch worked even if saving it again did not.
        actionError = outcome.persistenceWarning
      } catch {
        actionError = "Relaunch failed: \(launcher.message(for: error))"
      }
      refresh()
    }
  }

  private func refresh() {
    items = launcher.sessions()
    Task { [items, automation = app.automation] in
      await takeovers.refresh(panes: items.map(\.id), automation: automation)
    }
    do {
      previousDescriptors = try launcher.previousDescriptors()
      previousLoadError = nil
      liveDescriptorIDs = launcher.liveDescriptorIDs(previousDescriptors)
    } catch {
      previousDescriptors = []
      previousLoadError = launcher.message(for: error)
    }
    buildPreviousSessions()
  }

  /// Builds the Previous sessions list off the main thread: it checks each saved session's folder on
  /// disk. Only the newest build lands.
  private func buildPreviousSessions() {
    previousSessionsGeneration += 1
    let generation = previousSessionsGeneration
    let (descriptors, projectID, home) = (previousDescriptors, project.id, NSHomeDirectory())
    let live = items.filter { $0.status == .running }.map(\.record)
    Task {
      let built = await Task.detached(priority: .userInitiated) {
        PreviousSessionsList(
          descriptors, projectID: projectID, home: home, directoryExists: SessionLauncher.isDirectory, live: live)
      }.value
      guard generation == previousSessionsGeneration else { return }
      previousSessions = built
    }
  }
}

/// What the Sessions tab's shared-folder question (P7) starts once answered: a Relaunch ask's "Use <other>"
/// for `descriptor`'s project, on the account and model it picked.
private struct UseOtherAsk {
  let descriptor: AgentSessionDescriptor
  let subscription: Subscription
  let model: String
  let makeDefault: Bool
}
