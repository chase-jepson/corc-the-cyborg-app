import CommandOSShell
import OrchestrationCore
import SessionPaneCore
import SettingsCore
import SwiftUI

/// Every visible pane of the project as a grid of live terminals (1–2 side by side, 3–4 as 2×2, 5–6
/// as 3×2, 7–9 as 3×3), or just the focused / maximized one. Layout math is
/// `SessionGridLayout.shape`; this view only draws it.
struct SessionGridView: View {
  let grid: SessionGridModel
  /// The empty pane's New Shell starts a shell at once (R3); New Agent opens the New Session popover
  /// on Agent.
  let onNewSession: (LaunchKind) -> Void
  /// A launch is still running ("Starting shell…", "Creating copy…"): New Shell is off, as Launch is,
  /// so a second click cannot make a second shell (review NIT-4).
  let isLaunching: Bool
  /// False while the project's folder is missing: no New Shell or New Agent (QA pass 5 B6), and
  /// Relaunch is off on every tile (review LOW-2) — an Own copy's too, as its resume locks the copy with
  /// git in the repository's folder, the missing one (re-review MED-1).
  @Environment(\.offersNewSessions) private var offersNewSessions
  /// Its `missingRepositoryFolders`: an Own-copy tile's Relaunch is off while its repository's folder is
  /// missing, even while the project's folder is there (`MissingFolderLaunchGate`). AppModel's
  /// missing-folder check finds them, so the view never touches the disk.
  @Environment(AppModel.self) private var app

  /// Between cells (drawn as a separator line) and around the grid (left clear).
  private let spacing: CGFloat = 1
  /// The cell a mouse click just focused. Scrolling it would move its text under a drag-select, and
  /// the user can already see it, so that one focus change does not scroll.
  @State private var clickFocusedID: UUID?
  /// `↻ N` for the agents on screen (core-three §4).
  @State private var takeovers = AgentTakeoverCounts()

  var body: some View {
    VStack(spacing: 0) {
      if grid.visiblePanes.contains(where: { $0.metadata.kind == .agent }) {
        NotificationsOffBanner(permission: .shared)
      }
      panes
    }
    .task { [grid, takeovers, automation = app.automation] in
      await takeovers.follow(panes: { grid.visiblePanes.map(\.id) }, automation: automation)
    }
    // A cell's History, Show Handoff or Rotate To… (core-three F1 #4). The grid hosts them; F3 fills the
    // bodies (`RotationSheets.swift`). What a sheet left for after it runs once it has closed (SH2).
    .sheet(item: automationSheet, onDismiss: grid.automationSheetClosed) { sheet in
      automationSheetBody(sheet)
    }
  }

  private var automationSheet: Binding<PaneAutomationSheet?> {
    Binding(get: { grid.automationSheet }, set: { grid.automationSheet = $0 })
  }

  @ViewBuilder
  private func automationSheetBody(_ sheet: PaneAutomationSheet) -> some View {
    if let automation = app.automation {
      let done = { grid.automationSheet = nil }
      switch sheet.kind {
      case .history:
        // The outer sheet follows a cutover; the child must start with empty rows and asks for its new pane.
        let isCurrent = { grid.automationSheet?.id == sheet.id && grid.automationSheet?.pane == sheet.pane }
        RotationHistorySheet(
          sheet: sheet, automation: automation, isCurrent: isCurrent,
          showing: { grid.historyResumeShowing() },
          onDone: { if isCurrent() { done() } },
          onDoneShowing: {
            if grid.automationSheet?.kind == .history && grid.automationSheet?.presentation == sheet.presentation {
              done()
            }
          },
          onDoneThen: { if isCurrent() { grid.closeAutomationSheet(then: $0) } },
          onFocus: { grid.focus($0) },
          onLaunched: { grid.didLaunch($0, warning: $1, focus: $2) },
          onProblem: { grid.showResumeProblem($1, about: $0) },
          onContinuedNotice: { grid.showContinuedResume($0, confirmation: $1, presentation: sheet.presentation) },
          onPendingRowNotice: { grid.keepRowResume($0, presentation: sheet.presentation) })
          .id("\(sheet.id):\(sheet.pane.uuidString)")
      case .handoff: RotationHandoffSheet(sheet: sheet, automation: automation, onDone: done)
      case .rotateTo: RotateToSheet(sheet: sheet, automation: automation, onDone: done)
      }
    }
  }

