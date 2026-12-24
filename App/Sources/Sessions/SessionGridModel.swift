import AgentStateCore
import AppKit
import CommandOSShell
import Foundation
import Observation
import SessionAllocation
import SessionPaneCore

/// One project's Sessions grid. The pane LIST is never stored: every refresh re-derives it from the
/// two live registries (shells in `registry`, agents in `agentLauncher`) filtered to this project, and
/// folds it into `layout`, which only holds focus/maximize/mode. A pane closed anywhere (e.g. Stop in
/// the Agents sheet) therefore leaves the grid on the next 1 s tick — it cannot go stale.
@MainActor
@Observable
final class SessionGridModel {
  let project: ProjectContext
  let store: TerminalViewStore
  private let registry: SessionRegistry
  private let agentLauncher: AgentLauncher
  private let waitingAlerts: WaitingAlertMonitor

  private(set) var layout = SessionGridLayout()
  /// The grid is in scroll mode (the Sessions area is below every cell's minimum), set by
  /// `SessionGridView`: no cell then counts as drawn for waiting alerts.
  @ObservationIgnored var isScrolling = false
  private(set) var panes: [UUID: SessionPane] = [:]
  /// The clock the headers are classified against; advanced on every refresh.
  private(set) var nowNanos = PaneClock.nowNanos()
  /// The wall clock of the same refresh: a stale context reading's age counts from it.
  private(set) var now = Date()
  /// The History, Show Handoff or Rotate To… sheet a cell's pane menu or banner opened, while it shows.
  var automationSheet: PaneAutomationSheet? {
    didSet {
      if automationSheet?.id != oldValue?.id { pendingRowResume = nil }
      // A new showing, not the shown sheet following its agent: drop what an earlier sheet left
      // for after it goes (review-hres LO4). History has an identity per opening.
      if automationSheet != nil, automationSheet?.id != oldValue?.id {
        shownSheet = afterAutomationSheet.presented()
      }
    }
  }
  /// What runs once a sheet has closed — never while it animates out of the window, when SwiftUI may drop a
  /// question or an alert it brings up (review-hres SH2). Tied to the showing that left it: it runs only at
  /// that showing's onDismiss, never at a later sheet's close (LO4).
  @ObservationIgnored private var afterAutomationSheet = SheetFollowUp<() -> Void>()
  /// The latest showing of the automation sheet.
  @ObservationIgnored private var shownSheet: SheetPresentation?
  /// A result already shown under a History row, kept until another cutover can replace that child.
  @ObservationIgnored private var pendingRowResume: (presentation: UUID, message: String)?
  /// A failed per-cell action (e.g. Relaunch) or a relaunch's warning, shown as a banner. It clears
  /// when its pane closes, on the next successful launch or relaunch, or when dismissed.
  private(set) var actionBanner = PaneActionBanner()
  /// Agent panes whose Relaunch is still running (it looks up the conversation off the main thread) —
  /// a second click must not start a second relaunch.
  private var relaunchingIDs: Set<UUID> = []
  /// Panes closed while their Relaunch was still running: the relaunch is cancelled (its new pane, if
  /// any, is closed) and its outcome never shown.
  private var cancelledRelaunchIDs: Set<UUID> = []
  /// Panes the user just started (Launch, New Shell, Sign in, Relaunch), each with the claim that
  /// decides whether its terminal takes focus (R2, `NewPaneFocus`). Kept until a cell has seen it and
  /// it is over, or the pane goes.
  private var focusClaims: [UUID: NewPaneFocus] = [:]
  /// When the cells' terminals take keyboard focus. It outlives the cells' hosts, which SwiftUI rebuilds
  /// whenever the grid's structure changes (scroll mode, Grid ↔ Single, maximize, a banner): a rebuilt
  /// host never takes focus because it is new (lane-hosthop).
  let terminalFocus = GridTerminalFocus()
  /// How often the user has chosen a pane — a click, ⌘1–9, Go to. Choosing the focused pane again still
  /// sends typing to it.
  private(set) var focusChoices = 0
  /// The first refresh builds the grid: its focused terminal takes typing (a project switch, R1, R5).
  @ObservationIgnored private var hasRefreshed = false
  /// A cell's Relaunch that asks first (Chase's R23): the agent's account is known not ready. One at a
  /// time, in a popover on that cell's Relaunch button.
  private(set) var relaunchAsk = RelaunchProviderPrompt()
  /// What a Relaunch of an account's session reads now (`ProviderReadinessSource.relaunchReadiness`).
  @ObservationIgnored private let relaunchReadiness: @MainActor (Subscription) -> LaunchReadiness
  /// Reads usage again: an ask that opens checks its "not signed in" again (R2).
  @ObservationIgnored private let refreshUsage: @MainActor () -> Void

