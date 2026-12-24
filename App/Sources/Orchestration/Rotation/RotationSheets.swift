import AgentStateCore
import AppKit
import CommandOSShell
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SessionRotation
import SwiftUI
import ThemeCoreSwiftUI

/// The bodies of the sheets an agent cell opens (core-three §4): History, Show Handoff and Rotate To… (its
/// picker is F5's `FailoverRotateToSheet`: every account, with its reason, F5 #4). F1 hosts them in the
/// grid (`SessionGridView`); F3 fills the bodies here and never edits the grid files (A18a). Each says
/// plainly what is missing, never fake data.

/// History (pane menu, and a failed rotation's Show Details): every generation of the agent. A replaced
/// one has Resume This Session (CT-151): its conversation in a new pane — or the pane that has it open —
/// and when it can't, the button is off with the reason under it (`HistoryResume`). A click asks first, as
/// a Relaunch does, while the old session's account is known not ready (R23), then New Session's
/// shared-folder question while another agent is live in the folder (P7). The ask's Sign In and "Use
/// <other>" run in the lane once the sheet has closed, and any P7 question for them comes here first: never
/// while the sheet animates out, when SwiftUI may drop it (review-hres SH2).
struct RotationHistorySheet: View {
  let sheet: PaneAutomationSheet
  let automation: AgentAutomationControlling
  /// An earlier History view may finish an awaited Resume after another sheet has replaced it.
  let isCurrent: () -> Bool
  /// The live showing may be this opening on a successor pane, or an owner's new opening.
  let showing: () -> PaneAutomationSheet?
  let onDone: () -> Void
  let onDoneShowing: () -> Void
  /// Closes the sheet; what it is handed runs once the sheet has closed (the grid's onDismiss).
  let onDoneThen: (@escaping () -> Void) -> Void
  /// The grid focuses the pane that has the conversation open.
  let onFocus: (UUID) -> Void
  /// The grid accounts for every launched pane and shows its warning, even if this sheet is stale.
  let onLaunched: (UUID, String?, NewPaneFocus) -> Void
  /// A stale refusal still belongs to the original pane if that pane remains in the grid.
  let onProblem: (UUID, String) -> Void
  /// A continued opening displays an in-flight result on its new pane, above its rows.
  let onContinuedNotice: (String?, Generation?) -> Void
  /// Keep a visible row result for this opening if a later cutover replaces the row's child.
  let onPendingRowNotice: (String?) -> Void
  @Environment(AppModel.self) private var app
  @Environment(\.historyResumeAskActions) private var askActions
  @State private var load: LineageLoad?
  @State private var failureNotice: String?
  @State private var buttons: [Generation: HistoryResume.Button] = [:]
  @State private var endedGenerations: Set<Generation> = []
  @State private var resuming: Generation?
  @State private var problem: HistoryResumeProblem?
  /// A Resume whose account is known not ready asks first (R23), with Relaunch's own prompt.
  @State private var resumeAsk = RelaunchProviderPrompt()
  @State private var askedGeneration: Generation?
  /// The shared-folder question (P7), while it is up: for a Resume, or for the ask's "Use <other>". Each ask
  /// is a new presentation (`SharedFolderQuestion`, review-hres SH2).
  @State private var confirming = SharedFolderQuestion<HistorySharedFolderAsk>()
  /// Invalidates a read from the previous pane or a sheet SwiftUI has dismissed.
  @State private var followToken: UUID?
  /// A manual Resume problem starts a new presentation-owned follow task. Its first read refreshes
  /// the rows and buttons together; no second reader can publish behind that task's exit read.
  @State private var refresh = 0

