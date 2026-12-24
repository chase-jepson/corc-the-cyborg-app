import CommandOSShell
import CorcAsksCore
import CorcAvatarHost
import SwiftUI

/// Corc's bubble: the asks (`CorcBubbleModel`'s stack) while one shows, then U3's question field while the question
/// part is open. With neither it draws nothing: zero size, Corc alone. Its width is the asks' size
/// (`CorcAskSize.bubbleWidth`: small for ✓ and ✗, large for three or more choices); its height follows its content.
struct CorcBubbleView: View {
  let bubble: CorcBubbleService
  let asks: CorcAsksService
  let questions: any CorcQuestionAnswering
  @Environment(\.controlActiveState) private var controlActiveState
  /// The room the display leaves the bubble (nil: none). The bubble wraps to this width and scrolls its asks past this
  /// height, so what it draws always fits its host and the question field stays in view.
  @Environment(\.corcBubbleCap) private var cap
  @State private var questionNeed: CGFloat?

  var body: some View {
    content(asks.layout())
      // The panel stopped being key (Chase clicked back into a pane): an idle question part closes.
      .onChange(of: controlActiveState) { old, new in
        if old == .key, new != .key { bubble.questionPart(.resignedKey) }
      }
  }

  @ViewBuilder
  private func content(_ layout: CorcBubbleLayout) -> some View {
    if layout.isEmpty {
      Color.clear.frame(width: 0, height: 0)
    } else {
      let baseCap = layout.showsQuestion ? Self.stackCapWithQuestion : Self.stackCap
      let width = min(CGFloat(layout.size.bubbleWidth), cap?.width ?? .infinity)
      // A cap that does not bind on the height is infinite there: no height budget.
      let split = CorcBubbleBudget.split(
        capHeight: cap.flatMap { $0.height.isFinite ? $0.height : nil }, showsAsks: layout.showsAsks,
        showsQuestion: layout.showsQuestion,
        noteLines: CorcBubbleBudget.noteLines(for: layout.note, width: width - CorcBubbleBudget.padding),
        questionNeed: questionNeed)
      VStack(alignment: .leading, spacing: CorcBubbleBudget.partSpacing) {
        if layout.showsAsks {
          CorcAskStackView(
            layout: layout, scrollCap: min(baseCap, split.asks),
            onClick: asks.bubbleClicked, onToggle: asks.stackToggled)
        }
        if layout.showsQuestion {
          questions.questionView()
            .environment(\.corcQuestionRoom, split.question)
            .environment(\.corcQuestionEscape, { bubble.questionPart(.escape) })
            .onExitCommand {
              guard CorcPanelWindow.acceptsQuestionExitCommand(for: NSApp.currentEvent) else { return }
              bubble.questionPart(.escape)
            }
        }
      }
      .padding(CorcBubbleBudget.edge)
      // Every control stays reachable at any room: the bubble is as tall as its content up to its room, then scrolls.
      // One view tree whatever the room, so typed text, focus and an expanded stack keep their state.
      .corcBubbleScrollFallback(resetOn: AnyHashable(layout.asks.first?.id), trailingPadding: CorcBubbleBudget.edge)
      .frame(width: width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator))
      // U3's answer grows or goes with no change in the model: the panel measures again.
      .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in asks.contentGeometryChanged() }
      .onPreferenceChange(CorcQuestionNeedKey.self) { questionNeed = $0 }
    }
  }
}

/// The question view reports its natural height after layout, so a short answer leaves more room for asks.
struct CorcQuestionNeedKey: PreferenceKey {
  static let defaultValue: CGFloat? = nil

  static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
    value = nextValue() ?? value
  }
}

extension CorcBubbleView {
  /// The expanded stack scrolls past this height, so the usual bubble stays inside U1's large size (360 × 420 pt,
  /// `CorcPanelLayout.BubbleSize.large`) with its padding, a note and the footer (review-u2 SHOULD-2). A bubble that
  /// is still taller (long notes, many topics) or has less room scrolls as a whole (`corcBubbleScrollFallback`).
  static let stackCap: CGFloat = 300
  /// The same with the question part open below the stack.
  static let stackCapWithQuestion: CGFloat = 150
}