  private var presenter: PaneAutomationPresenter {
    PaneAutomationPresenter(automation: app.automation)
  }

  @ViewBuilder
  private var panes: some View {
    let visible = grid.visiblePanes
    if visible.isEmpty {
      // Holds no state. Bordered, not prominent: the toolbar's New Session is the window's one tinted
      // action (themes A14.4).
      ContentUnavailableView {
        Label("No Sessions", systemImage: "terminal")
      } description: {
        Text(folderBlockedReason ?? "Start a shell or an agent in \(grid.project.name).")
      } actions: {
        if offersNewSessions {
          Button("New Shell") { onNewSession(.shell) }
            .buttonStyle(.bordered)
            .disabled(isLaunching)
            .help("Start a shell in this project. Settings ▸ General sets which shell.")
          Button("New Agent") { onNewSession(.agent) }
            .buttonStyle(.bordered)
            .help("Pick an agent and its model, then launch it")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      // Too short or too narrow for every cell's minimum (many panes, a small pane, a large terminal
      // font): the grid keeps its minimum on that axis and scrolls, rather than squeezing terminals to
      // nothing under overlapping headers or below the smallest usable pane. Both minimums follow the
      // terminal font, so a larger font in Settings can turn scrolling on.
      let minimumHeight = SessionGridLayout.minimumHeight(
        count: visible.count, cellMinimumHeight: SessionCellView.minimumHeight, spacing: spacing)
      let minimumWidth = SessionGridLayout.minimumWidth(
        count: visible.count, cellMinimumWidth: SessionCellView.minimumWidth, spacing: spacing)
      GeometryReader { proxy in
        let scrolls = SessionGridLayout.scrolls(
          width: proxy.size.width, height: proxy.size.height, minimumWidth: minimumWidth,
          minimumHeight: minimumHeight)
        if !scrolls.horizontally && !scrolls.vertically {
          cells(visible, isScrolling: false)
            .onAppear { grid.isScrolling = false }
        } else {
          scrollingCells(
            visible, width: scrolls.horizontally ? minimumWidth : nil,
            height: scrolls.vertically ? minimumHeight : nil
          )
          .onAppear { grid.isScrolling = true }
        }
      }
    }
  }

  /// Scroll mode keeps the focused cell on screen: when scroll mode turns on, and whenever focus
  /// moves by keyboard or code (cycling, launch, a notification can focus a cell that is scrolled
  /// away) — but not when a click inside the cell moved it there. It scrolls along the axes given a
  /// size (the grid's minimum there); the other axis takes the space offered.
  private func scrollingCells(_ visible: [SessionPane], width: CGFloat?, height: CGFloat?) -> some View {
    var axes: Axis.Set = []
    if width != nil { axes.insert(.horizontal) }
    if height != nil { axes.insert(.vertical) }
    return ScrollViewReader { reader in
      ScrollView(axes) {
        cells(visible, isScrolling: true).frame(width: width, height: height)
      }
      .onAppear { scrollToFocused(reader) }
      .onChange(of: grid.layout.focusedID) { _, focusedID in
        let isFromClick = focusedID != nil && focusedID == clickFocusedID
        clickFocusedID = nil
        if !isFromClick { scrollToFocused(reader) }
      }
    }
  }

  private func scrollToFocused(_ reader: ScrollViewProxy) {
    guard let focusedID = grid.layout.focusedID else { return }
    // Deferred: on appear the cells have not been laid out inside the scroll view yet. No anchor:
    // the scroll view moves the least it can, and not at all for a cell already wholly visible.
    DispatchQueue.main.async {
      withAnimation(.easeInOut(duration: 0.15)) { reader.scrollTo(focusedID) }
    }
  }

  /// A `spacing`-thick line between rows and between the slots of a row: the same geometry as stack
  /// spacing, so `SessionGridLayout.minimumHeight` still counts it.
  private func cells(_ visible: [SessionPane], isScrolling: Bool) -> some View {
    let shape = SessionGridLayout.shape(count: visible.count)
    return VStack(spacing: 0) {
      ForEach(0..<shape.rows, id: \.self) { row in
        if row > 0 {
          separator.frame(height: spacing)
        }
        HStack(spacing: 0) {
          let start = row * shape.columns
          let rowPanes = visible[start..<min(start + shape.columns, visible.count)]
          ForEach(rowPanes, id: \.id) { pane in
            if pane.id != rowPanes.first?.id {
              separator.frame(width: spacing)
            }
            cell(pane, isScrolling: isScrolling)
          }
          // Keep every column the same width when the last row is short. The slot itself stays clear.
          ForEach(0..<max(0, start + shape.columns - visible.count), id: \.self) { _ in
            separator.frame(width: spacing)
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
    }
    .padding(spacing)
  }

  private var separator: some View {
    Rectangle().fill(CockpitStyle.separator)
  }

  /// Why no session can start here: the project's folder is missing. nil while it is there.
  private var folderBlockedReason: String? {
    MissingFolderLaunchGate.blockedReason(offersNewSessions: offersNewSessions, projectName: grid.project.name)
  }

  /// An agent cell's automation is read by its own `AgentCellReader`, never here: this body reads no pane's
  /// snapshot or board entries, so one pane's change runs neither it nor another cell (review-f1 B8).
  private func cell(_ pane: SessionPane, isScrolling: Bool) -> some View {
    let presenter: PaneAutomationPresenter? = pane.metadata.kind == .agent ? self.presenter : nil
    return AgentCellReader(pane: pane, presenter: presenter, takeovers: takeovers, now: grid.now) { automation in
      cellView(pane, isScrolling: isScrolling, presenter: presenter, automation: automation)
    }
    .id(pane.id)
  }

  /// `isScrolling`: only scroll mode clears `clickFocusedID`, so only scroll mode records it.
  private func cellView(
    _ pane: SessionPane, isScrolling: Bool, presenter: PaneAutomationPresenter?, automation: AgentCellAutomation
  ) -> SessionCellView {
    SessionCellView(
      pane: pane,
      store: grid.store,
      status: grid.status(of: pane, visiblyAwaitingInput: presenter?.isVisiblyAwaitingInput(pane.id) ?? false),
      elapsed: grid.elapsed(of: pane),
      worktree: grid.worktree(of: pane),
      isFocused: grid.layout.focusedID == pane.id,
      newPaneFocus: grid.focusClaim(for: pane.id),
      terminalFocus: grid.terminalFocus,
      focusChoice: grid.focusChoices,
      isMaximized: grid.layout.maximizedID == pane.id,
      relaunchBlockedReason: grid.relaunchBlockedReason(
        of: pane.id, offersNewSessions: offersNewSessions, missingFolders: app.missingRepositoryFolders),
      automation: automation,
      // Read when the menu opens, not when the cell draws (each read asks the services).
      menuEntries: { presenter?.menuEntries(pane) ?? [] },
      onBannerAction: { action, banner in bannerClicked(action, on: banner, pane: pane) },
      onMenu: { command in menuChosen(command, pane: pane) },
      onRotationOptOut: { optOut in presenter?.setRotationOptOut(optOut, pane: pane.id) },
      onFocus: {
        if isScrolling, grid.layout.focusedID != pane.id { clickFocusedID = pane.id }
        grid.focus(pane.id)
      },
      onToggleMaximize: {
        grid.focus(pane.id)
        grid.toggleMaximize()
      },
      onRelaunch: { grid.relaunchClicked(pane.id) },
      onClose: { grid.close(pane.id) })
  }

  // MARK: Automation clicks (core-three F1 #3, #4)

  /// A banner button: through Corc's one banner dispatcher, which the bubble uses too (step 6 U2 #2,
  /// `CorcAskDispatcher.swift`): `AskAnswer.perform` re-reads the live board and keeps the run's answered latch. The
  /// grid still answers its own clicks — the pane's sheet and its focus — through these two.
  private func bannerClicked(_ action: AutomationBannerAction, on banner: PaneAutomationBanner, pane: SessionPane) {
    let cell = CorcCellActions(
      openSheet: {
        grid.automationSheet = PaneAutomationSheet(
          kind: $0, pane: pane.id, agentName: pane.metadata.label,
          failureNotice: RotationHistoryNotice.failure(in: [banner]))
      },
      focus: { grid.focus(pane.id) })
    app.corc?.asks.cellClicked(action, on: banner, pane: pane.id, cell: cell)
  }

  private func menuChosen(_ command: PaneMenuCommand, pane: SessionPane) {
    guard let kind = presenter.choose(command, pane: pane.id) else { return }
    grid.automationSheet = PaneAutomationSheet(kind: kind, pane: pane.id, agentName: pane.metadata.label)
  }
}
