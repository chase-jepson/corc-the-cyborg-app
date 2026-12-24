import SwiftUI
import ThemeCoreSwiftUI

public enum SessionCellHeaderMetrics {
  /// The header's fixed height. Constant, so focus and hover never move the terminal under it.
  public static let height: CGFloat = 20
}

/// A session grid cell's one-line header — layout only. The app passes the text, colour, branch-menu
/// items, and actions, and adds the background and tap-to-focus. It lives here rather than in the
/// app so its fit is tested (`SessionCellHeaderLayoutTests`): the focused cell must always show its
/// close button (there is no close shortcut), even in a 3×3 grid in the narrowest window, where
/// cells are about 142 pt wide.
///
/// Narrow cells give way in this order: elapsed (all of it, never a cut-off "1"), then the branch
/// (middle-truncated), then the long forms of Relaunch, the status and the compose chip (the word →
/// an icon, "Exited (code 0)" → "Exited", "⌥ Compose" → "⌥" → nothing), then the label
/// (middle-truncated). The dot, the short status word, the Relaunch icon, and the buttons never
/// shrink: the stack reserves their minimum widths before any text gets its share. The header is
/// never wider than the cell it is offered.
///
/// With `relaunchAnchorID`, the Relaunch button's bounds go up as `RelaunchButtonAnchors`: a Relaunch
/// that asks first (Chase's R23) shows its popover there, presented by the grid from above its content
/// colors.
///
/// An agent cell adds its `marks` (core-three §4, F1 #2): `↻ N` beside the name, the services' badges
/// (`✉ 1`) and the context meter chip (`42%`) before the status word, and the pane menu among the pane
/// buttons. Each mark shows in full or not at all, and every one gives way before the label is cut:
/// after elapsed, the branch and the long forms, the badges go, then the meter, then `↻ N`. That rank is
/// the order each mark is offered room in — `↻ N` first, with the name — so a mark never shows while one
/// ranked above it, as wide or wider, is hidden. A narrower lower-ranked mark may still fit the room a
/// wider one above it could not use: `✉ 1` can show beside a hidden `42% · 12 min` (review-f1 B4).
public struct SessionCellHeader<BranchItems: View, PaneMenuItems: View>: View {
  private static var spacing: CGFloat { 4 }
  /// Below the label (2), above the branch (1): the label outranks the long forms of the status and
  /// Relaunch, whose short forms stay reserved.
  private static var longFormPriority: Double { 1.5 }
  /// The agent marks, below the label and above the long forms: each shows while the label still fits.
  /// `↻ N`'s ranks it only against the label, in the name's slot; it outranks the meter because that slot
  /// (2) is offered room before the status group's (review-f1 B4).
  private static var takeoverPriority: Double { 1.9 }
  private static var contextPriority: Double { 1.8 }
  private static var badgePriority: Double { 1.7 }

  private let label: String
  private let elapsed: String
  private let status: PaneStatus
  private let statusColor: Color
  private let isComposing: Bool
  private let branch: String?
  private let branchHelp: String
  private let hasBranchMenu: Bool
  private let branchItems: BranchItems
  private let showsPaneButtons: Bool
  private let isMaximized: Bool
  private let relaunchHelp: String
  private let canRelaunch: Bool
  private let relaunchAnchorID: UUID?
  private let marks: SessionCellAgentMarks
  private let hasPaneMenu: Bool
  private let paneMenuItems: PaneMenuItems
  private let onRelaunch: () -> Void
  private let onToggleMaximize: () -> Void
  private let onClose: () -> Void

