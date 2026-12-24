import AgentSignalsCore
import AgentSignalsCore
import Foundation
import OrchestrationCore
import SessionPaneCore

/// What an agent cell shows of its automation, and where its clicks go (core-three F1 #2–#4). Glue only:
/// the words are AgentSignalsCore's (`ContextMeterText`), the banner rules the board's, the layout
/// SessionPaneCore's. It reads the signals service's snapshot and the board, and calls the services only
/// through `AgentAutomationControlling` — the one way the grid reaches them (A18a). With no automation
/// a cell shows no marks, no banner and no pane menu — unless a snapshot run asked for `fake`'s.
@MainActor
struct PaneAutomationPresenter {
  let automation: AgentAutomationController?
  /// A snapshot run's fixed stand-ins (`commandos.snapshot.automation`); nil on every normal launch.
  var fake: FakePaneAutomation? = FakePaneAutomation.snapshot

  /// The header may say Waiting before its five-second quiet timer only on a positive Codex screen
  /// read. A missing snapshot or a busy/unclear screen leaves the activity status alone.
  func isVisiblyAwaitingInput(_ pane: UUID) -> Bool {
    guard let hub = automation?.hub, let snapshot = hub.signals.snapshots[pane], snapshot.provider == .codex else { return false }
    return hub.signals.isCodexVisiblyAwaitingInput(pane: pane, state: snapshot.state)
  }

  /// The agent pane's context meter, `↻ N` and badges as of `now`; nothing for a pane the signals service
  /// does not read.
  func marks(_ pane: SessionPane, takeovers: Int, now: Date) -> SessionCellAgentMarks {
    if let fake {
      guard let sample = fake.sample(label: pane.metadata.label) else { return .none }
      return SessionCellAgentMarks(
        context: Self.chip(ContextMeterText(reading: sample.reading, now: now)), takeovers: sample.takeovers,
        badges: sample.badges.map(Self.chip))
    }
    let pane = pane.id
    guard let hub = automation?.hub else { return .none }
    let context = hub.signals.snapshots[pane].map { snapshot in
      Self.chip(ContextMeterText(reading: snapshot.reading, now: now))
    }
    let badges = hub.board.badges(for: pane).map(Self.chip)
    return SessionCellAgentMarks(context: context, takeovers: takeovers, badges: badges)
  }

  static func chip(_ badge: PaneAutomationBadge) -> SessionCellChip {
    SessionCellChip(text: badge.text, help: badge.help, accessibilityLabel: badge.accessibilityLabel)
  }

  static func chip(_ meter: ContextMeterText) -> SessionCellChip {
    SessionCellChip(
      text: meter.chip, help: meter.help, accessibilityLabel: meter.accessibilityLabel, isMuted: meter.tone == .muted)
  }

  // MARK: The banner

  /// The one banner the cell shows: the board's highest-priority one (limit > paused version > rotation >
  /// messages, the input lock first), never more than one.
  func banner(_ pane: SessionPane, now: Date) -> PaneAutomationBanner? {
    if let fake { return fake.sample(label: pane.metadata.label)?.banner }
    return automation?.hub.board.primary(for: pane.id, at: now)
  }

  /// The banner's words, tone and buttons; a button whose action the seam can't run now is off and says
  /// why (F4: Hand Off before F5 is built reads "Not available yet.").
  func content(_ banner: PaneAutomationBanner, pane: UUID) -> SessionCellBannerContent {
    let tone: SessionCellBannerContent.Tone =
      switch banner.tone {
      case .info: .info
      case .warning: .warning
      case .problem: .problem
      }
    let buttons = banner.buttons.map { button in
      SessionCellBannerButton(button.title, unavailableReason: offReason(of: button.action, pane: pane))
    }
    // A Hand Off that can't run says why in the banner's words too, not only on its button (Chase 11-07).
    let why = handOffRefusal(on: banner, pane: pane).flatMap { FailoverText.handOffCantRun(on: banner, why: $0) }
    return SessionCellBannerContent(text: [banner.text, why].compactMap { $0 }.joined(separator: " "), tone: tone, buttons: buttons)
  }

  /// Why `banner`'s Hand Off can't run now; nil while it can, or on a banner with none. Corc's bubble says it too.
  func handOffRefusal(on banner: PaneAutomationBanner, pane: UUID) -> String? {
    guard banner.buttons.contains(where: { $0.action == .handOffNow }) else { return nil }
    return offReason(of: .handOffNow, pane: pane)
  }