  init(
    project: ProjectContext, registry: SessionRegistry, agentLauncher: AgentLauncher,
    waitingAlerts: WaitingAlertMonitor, store: TerminalViewStore,
    relaunchReadiness: @escaping @MainActor (Subscription) -> LaunchReadiness,
    refreshUsage: @escaping @MainActor () -> Void
  ) {
    self.project = project
    self.registry = registry
    self.agentLauncher = agentLauncher
    self.waitingAlerts = waitingAlerts
    self.store = store
    self.relaunchReadiness = relaunchReadiness
    self.refreshUsage = refreshUsage
  }

  var mode: SessionGridLayout.Mode {
    get { layout.mode }
    set { layout.mode = newValue }
  }

  var visiblePanes: [SessionPane] {
    layout.visibleIDs.compactMap { panes[$0] }
  }

  /// The window the grid's cells are in — the workspace window — found through their terminal views.
  var window: NSWindow? {
    layout.visibleIDs.lazy.compactMap { self.store.window(of: $0) }.first
  }

  func refresh() {
    // After the first build, focus the grid moves here on its own takes typing only from the grid
    // (`GridTerminalFocus.AppMove`). Begun before any terminal goes.
    let move = hasRefreshed ? appFocusMove() : nil
    hasRefreshed = true
    // A saved session relaunched from the Agents sheet takes its old pane's cell, which then closes.
    // Only onto a new pane that is still there, as a cell's own Relaunch does.
    let replacements = PaneReplacements.applicable(agentLauncher.takeCellReplacements(projectID: project.id)) {
      agentLauncher.pane($0) != nil
    }
    layout.apply(replacements)
    for replacement in replacements {
      store.release(replacement.old)
      agentLauncher.close(replacement.old)
    }
    let live = SessionRegistry.launchOrder(
      registry.panes(projectID: project.id) + agentLauncher.panes(projectID: project.id))
    panes = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
    layout.reconcile(liveIDs: live.map(\.id))
    if let move { terminalFocus.finish(move, at: focusRequest) }
    // Its pane went (closed in the Agents sheet, or replaced by a relaunch from there): so does the ask.
    if let asked = relaunchAsk.session, panes[asked] == nil { relaunchAsk.closed() }
    actionBanner.reconcile(liveIDs: live.map(\.id))
    let liveIDs = Set(live.map(\.id))
    for (id, claim) in focusClaims where !liveIDs.contains(id) || claim.isSettled {
      claim.cancel()
      focusClaims[id] = nil
    }
    store.prune(keeping: Set(registry.activeSessionIDs).union(agentLauncher.activeSessionIDs))
    nowNanos = PaneClock.nowNanos()
    now = Date()
    // A successor took its pane's cell: the sheet follows the agent there (B13). Its pane went: so does
    // its sheet.
    let priorSheetPane = automationSheet?.pane
    let followed = automationSheet?.following(replacements)
    if followed != automationSheet { automationSheet = followed }
    if let sheet = automationSheet, panes[sheet.pane] == nil { automationSheet = nil }
    if let pendingRowResume, let sheet = automationSheet,
      sheet.presentation == pendingRowResume.presentation, sheet.pane != priorSheetPane
    {
      showContinuedResume(pendingRowResume.message, confirmation: nil, presentation: sheet.presentation)
      self.pendingRowResume = nil
    }
    // Here, not in init: SwiftUI may build throwaway models for `@State`; only the kept one refreshes.
    waitingAlerts.gridShown(self)
  }