  /// `isComposing`: the pane's Option key types accented characters (⌥⌘O, or the Settings default),
  /// shown as a chip. `branch`: the own copy's `cos/…` branch, shown as a chip; with `hasBranchMenu`
  /// the chip opens a menu of `branchItems`. `showsPaneButtons`: maximize and close show (focused or
  /// hovered); hidden, they keep their space so nothing shifts. `canRelaunch`: false greys Relaunch out
  /// (its project's folder is missing, review LOW-2); `relaunchHelp` then says why. `relaunchAnchorID`:
  /// the pane the Relaunch button's bounds go up for (`RelaunchButtonAnchors`, R23). `marks`: an agent
  /// cell's context meter, `↻ N` and badges. `hasPaneMenu`: an agent cell's pane menu of `paneMenuItems`
  /// shows among the pane buttons (shown and hidden with them).
  public init(
    label: String, elapsed: String, status: PaneStatus, statusColor: Color, isComposing: Bool,
    branch: String?, branchHelp: String, hasBranchMenu: Bool,
    showsPaneButtons: Bool, isMaximized: Bool, relaunchHelp: String, canRelaunch: Bool = true,
    relaunchAnchorID: UUID? = nil, marks: SessionCellAgentMarks = .none, hasPaneMenu: Bool = false,
    onRelaunch: @escaping () -> Void, onToggleMaximize: @escaping () -> Void, onClose: @escaping () -> Void,
    @ViewBuilder branchItems: () -> BranchItems, @ViewBuilder paneMenuItems: () -> PaneMenuItems
  ) {
    self.label = label
    self.elapsed = elapsed
    self.status = status
    self.statusColor = statusColor
    self.isComposing = isComposing
    self.branch = branch
    self.branchHelp = branchHelp
    self.hasBranchMenu = hasBranchMenu
    self.branchItems = branchItems()
    self.showsPaneButtons = showsPaneButtons
    self.isMaximized = isMaximized
    self.relaunchHelp = relaunchHelp
    self.canRelaunch = canRelaunch
    self.relaunchAnchorID = relaunchAnchorID
    self.marks = marks
    self.hasPaneMenu = hasPaneMenu
    self.paneMenuItems = paneMenuItems()
    self.onRelaunch = onRelaunch
    self.onToggleMaximize = onToggleMaximize
    self.onClose = onClose
  }

  public var body: some View {
    HStack(spacing: Self.spacing) {
      Circle()
        .fill(statusColor)
        .frame(width: 8, height: 8)
      name
        .layoutPriority(2)
      if let branch {
        branchChip(branch)
          .layoutPriority(1)
      }
      elapsedText
      statusGroup
      if isComposing {
        composeChip
          .layoutPriority(Self.longFormPriority)
      }
      Spacer(minLength: 0)
      if case .exited = status {
        relaunchButton
          .layoutPriority(Self.longFormPriority)
      }
      paneButtons
        .layoutPriority(3)
    }
    // .caption: the 142 pt budget is measured at this size (a larger one does not fit a 3×3 cell).
    .font(.caption)
    .padding(.horizontal, 6)
    // Never wider than the cell: what does not fit truncates, and the dot stays at the leading edge.
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .frame(height: SessionCellHeaderMetrics.height)
  }

  /// The label, then `↻ N` in the same slot: a mark that gives way takes no stack spacing with it (the
  /// narrowest cell has none to spare). Inside, the label comes first: `↻` shows only while the label
  /// has its full width.
  private var name: some View {
    HStack(spacing: 0) {
      Text(label)
        .lineLimit(1)
        .truncationMode(.middle)
        .layoutPriority(2)
        .anchorPreference(key: SessionCellHeaderLabelBoundsKey.self, value: .bounds) { $0 }
      if marks.takeovers > 0 {
        takeoverMark(marks.takeovers)
          .layoutPriority(Self.takeoverPriority)
      }
    }
  }

  /// The badges and the meter, then the status word, in one slot: the marks carry their own spacing, so
  /// a mark that gives way leaves no gap. The slot ranks below the name (the marks go before the label is
  /// cut); inside, the marks come before the status word's long form, and the meter before the badges.
  private var statusGroup: some View {
    HStack(spacing: 0) {
      // By place: two sources may publish the same words.
      ForEach(Array(marks.badges.enumerated()), id: \.offset) { _, badge in
        fullOrNothing(markChip(badge).padding(.trailing, Self.spacing))
          .anchorPreference(key: SessionCellHeaderBadgeBoundsKey.self, value: .bounds) { $0 }
          .layoutPriority(Self.badgePriority)
      }
      if let context = marks.context {
        fullOrNothing(markChip(context).monospacedDigit().padding(.trailing, Self.spacing))
          .anchorPreference(key: SessionCellHeaderContextBoundsKey.self, value: .bounds) { $0 }
          .layoutPriority(Self.contextPriority)
      }
      statusWord
        .layoutPriority(Self.longFormPriority)
    }
    .layoutPriority(Self.contextPriority)
  }

