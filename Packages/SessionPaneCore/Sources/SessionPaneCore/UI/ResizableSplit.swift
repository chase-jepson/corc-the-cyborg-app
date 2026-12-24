import AppKit
import CommandOSShell
import SwiftUI
import ThemeCoreSwiftUI

/// A two-pane split with a draggable divider, laid out by `PaneSplit`: each pane gets exactly its
/// share of the space, never more, so a pane's content cannot spill under its neighbor. (SwiftUI's
/// `HSplitView`/`VSplitView` let a pane's hosted content outgrow the pane — the Sessions grid slid
/// under the Git panel.) The divider looks and behaves like a thin native split-view divider.
///
/// It lives here rather than in the app so the fold is tested (`ResizableSplitCollapseTests`): folding
/// and unfolding must never rebuild either pane (the sessions grid, the editor and its unsaved edits).
public struct ResizableSplit<Leading: View, Trailing: View>: View {
  let axis: Axis
  let split: PaneSplit
  /// Where the divider sits, as a fraction of the space the panes share.
  @Binding var fraction: Double
  /// What VoiceOver calls the divider — name the two panes it separates.
  let accessibilityLabel: String
  /// The trailing pane is folded away: the leading pane takes the whole space. The trailing pane stays
  /// in the view tree (hidden), so folding and unfolding never rebuilds either pane.
  let isTrailingCollapsed: Bool
  let leading: () -> Leading
  let trailing: () -> Trailing

  public init(
    axis: Axis, split: PaneSplit, fraction: Binding<Double>, accessibilityLabel: String,
    isTrailingCollapsed: Bool = false,
    @ViewBuilder leading: @escaping () -> Leading, @ViewBuilder trailing: @escaping () -> Trailing
  ) {
    self.axis = axis
    self.split = split
    _fraction = fraction
    self.accessibilityLabel = accessibilityLabel
    self.isTrailingCollapsed = isTrailingCollapsed
    self.leading = leading
    self.trailing = trailing
  }

  /// The fraction when the current drag began.
  @State private var dragStart: Double?

  /// How far either side of the 1 pt divider still grabs it.
  private static var grabInset: CGFloat { 3 }

  public var body: some View {
    GeometryReader { proxy in
      let total = axis == .horizontal ? proxy.size.width : proxy.size.height
      let leadingLength =
        isTrailingCollapsed ? total : split.leadingLength(total: total, fraction: CGFloat(fraction))
      let trailingLength = isTrailingCollapsed ? 0 : split.trailingLength(total: total, fraction: CGFloat(fraction))
      stack {
        leading()
          .frame(
            width: axis == .horizontal ? leadingLength : proxy.size.width,
            height: axis == .vertical ? leadingLength : proxy.size.height)
        divider(total: total)
          .frame(
            width: axis == .horizontal && isTrailingCollapsed ? 0 : nil,
            height: axis == .vertical && isTrailingCollapsed ? 0 : nil)
          .opacity(isTrailingCollapsed ? 0 : 1)
          .allowsHitTesting(!isTrailingCollapsed)
          .accessibilityHidden(isTrailingCollapsed)
        trailing()
          .frame(
            width: axis == .horizontal ? trailingLength : proxy.size.width,
            height: axis == .vertical ? trailingLength : proxy.size.height)
          .opacity(isTrailingCollapsed ? 0 : 1)
          .allowsHitTesting(!isTrailingCollapsed)
          .accessibilityHidden(isTrailingCollapsed)
      }
    }
  }

  @ViewBuilder
  private func stack<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    if axis == .horizontal {
      HStack(spacing: 0, content: content)
    } else {
      VStack(spacing: 0, content: content)
    }
  }

  private func divider(total: CGFloat) -> some View {
    Rectangle()
      .fill(ThemeRoleStyle(.separator))
      .frame(
        width: axis == .horizontal ? split.dividerThickness : nil,
        height: axis == .vertical ? split.dividerThickness : nil)
      .overlay {
        // A wider, invisible grab area centred on the line.
        Color.clear
          .frame(
            width: axis == .horizontal ? split.dividerThickness + 2 * Self.grabInset : nil,
            height: axis == .vertical ? split.dividerThickness + 2 * Self.grabInset : nil)
          .contentShape(Rectangle())
          .modifier(ResizeCursor(axis: axis))
          .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
              .onChanged { value in
                let start = dragStart ?? fraction
                dragStart = start
                let delta = axis == .horizontal ? value.translation.width : value.translation.height
                let startLength = split.leadingLength(total: total, fraction: CGFloat(start))
                fraction = Double(split.fraction(forLeadingLength: startLength + delta, total: total))
              }
              .onEnded { _ in dragStart = nil })
      }
      // VoiceOver: a named slider (role, value, increment/decrement) over the divider's position.
      .accessibilityRepresentation {
        Slider(value: accessibleFraction(total: total), in: 0...1, step: Self.accessibilityStep) {
          Text(accessibilityLabel)
        }
      }
      .accessibilityLabel(accessibilityLabel)
      .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
      .zIndex(1)
  }

  /// How far one VoiceOver increment moves the divider, as a share of the space.
  private static var accessibilityStep: Double { 0.05 }

  /// The divider's actual position (after the minimums) as a share of the space; setting it moves the
  /// divider as a drag would, so both minimums still hold.
  private func accessibleFraction(total: CGFloat) -> Binding<Double> {
    let space = max(total - split.dividerThickness, 1)
    return Binding(
      get: { Double(split.leadingLength(total: total, fraction: CGFloat(fraction)) / space) },
      set: { fraction = Double(split.fraction(forLeadingLength: CGFloat($0) * space, total: total)) })
  }
}

/// The resize pointer over a divider. macOS 15+ uses the system pointer style; macOS 14 pushes the
/// cursor, and pops only what it pushed (hover-out and disappearing both balance it).
private struct ResizeCursor: ViewModifier {
  let axis: Axis
  @State private var isPushed = false

  func body(content: Content) -> some View {
    if #available(macOS 15, *) {
      content.pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
    } else {
      content
        .onHover { isInside in
          if isInside, !isPushed {
            (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            isPushed = true
          } else if !isInside, isPushed {
            NSCursor.pop()
            isPushed = false
          }
        }
        .onDisappear {
          if isPushed {
            NSCursor.pop()
            isPushed = false
          }
        }
    }
  }
}