  /// Closes the automation sheet; `action` runs once it has closed (`automationSheetClosed`), so what it
  /// brings up — a question, an alert — never comes while the sheet animates out (review-hres SH2).
  func closeAutomationSheet(then action: @escaping () -> Void) {
    if let shownSheet { afterAutomationSheet.leave(action, by: shownSheet) }
    automationSheet = nil
  }

  /// The sheet's onDismiss: runs, once, what that showing left for after it (LO4).
  func automationSheetClosed() {
    guard let shownSheet else { return }
    afterAutomationSheet.dismissed(shownSheet)?()
  }

  /// A pane this view just launched (or a sign-in already running here): show it and focus it, and
  /// its terminal takes typing (R2) — unless the user moved on since the click; then focus stays where
  /// they put it, and the pane joins the grid unfocused, like a pane launched elsewhere. Focusing it
  /// removes its "waiting on you" notification, as any focusing does (a sign-in running here may have
  /// one; review NIT-3). A claim that lapses later never moves the grid's focus back: the old pane's cell
  /// would take typing from where the user went (review MED-1). Append BEFORE refresh — once
  /// `reconcile` has added the id, `append` is a no-op.
  func didLaunch(_ id: UUID, focus claim: NewPaneFocus) {
    actionBanner.dismiss()
    focusClaims[id] = claim
    if claim.wantsFocus {
      layout.append(id)
      layout.focus(id)
      waitingAlerts.paneFocused(id)
    }
    refresh()
  }

  /// History may finish a Resume after its sheet was replaced. The completed launch still joins the
  /// grid; its persistence or opt-out warning belongs to the new pane, whether or not it takes focus.
  func didLaunch(_ id: UUID, warning: String?, focus claim: NewPaneFocus) {
    didLaunch(id, focus: claim)
    if panes[id] != nil { actionBanner.show(warning, about: id) }
  }

  /// A late refusal can be reported only while the pane that made the request is still here.
  func showResumeProblem(_ message: String, about id: UUID) {
    refresh()
    if panes[id] != nil && actionBanner.message == nil { actionBanner.show(message, about: id) }
  }

  /// Deliver a late result to the same History opening after its agent moved panes. A different
  /// opening, even on the same pane, never inherits the earlier click's result.
  func showContinuedResume(_ message: String?, confirmation: Generation?, presentation: UUID) {
    guard let sheet = automationSheet, sheet.kind == .history, sheet.presentation == presentation else { return }
    automationSheet = PaneAutomationSheet(
      kind: sheet.kind, pane: sheet.pane, agentName: sheet.agentName,
      failureNotice: sheet.failureNotice, resumeNotice: message,
      resumeConfirmation: confirmation, presentation: presentation)
  }

  /// A held Resume completion must see replacements the launcher has published before the grid tick.
  /// Refresh also follows the actual sheet or preserves its dismissal, and consumes each replacement once.
  func historyResumeShowing() -> PaneAutomationSheet? {
    refresh()
    return automationSheet
  }

  /// A row's warning or refusal stays under the row until a later cutover rebuilds its child.
  func keepRowResume(_ message: String?, presentation: UUID) {
    guard automationSheet?.kind == .history, automationSheet?.presentation == presentation else { return }
    pendingRowResume = message.map { (presentation, $0) }
  }

  /// The claim of a pane just started, while the grid keeps it (`SessionTerminalView`).
  func focusClaim(for id: UUID) -> NewPaneFocus? {
    focusClaims[id]
  }

