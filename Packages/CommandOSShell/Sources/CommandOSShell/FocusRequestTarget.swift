import AppKit
import SwiftUI

extension View {
  /// Typing goes to this SwiftUI text field when `focus` asks, moved there by AppKit
  /// (`FocusRequestTarget`).
  public func focusTarget(_ focus: FocusRequest) -> some View {
    background(FocusRequestTarget(focus))
  }
}

/// Puts typing in the SwiftUI text field it sits behind when its `FocusRequest` asks: AppKit's
/// `makeFirstResponder` on that field once it is in the window and laid out, as a click does. Never a
/// `@FocusState` request: one made as its field appears can land on another responder (QA pass 7
/// BUG-A, the Find bar). The field stays SwiftUI's, so its `.focused` binding still follows it. Each
/// ask is done once; an ask whose field never shows is dropped after `maximumTries` tries
/// `retryInterval` apart, so it can't take focus later by surprise.
///
/// For a short while after an ask puts typing in the field (`FocusRequest.holdSeconds`), focus that is
/// lost — the window itself holds it, as a menu closing or the field built again can leave it — goes
/// back to the field (QA pass 9 BUG-6: once, picking Custom in Settings ▸ Agents left typing on the
/// window, and the name typed was lost). Focus the user moves to another view is theirs: the hold ends.
public struct FocusRequestTarget: NSViewRepresentable {
  private let focus: FocusRequest
  /// Read while the parent's body runs, so a new ask updates this view.
  private let asks: Int

  public init(_ focus: FocusRequest) {
    self.focus = focus
    asks = focus.asks
  }

  public func makeNSView(context: Context) -> Anchor {
    Anchor()
  }

  public func updateNSView(_ anchor: Anchor, context: Context) {
    anchor.focus = focus
    anchor.takeFocusIfAsked()
  }

  /// A view with no look and no clicks of its own, the field's size, behind it.
  public final class Anchor: NSView {
    /// Tries an ask waits for its field to be in the window and laid out: half a second, so a field
    /// SwiftUI places only once a menu has closed is still found.
    static let maximumTries = 25
    /// Between two tries, and between two checks of a hold.
    static let retryInterval: TimeInterval = 0.02

    fileprivate weak var focus: FocusRequest?
    private var tries = 0
    private var isRetryQueued = false
    private var isHoldCheckQueued = false

    public override func hitTest(_ point: NSPoint) -> NSView? {
      nil
    }

    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      takeFocusIfAsked()
    }

    /// An ask waiting puts typing in the field; one done may still hold it there. A field built again
    /// gets a new anchor, which takes the hold over.
    fileprivate func takeFocusIfAsked() {
      guard let focus else { return }
      guard focus.isAsked else {
        tries = 0
        return keepHolding()
      }
      guard let window, let field = textField(in: window) else { return retryLater() }
      tries = 0
      guard focus.take() else { return }
      focus.holdsUntil = Self.now + focus.holdSeconds
      put(field, in: window)
      focus.takenText = field.currentEditor()?.string ?? field.stringValue
      keepHolding()
    }

    private func put(_ field: NSTextField, in window: NSWindow) {
      if let editor = field.currentEditor(), window.firstResponder === editor { return }
      window.makeFirstResponder(field)
    }

    /// Typing back in the field after it was lost. Taking focus selects all its text. That is right
    /// while nothing is typed yet — focus lost as the menu closed, or the row built again — as the first
    /// take left it, so typing still replaces the saved name (round-2 review MED-1). Once something is
    /// typed, the caret goes after it, or the next key would replace it (review LOW-5).
    private func putBack(_ field: NSTextField, in window: NSWindow) {
      guard window.makeFirstResponder(field), let editor = field.currentEditor() else { return }
      guard editor.string != focus?.takenText else { return }
      editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
    }

    /// While the hold lasts, checks it again after `retryInterval`.
    private func keepHolding() {
      guard let focus, Self.now < focus.holdsUntil, !isHoldCheckQueued else { return }
      isHoldCheckQueued = true
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryInterval) { [weak self] in
        self?.isHoldCheckQueued = false
        self?.checkHold()
      }
    }

    /// Lost focus goes back to the field; focus on another shown view ends the hold.
    private func checkHold() {
      guard let focus, Self.now < focus.holdsUntil, let window, let field = textField(in: window) else { return }
      let held = window.firstResponder
      if KeyboardFocusReturn.isLost(held, in: window) {
        putBack(field, in: window)
      } else if held !== field, KeyboardFocusReturn.field(editedBy: held) !== field {
        focus.holdsUntil = 0
        return
      }
      keepHolding()
    }

    /// SwiftUI may build and place the field after this view: try again shortly.
    private func retryLater() {
      guard !isRetryQueued else { return }
      tries += 1
      guard tries <= Self.maximumTries else {
        tries = 0
        _ = focus?.take()
        return
      }
      isRetryQueued = true
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryInterval) { [weak self] in
        self?.isRetryQueued = false
        self?.takeFocusIfAsked()
      }
    }

    private static var now: TimeInterval {
      ProcessInfo.processInfo.systemUptime
    }

    /// The editable text field this view is behind: of the window's shown text fields, the one its
    /// frame overlaps most. nil until both have a frame.
    private func textField(in window: NSWindow) -> NSTextField? {
      guard let content = window.contentView else { return nil }
      let mine = convert(bounds, to: nil)
      guard mine.width > 0, mine.height > 0 else { return nil }
      var best: (field: NSTextField, area: CGFloat)?
      var queue = [content]
      while let view = queue.popLast() {
        queue.append(contentsOf: view.subviews)
        guard let field = view as? NSTextField, field.isEditable, !field.isHiddenOrHasHiddenAncestor else { continue }
        let overlap = field.convert(field.bounds, to: nil).intersection(mine)
        guard !overlap.isNull else { continue }
        let area = overlap.width * overlap.height
        if area > 0, area > best?.area ?? 0 { best = (field, area) }
      }
      return best?.field
    }
  }
}
