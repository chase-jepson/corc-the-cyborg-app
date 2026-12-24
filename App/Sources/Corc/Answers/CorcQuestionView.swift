import CorcAnswerCore
import CorcAvatarHost
import HelpCore
import AppKit
import SwiftUI

/// The question part owns its close route; the native editor forwards Escape to that same route.
private struct CorcQuestionEscapeKey: EnvironmentKey {
  static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
  var corcQuestionEscape: @MainActor @Sendable () -> Void {
    get { self[CorcQuestionEscapeKey.self] }
    set { self[CorcQuestionEscapeKey.self] = newValue }
  }
}

private struct CorcNativeQuestionInput: NSViewRepresentable {
  @Binding var draft: String
  let onFocus: (Bool) -> Void
  let onChange: () -> Void
  let onCompositionChange: (Bool) -> Void
  let onSubmit: () -> Bool
  let onEscape: () -> Void

  func makeNSView(context: Context) -> CorcQuestionInput {
    let field = CorcQuestionInput(frame: .zero)
    configure(field)
    field.stringValue = draft
    return field
  }

  func updateNSView(_ field: CorcQuestionInput, context: Context) {
    configure(field)
    field.synchronize(draft: draft)
  }

  private func configure(_ field: CorcQuestionInput) {
    field.onFocus = onFocus
    field.onChange = { text in
      if draft != text { draft = text; onChange() }
    }
    field.onCompositionChange = onCompositionChange
    field.onSubmit = { text in
      if draft != text { draft = text; onChange() }
      return onSubmit()
    }
    field.onEscape = onEscape
  }
}

/// The question field and the answer under it, embedded by U2's bubble. Plain text only: an answer is never
/// parsed as Markdown or a link, and the only buttons are Help topics from the catalog.
struct CorcQuestionView: View {
  /// The prompt of the field, and its VoiceOver label.
  static let fieldPrompt = CorcQuestionInput.prompt
  /// Shown while a question waits for its answer.
  static let waitingWords = "Thinking…"

  @Bindable var flow: CorcQuestionFlow
  /// A Help topic id to its title: nil for an id the bundled Help does not hold (no button).
  let title: (String) -> String?
  let openHelp: (String) -> Void
  @State private var isFieldFocused = false
  /// Where the bubble's parts are scrolled to (nil outside the bubble). A field that takes focus, or text typed in
  /// it, is brought into view when the bubble overflows its room.
  @Environment(\.corcBubbleScroll) private var scroll
  /// The field's frame in the scrolled parts' own coordinates.
  @State private var fieldFrame = CGRect.zero
  @Environment(\.corcQuestionEscape) private var escape
  /// The room the bubble leaves the question part (`CorcBubbleBudget`): the answer scrolls inside what is left of it.
  @Environment(\.corcQuestionRoom) private var questionRoom
  @State private var waitingHeight: CGFloat?
  @State private var measuredLines: [String]?
  @State private var measuredAnswerHeight: CGFloat = 0
  @State private var measuredTopicIDs: [String]?
  @State private var measuredTopicsHeight: CGFloat = 0

  private var neededHeight: CGFloat? {
    switch flow.phase {
    case .idle:
      return CorcBubbleBudget.fieldHeight
    case .waiting:
      return waitingHeight.map { CorcBubbleBudget.fieldHeight + CorcBubbleBudget.questionSpacing + $0 }
    case .shown(let shown):
      guard measuredLines == shown.lines else { return nil }
      let topics = shown.topicIDs.filter { title($0) != nil }.count
      if topics > 0 && measuredTopicIDs != shown.topicIDs { return nil }
      let topicHeight = topics > 0 ? CorcBubbleBudget.answerSpacing + measuredTopicsHeight : 0
      return CorcBubbleBudget.fieldHeight + CorcBubbleBudget.questionSpacing
        + min(measuredAnswerHeight, CorcBubbleBudget.answerMaximum) + topicHeight
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: CorcBubbleBudget.questionSpacing) {
      CorcNativeQuestionInput(
        draft: $flow.draft,
        onFocus: { isFieldFocused = $0; flow.fieldFocusChanged($0) },
        onChange: { flow.draftChanged(); scroll?.revealFocused() },
        onCompositionChange: { flow.compositionChanged($0) },
        onSubmit: { flow.submit() },
        onEscape: { escape() })
        .frame(minHeight: CorcBubbleBudget.fieldHeight)
        // A view that leaves the screen sends no focus change.
        .onDisappear { flow.fieldFocusChanged(false) }
        .onDisappear { scroll?.setFocus(nil) }
        .onChange(of: isFieldFocused) { _, isFocused in scroll?.setFocus(isFocused ? fieldFrame : nil) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CorcBubbleScroll.space)) } action: {
          fieldFrame = $0
          if isFieldFocused { scroll?.setFocus($0) }
        }
        .accessibilityLabel(Self.fieldPrompt)
      answer
    }
    .preference(key: CorcQuestionNeedKey.self, value: neededHeight)
  }

  @ViewBuilder private var answer: some View {
    switch flow.phase {
    case .idle:
      EmptyView()
    case .waiting:
      HStack(spacing: 6) {
        ProgressView().controlSize(.small)
        Text(verbatim: Self.waitingWords).foregroundStyle(.secondary)
      }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { waitingHeight = $0 }
    case .shown(let shown):
      shownAnswer(shown)
    }
  }

  private func shownAnswer(_ shown: CorcShownAnswer) -> some View {
    let topics = shown.topicIDs.compactMap { id in title(id).map { (id, $0) } }
    let answerCap = CorcBubbleBudget.answerHeight(room: questionRoom, topics: topics.count)
    return VStack(alignment: .leading, spacing: CorcBubbleBudget.answerSpacing) {
      CorcSelectableAnswer(lines: shown.lines, cap: answerCap) { lines, height in
        // Native layout reports the whole document; the view itself reports a capped viewport.
        if case .shown(let current) = flow.phase, current.lines == lines {
          measuredLines = lines
          measuredAnswerHeight = height
        }
      }
      .frame(maxHeight: CorcBubbleBudget.answerHeight(room: questionRoom, topics: topics.count))
      .fixedSize(horizontal: false, vertical: true)
      if !topics.isEmpty {
        VStack(alignment: .leading, spacing: CorcBubbleBudget.answerSpacing) {
          ForEach(topics, id: \.0) { id, name in
            Button(name) { openHelp(id) }
              .buttonStyle(CorcLinkButtonStyle())
              .corcRevealOnKeyboardFocus()
              .corcFocusedLinkKeys(activate: { openHelp(id) }, escape: escape)
              .frame(minHeight: CorcBubbleBudget.topicRowHeight)
              .accessibilityLabel(Text(verbatim: "Open Help: \(name)"))
          }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
          measuredTopicIDs = shown.topicIDs
          measuredTopicsHeight = $0
        }
        .id(shown.topicIDs)
      }
    }
  }
}