  /// The time since launch in full, or nothing: squeezed, "12m" drew as "1", which reads as a count.
  /// Still the first to give way (priority 0).
  private var elapsedText: some View {
    ViewThatFits(in: .horizontal) {
      Text(elapsed)
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .fixedSize()
      Color.clear.frame(width: 0)
    }
    .anchorPreference(key: SessionCellHeaderElapsedBoundsKey.self, value: .bounds) { $0 }
  }

  /// "Exited (code 0)" while it fits, else "Exited"; the full word stays in the tooltip.
  private var statusWord: some View {
    ViewThatFits(in: .horizontal) {
      Text(status.label).fixedSize()
      Text(status.shortLabel).fixedSize()
    }
    .foregroundStyle(statusColor)
    .help(status.label)
  }

  /// The word while it fits; in a cell too narrow for it, an icon (same action and tooltip). Greyed out,
  /// it keeps its place. `.help` wraps `.disabled`, so the tooltip is not inside the disabled part
  /// (whether macOS shows a tooltip over a disabled button is not checked headless).
  private var relaunchButton: some View {
    ViewThatFits(in: .horizontal) {
      Button("Relaunch", action: onRelaunch)
        .buttonStyle(.borderless)
        .fixedSize()
      Button(action: onRelaunch) {
        Image(systemName: "arrow.clockwise")
      }
      .buttonStyle(.borderless)
      .fixedSize()
      .accessibilityLabel("Relaunch")
    }
    .disabled(!canRelaunch)
    .help(relaunchHelp)
    .anchorPreference(key: RelaunchButtonAnchors.self, value: .bounds) { anchor in
      relaunchAnchorID.map { [$0: anchor] } ?? [:]
    }
  }

  private var paneButtons: some View {
    HStack(spacing: Self.spacing) {
      if hasPaneMenu {
        paneMenu
      }
      Button(action: onToggleMaximize) {
        Image(systemName: isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
      }
      .buttonStyle(.borderless)
      .help(isMaximized ? "Restore" : "Maximize")
      Button(action: onClose) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless)
      .help("Close")
      .anchorPreference(key: SessionCellHeaderCloseBoundsKey.self, value: .bounds) { $0 }
    }
    .fixedSize()
    .opacity(showsPaneButtons ? 1 : 0)
    // Hidden means unreachable too: no pointer, no Full Keyboard Access focus, no VoiceOver stop.
    .allowsHitTesting(showsPaneButtons)
    .disabled(!showsPaneButtons)
    .accessibilityHidden(!showsPaneButtons)
  }