  /// Shells are torn down off the main thread here; agents go through `AgentLauncher.close`, which
  /// does the same and also drops them from the Agents list. Closing the focused pane moves the grid's
  /// focus on: typing follows only from the pane the user was typing in (`GridTerminalFocus.AppMove`).
  func close(_ id: UUID) {
    if relaunchingIDs.contains(id) { cancelledRelaunchIDs.insert(id) }
    relaunchAskClosed(id)
    focusClaims.removeValue(forKey: id)?.cancel()
    let move = appFocusMove()
    if let pane = registry.detach(id) {
      DispatchQueue.global(qos: .userInitiated).async { pane.close() }
    } else {
      agentLauncher.close(id)
    }
    store.release(id)
    layout.remove(id)
    terminalFocus.finish(move, at: focusRequest)
    refresh()
  }

  /// A move of the grid's focus the app makes on its own, begun now: before any terminal goes, so it can
  /// tell whether the focused pane's terminal has typing.
  private func appFocusMove() -> GridTerminalFocus.AppMove {
    terminalFocus.beginAppMove(from: layout.focusedID, terminal: layout.focusedID.flatMap(store.terminal(of:)))
  }

  /// The focused cell's request, as the cells make it (`SessionTerminalView`).
  private var focusRequest: GridTerminalFocus.Request? {
    layout.focusedID.map { GridTerminalFocus.Request(paneID: $0, choice: focusChoices) }
  }

  /// A cell's Relaunch click (Chase's R23). A shell, and an agent whose account is ready or unknown,
  /// relaunch at once, as before. An agent whose account is known not ready asks first — New Session's
  /// ask, on that cell's Relaunch button — and its relaunch never runs while the ask shows; an ask that
  /// opens reads usage again (R2). An agent's click passes `unlessOwnCopyIsGone` first.
  func relaunchClicked(_ id: UUID) {
    guard let subscription = agentLauncher.subscription(of: id) else { return relaunch(id) }
    unlessOwnCopyIsGone(id) { self.askOrRelaunch(id, subscription: subscription) }
  }

  /// The gate both of a cell's Relaunches pass first — its ⟲ and its popover's: an Own copy whose folder
  /// is gone cannot resume, whatever the account, so Relaunch says why at once (its banner) before any
  /// ask, as Previous sessions' "Copy removed" row is off, and that session's ask closes. Otherwise
  /// `decide` runs: at once for a session in the project's folder, after the check for an Own copy. The
  /// check reads the disk, on a thread of its own. A pane closed meanwhile gets neither: no ask, and no
  /// "Relaunch failed" banner about a pane that is gone (nits review).
  private func unlessOwnCopyIsGone(_ id: UUID, decide: @escaping @MainActor () -> Void) {
    guard agentLauncher.worktree(of: id) != nil else { return decide() }
    Task {
      let isGone = await OwnThread.run { [agentLauncher] in agentLauncher.ownCopyIsGone(id) }
      guard agentLauncher.pane(id) != nil else { return }
      guard isGone else { return decide() }
      relaunchAskClosed(id)
      relaunch(id)
    }
  }

  /// The ask decides (R23): it names the account when its provider has more than one on this Mac.
  private func askOrRelaunch(_ id: UUID, subscription: Subscription) {
    let accounts = AgentToolchainConfiguration.current.workspaces(for: subscription.provider).count
    switch relaunchAsk.clicked(
      id, subscription: subscription, providerAccounts: accounts, readiness: relaunchReadiness(subscription))
    {
    case .relaunch:
      relaunch(id)
    case .ask(let opened):
      if opened { refreshUsage() }
    }
  }

  /// Newer facts for the asked session's account: the ask may gain "Use <other>", or turn into "… is
  /// ready now." or "Corc can't tell …", and back (R2, R13; corc MED-2, review-relaunch2 MED-1).
  /// The popover stays: only the user relaunches.
  func relaunchReadinessChanged(_ readiness: LaunchReadiness) {
    relaunchAsk.readinessChanged(readiness)
  }