  private func offReason(of action: AutomationBannerAction, pane: UUID) -> String? {
    guard let automation, let seamAction = Self.seamAction(for: action) else { return nil }
    if case .unavailable(let reason) = automation.availability(seamAction, pane: pane) { return reason }
    return nil
  }

  /// The seam's action behind a banner button, where the seam can say it can't run now; nil for a button
  /// its own service answers whenever it shows it (Not Now, Cancel, Try Again, …) or the grid's own.
  static func seamAction(for action: AutomationBannerAction) -> AgentAutomationAction? {
    switch action {
    // Start Fresh Session runs through Rotate Now's seam (`RotationService.perform`): it greys as Rotate Now does, a
    // paused pane included (review-anyver delta LOW-D4).
    case .rotateNow, .startFreshSession: .rotateNow
    case .handOffNow: .handOffNow
    case .showPane: .resume
    case .showHandoff: .showHandoff
    case .notNow, .rotateAnyway, .cancelRotation, .tryAgain, .showDetails, .keepDelivering, .turnOnUsage, .dismiss:
      nil
    }
  }

  func perform(_ action: AutomationBannerAction, pane: UUID) {
    automation?.perform(action, pane: pane)
  }

  /// Dismiss, Do Nothing: through the seam, which knows whose banner it is.
  func dismiss(_ source: PaneAutomationSource, pane: UUID) {
    automation?.dismissBanner(source, pane: pane)
  }

  // MARK: The pane menu

  /// Whether the pane has a menu: an agent pane Corc automates (not a shell). Cheap: the items
  /// themselves are read only when the menu opens (`menuEntries`, review-f1 B8).
  func hasPaneMenu(_ pane: SessionPane) -> Bool {
    if let fake { return fake.sample(label: pane.metadata.label) != nil }
    return automation?.hub.agent(ofPane: pane.id) != nil
  }

  /// The pane menu's items as they stand now, each off with the service's reason while it can't run. Only
  /// a cell that drew a menu (`hasPaneMenu`) asks, and the items never decide that again (review-hyg8):
  /// the cell draws once a second, so a pane whose agent went since gets every item off, with the seam's
  /// reason, never an empty menu.
  func menuEntries(_ pane: SessionPane) -> [PaneMenuEntry] {
    if fake != nil { return FakePaneAutomation.menuEntries }
    let pane = pane.id
    guard let automation else { return [] }
    return PaneMenuCommand.allCases.map { command in
      let reason: String? =
        switch automation.availability(Self.action(for: command), pane: pane) {
        case .available: nil
        case .unavailable(let reason): reason
        }
      let isChecked = command == .rotationOptOut && automation.isRotationOptedOut(pane: pane)
      return PaneMenuEntry(command, unavailableReason: reason, isChecked: isChecked)
    }
  }

  static func action(for command: PaneMenuCommand) -> AgentAutomationAction {
    switch command {
    case .rotateNow: .rotateNow
    case .rotateTo: .rotateTo
    case .showHandoff: .showHandoff
    case .history: .history
    case .rotationOptOut: .rotationOptOut
    }
  }

  /// A menu click: Rotate Now goes to the seam at once; the others open their sheet (the opt-out has its
  /// own call). The seam is asked again first, so a click on an item that went off meanwhile does nothing.
  func choose(_ command: PaneMenuCommand, pane: UUID) -> PaneAutomationSheet.Kind? {
    guard let automation, automation.availability(Self.action(for: command), pane: pane).isAvailable else { return nil }
    switch command {
    case .rotateNow:
      automation.rotateNow(pane: pane)
      return nil
    case .rotationOptOut:
      return nil
    case .rotateTo: return .rotateTo
    case .showHandoff: return .handoff
    case .history: return .history
    }
  }

  /// Don't Rotate This Session set to `optOut`: the value the menu's check mark turned to, never a flip of
  /// the state now (review-f1 B12).
  func setRotationOptOut(_ optOut: Bool, pane: UUID) {
    guard let automation, automation.availability(.rotationOptOut, pane: pane).isAvailable else { return }
    automation.setRotationOptOut(optOut, pane: pane)
  }
}