/// The asks part: a note, the top ask (or the stack, scrolling past `scrollCap`), then "N more" and "Show less" OUTSIDE
/// the scroll area, so "Show less" stays in reach.
private struct CorcAskStackView: View {
  let layout: CorcBubbleLayout
  let scrollCap: CGFloat
  let onClick: @MainActor (CorcAskID, CorcAskRoute) -> Void
  let onToggle: @MainActor (Bool) -> Void
  @State private var innerFrame = CGRect.zero

  var body: some View {
    VStack(alignment: .leading, spacing: CorcBubbleBudget.asksSpacing) {
      if let note = layout.note {
        Text(verbatim: note)
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      // The expanded asks move behind a clipped viewport. Their SwiftUI buttons stay in the bubble host's hit path.
      // The note and footer stay outside; the outer fallback carries a collapsed ask.
      if layout.canCollapse {
        asks(in: innerFrame)
          .corcAskViewport(bound: scrollCap, resetOn: AnyHashable(layout.asks.first?.id))
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CorcBubbleScroll.space)) } action: {
            innerFrame = $0
          }
      } else {
        asks()
      }
      footer
    }
    .onChange(of: layout.canCollapse) { _, expanded in
      if !expanded { innerFrame = .zero }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text(verbatim: CorcBubbleWords.asksLabel.filled()))
  }

  private func asks(in viewport: CGRect? = nil) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(layout.asks.enumerated()), id: \.element.id) { index, ask in
        if index > 0 { Divider() }
        CorcAskView(ask: ask, onClick: onClick, innerViewport: viewport,
                    orderKey: AnyHashable(layout.asks.map(\.id)))
      }
    }
  }

  @ViewBuilder private var footer: some View {
    if layout.canExpand || layout.canCollapse || layout.moreText != nil {
      HStack {
        if let more = layout.moreText {
          if layout.canExpand {
            Button(more) { onToggle(true) }
              .buttonStyle(CorcLinkButtonStyle())
              .corcRevealOnKeyboardFocus()
              .accessibilityLabel(Text(verbatim: layout.moreAccessibilityLabel ?? more))
          } else {
            Text(verbatim: more).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
        if layout.canCollapse {
          Button(CorcBubbleWords.less.filled()) { onToggle(false) }.buttonStyle(CorcLinkButtonStyle())
            .corcRevealOnKeyboardFocus()
        }
      }
      .font(.callout)
      .frame(minHeight: CorcBubbleBudget.footerHeight)
    }
  }
}

private struct CorcAskButtonFocusID: Hashable {
  let ask: CorcAskID
  let slot: Int
}

/// One ask: Corc's words, then ✓ and ✗ with their verbs, then the banner's other choices. Later is always in its
/// context menu when ✗ is a real answer (Not now, Do nothing, Cancel rotation), so an ask can wait without being
/// answered.
private struct CorcAskView: View {
  let ask: CorcAsk
  let onClick: @MainActor (CorcAskID, CorcAskRoute) -> Void
  let innerViewport: CGRect?
  let orderKey: AnyHashable

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: ask.words).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        if let yes = ask.yes {
          button(yes, mark: "✓ ").buttonStyle(.borderedProminent)
            .corcRevealOnKeyboardFocus(in: innerViewport, revealOn: orderKey)
            .id(CorcAskButtonFocusID(ask: ask.id, slot: 0))
        }
        if let no = ask.no {
          button(no, mark: "✗ ").buttonStyle(.bordered)
            .corcRevealOnKeyboardFocus(in: innerViewport, revealOn: orderKey)
            .id(CorcAskButtonFocusID(ask: ask.id, slot: 1))
        }
      }
      ForEach(Array(ask.buttons.filter { $0.role == .other }.enumerated()), id: \.offset) { index, other in
        button(other, mark: "").buttonStyle(CorcLinkButtonStyle())
          .corcRevealOnKeyboardFocus(in: innerViewport, revealOn: orderKey)
          .id(CorcAskButtonFocusID(ask: ask.id, slot: index + 2))
      }
    }
    .contextMenu {
      if !ask.buttons.contains(where: { $0.route == .later || $0.route == .dismiss }) {
        Button(CorcAskWords.Label.later.rawValue) { onClick(ask.id, .later) }
      }
    }
  }

  /// The title shows ✓ or ✗; VoiceOver hears the verb alone (plan §4.7).
  private func button(_ button: CorcAskButton, mark: String) -> some View {
    Button(mark + button.label) { onClick(ask.id, button.route) }
      .controlSize(.small)
      .accessibilityLabel(Text(verbatim: button.label))
  }

}