  /// Pane `id` closed, or the user closed its popover (Esc, a click outside): so does its ask — only its
  /// own, never one a click on another cell's Relaunch has just opened (review-relaunch2 MED-2).
  func relaunchAskClosed(_ id: UUID) {
    if relaunchAsk.isShowing(about: id) { relaunchAsk.closed() }
  }

  /// The popover's Relaunch, once it says "ready now" or "can't tell": the user's own click. It passes
  /// the ⟲'s gate first, in the same order (`unlessOwnCopyIsGone`), so a removed copy says so before any
  /// ask comes back (review-relaunch2 r3 NIT). Then it is checked against the facts of now
  /// (review-relaunch2 MED-1) — an account known not ready asks again, and reads usage again (R2). The
  /// relaunch runs on the next run-loop turn, once the popover has gone, as the popovers' other starts do.
  func relaunchFromAsk() {
    guard let id = relaunchAsk.session else { return }
    // The ask has no Relaunch: only "ready now" and "can't tell" do.
    if case .ask = relaunchAsk.shown { return }
    unlessOwnCopyIsGone(id) { self.relaunchNowFromAsk(id) }
  }

  /// "Ready now"'s or "can't tell"'s Relaunch, past the gate: only while the popover is still about
  /// session `id` — the check may have let the user close it, or open another, meanwhile.
  private func relaunchNowFromAsk(_ id: UUID) {
    guard relaunchAsk.isShowing(about: id), let subscription = relaunchAsk.subscription,
      let click = relaunchAsk.relaunchNow(now: relaunchReadiness(subscription))
    else { return }
    switch click {
    case .relaunch:
      DispatchQueue.main.async { self.relaunch(id) }
    case .ask(let opened):
      if opened { refreshUsage() }
    }
  }

  /// The ask's "Make <other> my default" box, kept for its session's popover (R14): the popover builds
  /// the box anew each time the ask comes back after "can't tell" or "ready now".
  var relaunchAskMakesDefault: Bool {
    get { relaunchAsk.makesDefault }
    set { relaunchAsk.makesDefault = newValue }
  }

  /// The ask's "Sign In to <provider>…": the session's own account, and the ask closes.
  func relaunchAskSignIn() -> Subscription? {
    relaunchAsk.signIn()
  }

  /// The ask's "Use <other>", checked against `now` (R13): what to start, and the ask closes; or nil,
  /// and the ask says why.
  func relaunchAskUseOther(now: LaunchReadiness) -> RelaunchSwitch? {
    relaunchAsk.useOther(now: now)
  }

  /// The popover's Install or Set Up opened a web page.
  func closeRelaunchAsk() {
    relaunchAsk.closed()
  }

  /// Relaunch an exited pane into the SAME slot: a shell re-runs its command; an agent resumes its
  /// conversation (or the banner says plainly why it can't — never a silent fresh start). The click is
  /// a start like Launch: the relaunched pane takes focus and typing (R2), unless the user moved on while
  /// an agent's resume was looked up. Only through `relaunchClicked`, which asks first when it must.
  private func relaunch(_ id: UUID) {
    let claim = NewPaneFocus()
    guard registry.pane(id) == nil else {
      do {
        didRelaunch(id, as: try registry.relaunch(id), warning: nil, focus: claim)
      } catch {
        claim.cancel()
        actionBanner.show("Relaunch failed: \(agentLauncher.message(for: error))", about: id)
      }
      return
    }
    guard relaunchingIDs.insert(id).inserted else {
      claim.cancel()
      return
    }
    Task {
      defer {
        relaunchingIDs.remove(id)
        cancelledRelaunchIDs.remove(id)
      }
      do {
        let outcome = try await agentLauncher.relaunch(id)
        guard !cancelledRelaunchIDs.contains(id) else {
          claim.cancel()
          agentLauncher.close(outcome.id)
          refresh()
          return
        }
        // The new pane was closed before this ran (a refresh showed it, and it was closed): swapping
        // it in would put a dead pane in the slot and close the old one — keep the old one instead.
        guard agentLauncher.pane(outcome.id) != nil else {
          claim.cancel()
          refresh()
          return
        }
        // Swap the slot BEFORE the old pane leaves the registry, so no refresh can drop it.
        didRelaunch(id, as: outcome.id, warning: outcome.persistenceWarning, focus: claim) { agentLauncher.close(id) }
      } catch {
        claim.cancel()
        guard !cancelledRelaunchIDs.contains(id) else { return }
        actionBanner.show("Relaunch failed: \(agentLauncher.message(for: error))", about: id)
      }
    }
  }

