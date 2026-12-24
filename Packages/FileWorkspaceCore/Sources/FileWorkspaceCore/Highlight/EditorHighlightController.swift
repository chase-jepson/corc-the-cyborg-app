import AppKit
import ThemeCore

/// The scheduling seam `EditorHighlightController` highlights through: `HighlightScheduler` in the
/// app; in tests, a fake that delivers each result exactly when the test says.
public protocol HighlightScheduling: Sendable {
  func scheduleHighlight(
    of text: String, language: SyntaxLanguage, style: EditorStyle,
    onResult: @escaping @MainActor @Sendable (NSAttributedString) -> Void) async
}

extension HighlightScheduler: HighlightScheduling {}

/// Owns the editor's current `EditorStyle` and drops any highlight result computed for a style the
/// editor has since left. `HighlightScheduler` cancels a superseded request, but a result that already
/// passed its cancellation checks is on its way to the main actor, and cancellation cannot stop it.
/// Without this guard, a light-theme result could land after the switch to dark and paint dark text on
/// the dark background. It is the style twin of `ExternalStyling`'s text-mismatch guard.
@MainActor
public final class EditorHighlightController {
  public private(set) var style: EditorStyle
  private let scheduler: any HighlightScheduling

  public init(scheduler: any HighlightScheduling, style: EditorStyle) {
    self.scheduler = scheduler
    self.style = style
  }

  public convenience init(
    highlighter: any SyntaxHighlighting, style: EditorStyle,
    debounceInterval: Duration = .milliseconds(200)
  ) {
    self.init(
      scheduler: HighlightScheduler(highlighter: highlighter, debounceInterval: debounceInterval),
      style: style)
  }

  /// Moves to `appearance`. Returns whether the style changed, so the caller re-shows and
  /// re-highlights what is on screen; results still in flight for the old style will be dropped.
  @discardableResult
  public func setAppearance(_ appearance: EditorAppearance) -> Bool {
    guard style.appearance != appearance else { return false }
    style = style.with(appearance: appearance)
    return true
  }

  /// Moves to a resolved theme's editor look (appearance and colors). Returns whether the style
  /// changed; results still in flight for the old style will be dropped.
  @discardableResult
  public func setLook(_ look: EditorLook) -> Bool {
    let next = style.with(look: look)
    guard next != style else { return false }
    style = next
    return true
  }

  /// Moves to the editor font size (Settings ▸ Editor). Returns whether the style changed; results
  /// still in flight for the old size will be dropped.
  @discardableResult
  public func setFontSize(_ size: CGFloat) -> Bool {
    guard style.fontSize != size else { return false }
    style = style.with(fontSize: size)
    return true
  }

  /// Moves to the editor font family (Settings ▸ Editor ▸ Font); nil is the system monospaced font.
  /// Returns whether the style changed; results still in flight for the old font will be dropped.
  @discardableResult
  public func setFontFamily(_ family: String?) -> Bool {
    guard style.fontFamily != family else { return false }
    style = style.with(fontFamily: family)
    return true
  }

  /// Moves to the tab width (Settings ▸ Editor ▸ Tab size). Returns whether the style changed.
  @discardableResult
  public func setTabSize(_ size: Int) -> Bool {
    guard style.tabSize != max(1, size) else { return false }
    style = style.with(tabSize: size)
    return true
  }

  /// Plain text in the current style: the editor font in the style's text color.
  public func plainText(_ text: String) -> NSAttributedString {
    PlainTextStyler.attributedString(for: text, style: style)
  }

  /// Highlights `text` for the current style. `onResult` runs only if the style is unchanged when the
  /// result reaches the main actor.
  public func highlight(
    _ text: String, language: SyntaxLanguage,
    onResult: @escaping @MainActor @Sendable (NSAttributedString) -> Void
  ) {
    let requested = style
    let scheduler = scheduler
    Task { [weak self] in
      await scheduler.scheduleHighlight(of: text, language: language, style: requested) {
        [weak self] styled in
        guard let self, self.style == requested else { return }
        onResult(styled)
      }
    }
  }
}