  var body: some View {
    RotationSheetFrame(
      title: "History — \(sheet.agentName)", onDone: onDone,
      extra: FailoverMoveBackButton(sheet: sheet, automation: automation, onDone: onDone)
    ) {
      if let notice = sheet.failureNotice ?? failureNotice {
        RotationSheetNote(notice)
          .padding(.bottom, 8)
      }
      if let notice = sheet.resumeNotice {
        RotationSheetNote(notice)
          .padding(.bottom, 8)
      }
      if let generation = sheet.resumeConfirmation {
        Button("Confirm shared folder…") {
          if isCurrent() {
            onContinuedNotice(nil, nil)
            askSharedFolder(.resume(generation))
          }
        }
        .padding(.bottom, 8)
      }
      switch load {
      case nil:
        ProgressView().controlSize(.small)
      case .empty?:
        RotationSheetNote("This agent has no history yet.")
      case .unusable(let problem)?:
        RotationSheetNote("Corc can't read this agent's history: \(problem.description)")
      case .loaded(let lineage)?:
        RotationHistoryList(
          rows: RotationHistoryRows.rows(lineage, endedGenerations: endedGenerations) {
            $0.formatted(date: .abbreviated, time: .shortened)
          },
          buttons: buttons, resuming: resuming, problem: problem, onResume: resumeClicked)
      }
    }
    // The readiness ask's popover, at that row's Resume button — outside the content colors (A14.1).
    .backgroundPreferenceValue(RelaunchButtonAnchors.self) { anchors in
      RelaunchAskPresenter(anchors: anchors, session: resumeAsk.session, onDismiss: { _ in resumeAsk.closed() }) {
        resumeAskView
      }
    }
    .onChange(of: askReadiness) { _, readiness in
      if let readiness { resumeAsk.readinessChanged(readiness) }
    }
    // `presenting:` hands each button its ask, even if SwiftUI clears `confirming` before the action runs
    // (review-hres L10). A Resume resumes only in the agent's own folder; "Use <other>" may also start in a
    // new Own copy, as New Session's question offers. Cancel starts nothing.
    .confirmationDialog(
      WorkspaceOverlap.warningTitle, isPresented: isConfirmingSharedFolder, presenting: confirming.start
    ) { ask in
      switch ask {
      case .resume(let generation):
        Button(HistoryResume.resumeInFolderAnyway) { resume(generation, sharedFolderConfirmed: true) }
      case .useOther(let change, let makeDefault):
        Button(WorkspaceOverlap.useOwnCopyTitle) { startOther(change, at: .ownCopy, makeDefault: makeDefault) }
        Button(WorkspaceOverlap.launchInFolderAnywayTitle) { startOther(change, at: .folder, makeDefault: makeDefault) }
      }
      Button("Cancel", role: .cancel) { confirming.closed() }
    } message: { _ in
      Text(WorkspaceOverlap.warningMessage)
    }
    // Keyed by pane: at a cutover the sheet follows the agent to the successor's pane (B13) and reads
    // the lineage again. A manual problem/warning also starts this one owner again, with a new
    // token; the old task cannot publish a late result.
    .task(id: HistoryFollowID(pane: sheet.pane, refresh: refresh)) {
      let token = UUID()
      followToken = token
      failureNotice = automation.rotationHistoryNotice(pane: sheet.pane)
      await HistoryResume.follow(
        pane: sheet.pane,
        reload: { pane in await reload(following: pane, token: token) },
        isCurrent: { followToken == token })
    }
    .onDisappear { followToken = nil }
  }

  private var isConfirmingSharedFolder: Binding<Bool> {
    Binding(get: { confirming.start != nil }, set: { if !$0 { confirming.closed() } })
  }

  /// P7's question for `ask`. One still marked up — a question SwiftUI dropped, which no button closed — goes
  /// down first, and this one goes up on the next run-loop turn, as a new presentation (review-hres SH2).
  private func askSharedFolder(_ ask: HistorySharedFolderAsk) {
    guard !confirming.ask(ask) else { return }
    DispatchQueue.main.async { askSharedFolder(ask) }
  }

  private func reload(following pane: UUID, token: UUID) async -> HistoryResume.FollowSnapshot? {
    await reload(pane: pane) { followToken == token && !Task.isCancelled }
  }

  private func requestRefresh() {
    // Invalidate the old task before SwiftUI starts its replacement. A delayed history or display
    // callback from any earlier task then fails its post-await token check.
    guard followToken != nil else { return }
    followToken = nil
    refresh &+= 1
  }