  /// Moves `newID` into `id`'s slot and focuses it unless the user moved on (`claim`), then runs
  /// `closeOld` (the old pane leaves its registry), then refreshes — in that order, so the refresh
  /// neither drops the slot nor re-adds the old pane.
  private func didRelaunch(
    _ id: UUID, as newID: UUID, warning: String?, focus claim: NewPaneFocus, closeOld: () -> Void = {}
  ) {
    actionBanner.show(warning, about: newID)
    store.release(id)
    layout.replace(id, with: newID)
    focusClaims[newID] = claim
    if claim.wantsFocus { layout.focus(newID) }
    closeOld()
    refresh()
  }

  func dismissActionBanner() { actionBanner.dismiss() }

  /// Focusing a pane also removes its "waiting on you" notification. The user chose it: its terminal
  /// takes focus, whatever a claim of its own would say — even if its cell was focused already. A pane
  /// not in the grid is no choice: the focused pane must not take typing for it.
  func focus(_ id: UUID) {
    focusClaims.removeValue(forKey: id)?.cancel()
    layout.focus(id)
    if layout.focusedID == id { focusChoices += 1 }
    waitingAlerts.paneFocused(id)
  }

  /// ⌘1–⌘9 choose the pane at `index`, as a click does; past the last pane, nothing.
  func focus(index: Int) {
    guard layout.ids.indices.contains(index) else { return }
    focus(layout.ids[index])
  }
  func toggleMaximize() { layout.toggleMaximize() }

  func status(of pane: SessionPane, visiblyAwaitingInput: Bool = false) -> PaneStatus {
    PaneStatusClassifier.headerStatus(
      pane.activity.snapshot(), kind: pane.metadata.kind, nowNanos: nowNanos,
      visiblyAwaitingInput: visiblyAwaitingInput)
  }

  /// The own copy an agent pane runs in; nil for shells and agents in the project folder.
  func worktree(of pane: SessionPane) -> AgentWorktree? {
    agentLauncher.worktree(of: pane.id)
  }

  /// Why pane `id`'s Relaunch is off: the project's folder is missing (`offersNewSessions` is false),
  /// or its Own copy's repository folder is among `missingFolders` (AppModel's missing-folder check).
  /// nil while it can run. The one rule for the cell's ⟲ and for its popover's Relaunch, which keeps
  /// the same gate (review-relaunch2 LOW-1).
  func relaunchBlockedReason(of id: UUID, offersNewSessions: Bool, missingFolders: Set<String>) -> String? {
    MissingFolderLaunchGate.relaunchBlockedReason(
      offersNewSessions: offersNewSessions, projectName: project.name,
      copyRepositoryFolder: agentLauncher.worktree(of: id)?.repositoryToplevel, missingFolders: missingFolders)
  }

  func elapsed(of pane: SessionPane) -> String {
    let launchedAt = pane.activity.snapshot().launchedAtNanos
    return ElapsedFormatter.string(nanoseconds: nowNanos > launchedAt ? nowNanos - launchedAt : 0)
  }
}
