import AppKit
import CommandOSShell
import OrchestrationCore
import SessionPaneCore
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI

/// One grid cell: a one-line status header over the pane's live terminal. No logic here — the status
/// and elapsed text come in already computed by `SessionGridModel` (pure classifier/formatter), and the
/// header's layout is `SessionCellHeader` (SessionPaneCore, where its fit in a narrow cell is tested).
///
/// An agent cell also shows its automation (core-three F1): the context meter, `↻ N` and badges in the
/// header, the pane menu (among the pane buttons, and on a right click on the header), and at most ONE
/// banner between the header and the terminal — the board's highest-priority one, which its
/// `AgentCellReader` reads. A banner that comes or goes resizes the terminal once; its text changing does
/// not move it unless it wraps to another line.
///
/// Focus and hover change only the focus border, the terminal's opacity, and whether the header's
/// buttons show — never a padding or frame on the terminal's path, so neither ever resizes it. The
/// compose chip lives inside the header's fixed height, so switching Option modes never resizes it
/// either.
struct SessionCellView: View {
  let pane: SessionPane
  let store: TerminalViewStore
  let status: PaneStatus
  let elapsed: String
  /// The agent's own copy, when it has one — the branch chip's menu acts on it.
  let worktree: AgentWorktree?
  let isFocused: Bool
  /// The pane was just started: whether its terminal takes focus is the claim's call (R2).
  let newPaneFocus: NewPaneFocus?
  /// The grid's rule for when a cell's terminal takes keyboard focus, and how often the user has chosen
  /// a pane (`GridTerminalFocus`).
  let terminalFocus: GridTerminalFocus
  let focusChoice: Int
  let isMaximized: Bool
  /// Why Relaunch is off: the project's folder is missing (review LOW-2). nil while it can run.
  let relaunchBlockedReason: String?
  /// An agent's context meter, `↻ N` and badges, the one automation banner this cell shows
  /// (`PaneAutomationBoard.primary(for:)`) with its words and buttons as drawn (a button the seam can't run
  /// now is off), and whether it has a pane menu; `.none` for a shell. Its `AgentCellReader` reads them.
  let automation: AgentCellAutomation
  /// The pane menu's items as they stand now, read only when the menu opens (review-f1 B8).
  let menuEntries: () -> [PaneMenuEntry]
  let onBannerAction: (AutomationBannerAction, PaneAutomationBanner) -> Void
  let onMenu: (PaneMenuCommand) -> Void
  let onRotationOptOut: (Bool) -> Void
  let onFocus: () -> Void
  let onToggleMaximize: () -> Void
  let onRelaunch: () -> Void
  let onClose: () -> Void

  @Environment(GitPanelFocus.self) private var gitPanelFocus: GitPanelFocus?
  @Environment(\.cockpitTheme) private var theme
  /// Custom chrome dims in an inactive window, as the system's own focus ring does.
  @Environment(\.appearsActive) private var appearsActive
  @State private var isHovering = false

  private static let focusedBorderWidth: CGFloat = 2
  /// Unfocused terminals dim slightly, so the one that takes typing stands out.
  private static let unfocusedTerminalOpacity = 0.9
  /// Rows of terminal a cell always shows, however short the pane.
  private static let minimumTerminalRows: CGFloat = 2
  /// Header plus two terminal rows plus the border inset: below this the header and terminal collide.
  /// Follows the terminal font (Settings ▸ Terminal), so a view reading it redraws when the font does.
  static var minimumHeight: CGFloat {
    SessionCellHeaderMetrics.height + terminalKeepHeight
  }

  /// Two terminal rows and the border inset: what a banner leaves the terminal before it shows compact.
  static var terminalKeepHeight: CGFloat {
    minimumTerminalRows * TerminalMetrics.cellSize.height + focusedBorderWidth
  }