  /// Commit the row and button from one read together. Check after each await so a cancelled sheet or
  /// an old pane cannot apply a late result to the new pane's state.
  private func reload(pane: UUID, isCurrent: () -> Bool) async -> HistoryResume.FollowSnapshot? {
    guard isCurrent() else { return nil }
    let loaded = await automation.history(pane: pane)
    guard isCurrent() else { return nil }
    guard case .loaded(let lineage) = loaded else {
      load = loaded
      buttons = [:]
      endedGenerations = []
      return .init(lineage: nil, endedGenerations: [])
    }
    let display = await automation.historyDisplay(pane: pane, lineage: lineage)
    guard isCurrent() else { return nil }
    load = loaded
    buttons = display?.buttons ?? [:]
    endedGenerations = display?.endedGenerations ?? []
    return .init(lineage: lineage, endedGenerations: endedGenerations, canDisplay: display != nil)
  }

  // MARK: The readiness ask (R23), as a Relaunch's

  /// What the old session's account reads now.
  private func readiness(for account: Subscription) -> LaunchReadiness {
    ProviderReadinessSource(usage: app.usage).relaunchReadiness(for: account)
  }

  private var askReadiness: LaunchReadiness? {
    resumeAsk.subscription.map(readiness(for:))
  }

  /// A row's click: an account known not ready asks first, on the row's button, and nothing resumes while
  /// the ask shows; a ready or unknown one resumes at once. An ask that opens reads usage again (R2).
  private func resumeClicked(_ generation: Generation) {
    guard resuming == nil, let account = load?.lineage?.record(of: generation)?.start.account else { return }
    let accounts = AgentToolchainConfiguration.current.workspaces(for: account.provider).count
    switch resumeAsk.clicked(
      HistoryResumeRowID.of(generation), subscription: account, providerAccounts: accounts,
      readiness: readiness(for: account))
    {
    case .relaunch:
      resume(generation)
    case .ask(let opened):
      askedGeneration = generation
      if opened { Task { await app.usage.refresh() } }
    }
  }

  @ViewBuilder
  private var resumeAskView: some View {
    if let shown = resumeAsk.shown, let account = resumeAsk.subscription, let generation = askedGeneration {
      RelaunchAskView(
        shown: shown, currentDefault: app.settings.defaultProvider, canSignIn: true,
        canRelaunch: buttons[generation] == .available && resuming == nil, relaunchHelp: "Resume this conversation",
        isOwnCopy: askActions.isOwnCopy(sheet.pane),
        otherSideAccount: ProviderReadinessSource(usage: app.usage).otherSideAccount(for: shown, from: account),
        switchFailure: resumeAsk.switchFailure, makesDefault: $resumeAsk.makesDefault, onFix: fixFromAsk,
        onSwitch: useOtherFromAsk, onRelaunch: resumeFromAsk)
    }
  }

  /// The ask's Sign In (the old session's own account, by the lane's path) or the provider's page. The
  /// sign-in starts once the sheet has closed: the R15 alert it may raise is never lost while the sheet goes
  /// (review-hres SH2).
  private func fixFromAsk() {
    guard case .ask(let ask) = resumeAsk.shown else { return }
    switch ask.fix {
    case .signIn:
      guard let subscription = resumeAsk.signIn() else { return }
      onDoneThen { askActions.signIn(subscription) }
    case .install, .setUp:
      resumeAsk.closed()
      NSWorkspace.shared.open(AgentSetupPage.url(for: ask.provider))
    }
  }

  /// The ask's "Use <other>": a NEW session on the other provider, by the lane's start once the sheet has
  /// closed; the old session stays in History. Into a folder another live agent works in — the agent's
  /// running session counts — New Session's question comes first, here in the sheet, never after it closes
  /// (P7, review-hres S7, SH2). It goes up on the next run-loop turn, once the popover has gone.
  private func useOtherFromAsk(makeDefault: Bool) {
    guard let account = resumeAsk.subscription, let change = resumeAsk.useOther(now: readiness(for: account)) else {
      return
    }
    switch askActions.useOtherStart(sheet.pane) {
    case .at(let place):
      startOther(change, at: place, makeDefault: makeDefault)
    case .confirmSharedFolder:
      DispatchQueue.main.async { askSharedFolder(.useOther(change, makeDefault: makeDefault)) }
    }
  }

