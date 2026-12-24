import AppKit
import Observation
import SwiftUI

/// Asks a `FocusRequestField` for keyboard focus. ⌘F asks the Find bar's field, whether the bar is
/// opening or open already. Each ask is done once: a field built again later (the bar shown again after
/// a tab or project switch) does not take focus for an ask that is done.
@MainActor
@Observable
public final class FocusRequest {
  /// Moves on every ask, so the field's view updates.
  public private(set) var asks = 0
  /// The field showing for this request, while one is.
  @ObservationIgnored public private(set) weak var field: NSView?
  /// The bar the field sits in (`FindBar`), while it shows: `KeyboardFocusReturn`'s `.barClosing` hands
  /// on focus that is in it before it goes.
  @ObservationIgnored public private(set) weak var bar: NSView?
  @ObservationIgnored private var done = 0
  /// Until when (system uptime) the field a `FocusRequestTarget` ask put typing in keeps it: focus lost
  /// meanwhile goes back to it. Kept here, not in the target, so a field built again keeps the hold.
  @ObservationIgnored var holdsUntil: TimeInterval = 0
  /// How long that hold lasts: long enough for a closing menu and the field's first layouts.
  @ObservationIgnored var holdSeconds: TimeInterval = 0.5
  /// The field's text when the ask put typing there, all of it selected: a re-take while it is still
  /// that text selects it again, so typing still replaces the saved name.
  @ObservationIgnored var takenText: String?

  public init() {}

  /// Typing goes to the field: at once if it is in a window, else as soon as it is.
  public func ask() {
    asks &+= 1
  }

  /// An ask is waiting: not taken yet.
  var isAsked: Bool { done != asks }

  /// True once per ask.
  func take() -> Bool {
    guard done != asks else { return false }
    done = asks
    return true
  }

  fileprivate func attach(_ field: NSView) {
    self.field = field
  }

  func attachBar(_ bar: NSView) {
    self.bar = bar
  }
}

/// A one-line text field (the Find bar's) that takes keyboard focus from AppKit when its
/// `FocusRequest` asks — never through SwiftUI's `@FocusState` (QA pass 7 BUG-A: with Full Keyboard
/// Access on, typing went to a button after ⌘F, not to the Find bar's `@FocusState` field, and the
/// search text was lost). Already typing in it, an ask selects the query instead of restarting the
/// edit, as ⌘F does in a Mac app's find bar. Return calls `onSubmit`; Esc calls `onCancel`.
public struct FocusRequestField: NSViewRepresentable {
  private let placeholder: String
  @Binding private var text: String
  private let focus: FocusRequest
  /// Read while the parent's body runs, so a new ask updates this view.
  private let asks: Int
  /// The typed text's color; nil is the system's. A SwiftUI `TextField` takes the content's foreground
  /// style, so a named theme passes its text color here.
  private let textColor: NSColor?
  /// The insertion point's color; nil is the system's. A SwiftUI `TextField` draws it in the tint, so a
  /// named theme passes its control tint here.
  private let caretColor: NSColor?
  private let onSubmit: () -> Void
  private let onCancel: () -> Void

  public init(
    _ placeholder: String, text: Binding<String>, focus: FocusRequest, textColor: NSColor? = nil,
    caretColor: NSColor? = nil, onSubmit: @escaping () -> Void = {}, onCancel: @escaping () -> Void = {}
  ) {
    self.placeholder = placeholder
    _text = text
    self.focus = focus
    asks = focus.asks
    self.textColor = textColor
    self.caretColor = caretColor
    self.onSubmit = onSubmit
    self.onCancel = onCancel
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }

  public func makeNSView(context: Context) -> Field {
    let field = Field()
    field.placeholderString = placeholder
    field.setAccessibilityLabel(placeholder)
    field.isBezeled = true
    field.bezelStyle = .roundedBezel
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.stringValue = text
    field.delegate = context.coordinator
    return field
  }

  public func updateNSView(_ field: Field, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text {
      field.stringValue = text
    }
    let color = textColor ?? .controlTextColor
    if field.textColor != color {
      field.textColor = color
    }
    field.caretColor = caretColor
    field.focus = focus
    focus.attach(field)
    field.takeFocusIfAsked()
  }

  /// The proposed width (the caller caps it), at the field's own height.
  public func sizeThatFits(_ proposal: ProposedViewSize, nsView field: Field, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? field.fittingSize.width, height: field.fittingSize.height)
  }

  /// Reports typing, Return and Esc.
  @MainActor
  public final class Coordinator: NSObject, NSTextFieldDelegate {
    fileprivate var parent: FocusRequestField

    fileprivate init(_ parent: FocusRequestField) {
      self.parent = parent
    }

    public func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
      switch selector {
      case #selector(NSResponder.insertNewline(_:)):
        parent.onSubmit()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        parent.onCancel()
        return true
      default:
        return false
      }
    }
  }

  /// The AppKit field. It takes focus for an ask once it is in a window — straight from wherever focus
  /// is, the way a click does.
  public final class Field: NSTextField {
    fileprivate weak var focus: FocusRequest?
    /// Put on the window's shared field editor while this field is being typed in.
    fileprivate var caretColor: NSColor? {
      didSet { if caretColor != oldValue { paintCaret() } }
    }
    /// The shared field editor's own caret color, given back when the edit ends.
    private var editorCaretColor: NSColor?

    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      takeFocusIfAsked()
    }

    public override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      paintCaret()
      return true
    }

    public override func textDidEndEditing(_ notification: Notification) {
      if let editor = notification.object as? NSTextView, let editorCaretColor {
        editor.insertionPointColor = editorCaretColor
      }
      editorCaretColor = nil
      super.textDidEndEditing(notification)
    }

    private func paintCaret() {
      guard let editor = currentEditor() as? NSTextView else { return }
      if editorCaretColor == nil {
        editorCaretColor = editor.insertionPointColor
      }
      editor.insertionPointColor = caretColor ?? editorCaretColor ?? editor.insertionPointColor
    }

    fileprivate func takeFocusIfAsked() {
      guard let window, let focus, focus.take() else { return }
      if let editor = currentEditor(), window.firstResponder === editor {
        // Typing in it already: select the query, so the next key replaces it.
        editor.selectAll(nil)
      } else {
        // Selects the query, as a field taking focus does.
        window.makeFirstResponder(self)
      }
    }
  }
}