  /// The agent's pane menu (core-three §4): a plain button-style menu lays out as its label, the same
  /// size as the borderless buttons beside it.
  private var paneMenu: some View {
    Menu {
      paneMenuItems
    } label: {
      Image(systemName: "ellipsis")
        .frame(minHeight: SessionCellHeaderMetrics.height)
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("Session actions")
    .accessibilityLabel("Session Actions")
  }

  /// `↻ 2`: a fresh session took over twice (rotation or failover). Full or nothing, with its own
  /// leading space.
  private func takeoverMark(_ count: Int) -> some View {
    fullOrNothing(
      Text("↻ \(count)")
        .monospacedDigit()
        .foregroundStyle(ThemeRoleStyle(.secondaryText))
        .padding(.leading, Self.spacing)
    )
    .help(count == 1 ? "A fresh session took over once." : "A fresh session took over \(count) times.")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(count == 1 ? "Rotated once" : "Rotated \(count) times")
    .anchorPreference(key: SessionCellHeaderTakeoverBoundsKey.self, value: .bounds) { $0 }
  }

  /// The context meter or a service's badge: the branch chip's fill, primary text (grey when muted).
  private func markChip(_ mark: SessionCellChip) -> some View {
    chip(mark.text)
      .foregroundStyle(ThemeRoleStyle(mark.isMuted ? .secondaryText : .text))
      .help(mark.help)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(mark.accessibilityLabel)
  }

  /// `view` at its own width while it fits, else nothing (0 wide): a mark is never cut.
  private func fullOrNothing(_ view: some View) -> some View {
    ViewThatFits(in: .horizontal) {
      view.fixedSize()
      Color.clear.frame(width: 0)
    }
  }

  /// "⌥ Compose" while it fits, else "⌥", else nothing. SwiftTerm shows nothing when ⌥⌘O switches a
  /// pane, so this is the only sign which mode it is in. Even "⌥" is not reserved: reserved, it pushed
  /// close 1 pt out of the narrowest cell (an exited agent in its own copy), and close must stay (A9).
  private var composeChip: some View {
    ViewThatFits(in: .horizontal) {
      chip("⌥ Compose").fixedSize()
      chip("⌥").fixedSize()
      Color.clear.frame(width: 0)
    }
    .help("Option types accented characters in this session. Press ⌥⌘O to use Option as Meta.")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Option key: Compose Characters")
    .anchorPreference(key: SessionCellHeaderComposeBoundsKey.self, value: .bounds) { $0 }
  }

  /// A header chip: the branch and the compose mode share one fill, so no new contrast pair.
  private func chip(_ text: String) -> some View {
    Text(text)
      .lineLimit(1)
      .truncationMode(.middle)
      .padding(.horizontal, 5)
      .background(Capsule().fill(ThemeRoleStyle(.chipFill)))
  }

  /// `⎇ cos/…`. A plain button-style menu lays out as its label, so it shrinks and middle-truncates
  /// in a narrow cell. (A borderless-button menu is an AppKit pop-up: it needed `.fixedSize()`, and a
  /// long branch then widened the whole cell.)
  @ViewBuilder
  private func branchChip(_ branch: String) -> some View {
    let label = chip("⎇ \(branch)")
    if hasBranchMenu {
      Menu {
        branchItems
      } label: {
        label
      }
      .menuStyle(.button)
      .buttonStyle(.plain)
      .menuIndicator(.hidden)
      .help(branchHelp)
    } else {
      label.help(branchHelp)
    }
  }
}

/// The close button's bounds, read by the layout test.
struct SessionCellHeaderCloseBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The elapsed time's bounds (0 wide when hidden), read by the layout test.
struct SessionCellHeaderElapsedBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The compose chip's bounds (nil when the pane does not compose), read by the layout test.
struct SessionCellHeaderComposeBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The label's bounds, read by the layout test (the marks give way before it is cut).
struct SessionCellHeaderLabelBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The context meter chip's bounds (0 wide when hidden, nil without a meter), read by the layout test.
struct SessionCellHeaderContextBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The first badge's bounds (0 wide when hidden, nil without a badge), read by the layout test.
struct SessionCellHeaderBadgeBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// `↻ N`'s bounds (0 wide when hidden, nil for an agent that never rotated), read by the layout test.
struct SessionCellHeaderTakeoverBoundsKey: PreferenceKey {
  static var defaultValue: Anchor<CGRect>? { nil }

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

extension SessionCellHeader where PaneMenuItems == EmptyView {
  /// A header with no pane menu: a shell's.
  public init(
    label: String, elapsed: String, status: PaneStatus, statusColor: Color, isComposing: Bool,
    branch: String?, branchHelp: String, hasBranchMenu: Bool,
    showsPaneButtons: Bool, isMaximized: Bool, relaunchHelp: String, canRelaunch: Bool = true,
    relaunchAnchorID: UUID? = nil, marks: SessionCellAgentMarks = .none,
    onRelaunch: @escaping () -> Void, onToggleMaximize: @escaping () -> Void, onClose: @escaping () -> Void,
    @ViewBuilder branchItems: () -> BranchItems
  ) {
    self.init(
      label: label, elapsed: elapsed, status: status, statusColor: statusColor, isComposing: isComposing,
      branch: branch, branchHelp: branchHelp, hasBranchMenu: hasBranchMenu, showsPaneButtons: showsPaneButtons,
      isMaximized: isMaximized, relaunchHelp: relaunchHelp, canRelaunch: canRelaunch,
      relaunchAnchorID: relaunchAnchorID, marks: marks, hasPaneMenu: false, onRelaunch: onRelaunch,
      onToggleMaximize: onToggleMaximize, onClose: onClose, branchItems: branchItems, paneMenuItems: { EmptyView() })
  }
}