  /// Closes the sheet; once it has closed, the lane starts the new session at `place`, with no second
  /// question.
  private func startOther(_ change: RelaunchSwitch, at place: UseOtherPlace, makeDefault: Bool) {
    onDoneThen { askActions.useOther(change, place, makeDefault) }
  }

  /// "Ready now"'s or "can't tell"'s Resume, checked against the facts of now; it runs once the popover has
  /// gone.
  private func resumeFromAsk() {
    guard let generation = askedGeneration, let account = resumeAsk.subscription,
      let click = resumeAsk.relaunchNow(now: readiness(for: account))
    else { return }
    switch click {
    case .relaunch:
      DispatchQueue.main.async { resume(generation) }
    case .ask(let opened):
      if opened { Task { await app.usage.refresh() } }
    }
  }

  // MARK: The resume

  /// One click at a time. A clean launch closes the current sheet; a warned launch keeps its row warning,
  /// and every launched pane reaches the grid with its warning. The shared-folder question comes first
  /// when another agent is live in the folder (P7); Cancel starts nothing. A problem shows under the row,
  /// and the buttons are read again.
  private func resume(_ generation: Generation, sharedFolderConfirmed: Bool = false) {
    guard isCurrent(), resuming == nil else { return }
    if sheet.resumeNotice != nil { onContinuedNotice(nil, nil) }
    onPendingRowNotice(nil)
    resuming = generation
    problem = nil
    let claim = NewPaneFocus()
    Task {
      let outcome = await automation.resumeSession(
        generation, pane: sheet.pane, sharedFolderConfirmed: sharedFolderConfirmed)
      let destination = HistoryResumeDestination(opened: sheet, showing: showing())
      if destination == .samePane { resuming = nil }
      switch outcome {
      case .confirmSharedFolder:
        claim.cancel()
        switch destination {
        case .samePane: askSharedFolder(.resume(generation))
        case .followed:
          onContinuedNotice("This agent moved to a new pane. Confirm the shared folder here to resume this session.", generation)
        case .left: break
        }
      case .focus(let open):
        let wantsFocus = claim.wantsFocus
        claim.cancel()
        switch destination {
        case .samePane:
          onDone()
          onFocus(open)
        case .followed:
          if wantsFocus {
            onDoneShowing()
            onFocus(open)
          } else {
            onContinuedNotice("This session is already open in another pane.", nil)
          }
        case .left: break
        }
      case .launched(let pane, let warning):
        switch destination {
        case .samePane:
          if warning != nil { claim.cancel() }
          if warning == nil { onDone() }
        case .followed:
          if claim.wantsFocus {
            onDoneShowing()
          } else {
            claim.cancel()
            onContinuedNotice(warning ?? "Session resumed in a new pane.", nil)
          }
        case .left: claim.cancel()
        }
        onLaunched(pane, warning, claim)
        if destination == .samePane, let warning {
          onPendingRowNotice(warning)
          problem = HistoryResumeProblem(generation: generation, text: warning)
          requestRefresh()
        }
      case .problem(let text):
        claim.cancel()
        switch destination {
        case .samePane:
          onPendingRowNotice(text)
          problem = HistoryResumeProblem(generation: generation, text: text)
          requestRefresh()
        case .followed: onContinuedNotice(text, nil)
        case .left: onProblem(sheet.pane, text)
        }
      }
    }
  }
}

/// A completion's destination is about the opening, not just the pane that made the request.
/// A new owner opening on the same pane is distinct from a cutover of the same opening.
enum HistoryResumeDestination: Equatable {
  case samePane
  case followed
  case left