  /// The smallest usable pane (`PaneSize.smallestUsable` columns, after the widest scroller SwiftTerm may
  /// reserve, as `PaneHostView` counts) plus the border inset on both sides. Follows the terminal font,
  /// like the minimum height: below it the grid scrolls sideways.
  static var minimumWidth: CGFloat {
    CGFloat(PaneSize.smallestUsable.columns) * TerminalMetrics.cellSize.width
      + NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) + 2 * focusedBorderWidth
  }

  /// The stack (`SessionCellStack`, tested in SessionPaneCore) keeps the header at the cell's top, shows the
  /// banner compact in a short cell, and clips to the cell after its frame: nothing draws over a neighbor.
  var body: some View {
    SessionCellStack(
      banner: automation.bannerContent, minimumHeight: Self.minimumHeight,
      terminalKeepHeight: Self.terminalKeepHeight,
      onBannerButton: { [banner = automation.banner] index in
        guard let banner, banner.buttons.indices.contains(index) else { return }
        onBannerAction(banner.buttons[index].action, banner)
      }
    ) {
      header
    } terminal: {
      SessionTerminalView(
        pane: pane, store: store, isFocused: isFocused, onClick: onFocus, newPaneFocus: newPaneFocus,
        terminalFocus: terminalFocus, focusChoice: focusChoice)
        .opacity(isFocused ? 1 : Self.unfocusedTerminalOpacity)
        // Inset by the focus border's width, so the border never covers column 0 or the last row.
        // Constant, so a focus change never resizes the terminal (a resize is a SIGWINCH redraw).
        .padding([.horizontal, .bottom], Self.focusedBorderWidth)
    }
    // Only the focused cell has a border; the grid draws the lines between cells.
    .overlay(
      RoundedRectangle(cornerRadius: 4)
        .strokeBorder(focusBorderStyle, lineWidth: Self.focusedBorderWidth))
    .onHover { isHovering = $0 }
  }

  /// Maximize and close show on the focused cell always (there is no close shortcut), on hover
  /// elsewhere.
  private var header: some View {
    SessionCellHeader(
      label: pane.metadata.label, elapsed: elapsed, status: status, statusColor: statusColor,
      isComposing: store.composeModes.isComposing(pane.id),
      branch: pane.metadata.worktreeBranch, branchHelp: branchHelp, hasBranchMenu: worktree != nil,
      showsPaneButtons: isFocused || isHovering, isMaximized: isMaximized,
      relaunchHelp: relaunchBlockedReason
        ?? (pane.metadata.kind == .agent ? "Resume this conversation" : "Run the command again"),
      canRelaunch: relaunchBlockedReason == nil, relaunchAnchorID: pane.id,
      marks: automation.marks, hasPaneMenu: automation.hasPaneMenu,
      onRelaunch: onRelaunch, onToggleMaximize: onToggleMaximize, onClose: onClose
    ) {
      if let worktree {
        branchMenuItems(worktree)
      }
    } paneMenuItems: {
      PaneMenuContent(entries: menuEntries, onChoose: onMenu, onRotationOptOut: onRotationOptOut)
    }
    .cockpitStrip()
    .contentShape(Rectangle())
    .onTapGesture(perform: onFocus)
    // The same pane menu on a right click anywhere on the header (nothing for a shell).
    .contextMenu {
      if automation.hasPaneMenu {
        PaneMenuContent(entries: menuEntries, onChoose: onMenu, onRotationOptOut: onRotationOptOut)
      }
    }
  }

  /// The branch chip's menu: show the copy's changes in the Git panel, reveal it in Finder, or copy
  /// its path.
  @ViewBuilder
  private func branchMenuItems(_ worktree: AgentWorktree) -> some View {
    Button("Show Changes") {
      gitPanelFocus?.show(worktree.launchDirectory, for: pane.metadata.projectID)
      gitPanelFocus?.requestReveal()
    }
    .disabled(gitPanelFocus == nil)
    Button("Reveal in Finder") {
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: worktree.launchDirectory)])
    }
    Button("Copy Path") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(worktree.launchDirectory, forType: .string)
    }
  }

  private var branchHelp: String {
    guard let branch = pane.metadata.worktreeBranch else { return "" }
    if let worktree {
      return "Runs in its own copy, on branch \(branch): \(worktree.launchDirectory)"
    }
    return "Runs in its own copy, on branch \(branch)"
  }

  /// The theme's accent in the active window, its tertiary text in an inactive one (gray under
  /// System); only the focused cell has a border.
  private var focusBorderStyle: AnyShapeStyle {
    guard isFocused else { return AnyShapeStyle(Color.clear) }
    return appearsActive
      ? AnyShapeStyle(ThemeRoleStyle(.accent)) : AnyShapeStyle(ThemeRoleStyle(.tertiaryText))
  }

  /// The status dot and word: `.green`, `.orange` and `Color.secondary` under System; the theme's
  /// success, warning and muted colors otherwise.
  private var statusColor: Color {
    let role: ThemeRole =
      switch status {
      case .working: .success
      case .waiting: .warning
      case .idle, .exited: .idle
      }
    return theme.roles.ink(role).color ?? .secondary
  }
}