  init(opened: PaneAutomationSheet, showing: PaneAutomationSheet?) {
    guard showing?.kind == .history, showing?.presentation == opened.presentation else {
      self = .left
      return
    }
    self = showing?.pane == opened.pane ? .samePane : .followed
  }
}

private struct HistoryFollowID: Hashable {
  let pane: UUID
  let refresh: Int
}

/// What the History sheet's shared-folder question (P7) is about: a Resume, which resumes only in the agent's
/// own folder, or the readiness ask's "Use <other>", which may also start in a new Own copy.
private enum HistorySharedFolderAsk {
  case resume(Generation)
  case useOther(RelaunchSwitch, makeDefault: Bool)
}

/// Show Handoff (pane menu, and the Rotated and Context full banners): the agent's last handoff,
/// read-only, with Save Copy….
struct RotationHandoffSheet: View {
  let sheet: PaneAutomationSheet
  let automation: AgentAutomationControlling
  let onDone: () -> Void
  @State private var handoff: AutomationHandoff??
  @State private var saveProblem: String?

  var body: some View {
    RotationSheetFrame(title: "Handoff — \(sheet.agentName)", onDone: onDone, extra: saveCopy) {
      switch handoff {
      case nil:
        ProgressView().controlSize(.small)
      case .some(nil):
        RotationSheetNote("This agent has no handoff yet.")
      case .some(let saved?):
        VStack(alignment: .leading, spacing: 6) {
          ScrollView {
            Text(saved.text)
              .font(.body.monospaced())
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(minHeight: 200, maxHeight: 360)
          Text(saved.file.lastPathComponent).font(.caption).foregroundStyle(.secondary)
          if let saveProblem { Text(saveProblem).font(.caption).foregroundStyle(ThemeRoleStyle(.errorText)) }
        }
      }
    }
    .task(id: sheet.pane) { handoff = .some(await automation.handoff(pane: sheet.pane)) }
  }

  @ViewBuilder
  private var saveCopy: some View {
    if case .some(let saved?) = handoff {
      Button("Save Copy…") { save(saved) }
    }
  }

  private func save(_ saved: AutomationHandoff) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = saved.file.lastPathComponent
    panel.canCreateDirectories = true
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try saved.text.write(to: url, atomically: true, encoding: .utf8)
      saveProblem = nil
    } catch {
      saveProblem = "The copy couldn't be saved: \(error.localizedDescription)"
    }
  }
}

/// Rotate To… (pane menu): a fresh session for this agent on another account or model, at its next pause
/// (S3 #8). F5 builds the picker.
struct RotateToSheet: View {
  let sheet: PaneAutomationSheet
  let automation: AgentAutomationControlling
  let onDone: () -> Void

  var body: some View {
    FailoverRotateToSheet(sheet: sheet, automation: automation, onDone: onDone)
  }
}

/// A title, the body, and the sheet's buttons. F5's Rotate To… uses it too.
struct RotationSheetFrame<Content: View, Extra: View>: View {
  let title: String
  let onDone: () -> Void
  let doneTitle: String
  let extra: Extra
  let content: () -> Content

  init(
    title: String, onDone: @escaping () -> Void, doneTitle: String = "Done", extra: Extra = EmptyView(),
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.title = title
    self.onDone = onDone
    self.doneTitle = doneTitle
    self.extra = extra
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title)
        .font(.headline)
      content()
      HStack {
        // Done is the default; Rotate To's Rotate (its extra) is, and its Cancel takes no key.
        if doneTitle == "Done" {
          extra
        } else {
          extra.keyboardShortcut(.defaultAction)
        }
        Spacer()
        if doneTitle == "Done" {
          Button(doneTitle, action: onDone).keyboardShortcut(.defaultAction)
        } else {
          Button(doneTitle, action: onDone)
        }
      }
    }
    .padding(20)
    .frame(width: 480, alignment: .leading)
    // Sheet content is themed (themes A14.2).
    .cockpitContentForeground()
  }
}

/// One plain paragraph.
struct RotationSheetNote: View {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  var body: some View {
    Text(text)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }
}
