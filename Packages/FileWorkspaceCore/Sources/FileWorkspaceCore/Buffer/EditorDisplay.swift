import AppKit
import Observation
import ThemeCore

/// What the editor view shows for the active buffer, and the three rules that keep the screen and the
/// buffer agreeing. It is the only writer of the displayed text; `FileWorkspaceViewModel` owns one.
///
/// 1. The displayed text is always the active buffer's current text — a plain seed at once, then its
///    highlight. A highlight computed for an older revision of the buffer (it changed while the
///    highlight ran: a keystroke, a reload, a newer version from disk) is dropped. Otherwise a late
///    result for v1 could be adopted as the screen's text after the buffer moved to v2, and the next
///    keystroke would write v1 back over v2.
/// 2. `contentGeneration` moves when the buffer's text was replaced from outside the editor
///    (`EditorScreenTracker`); the editor view then adopts the displayed text wholesale. The displayed
///    text is refreshed in the same step, so the view can never adopt the text that was replaced —
///    whether or not the caller remembers to refresh.
/// 3. A report from an editor still showing an older generation is refused. It was typed into text
///    the buffer no longer holds, and applying it would write that stale text back.
@MainActor
@Observable
public final class EditorDisplay {
  /// The active buffer's text, styled for display; nil when no tab is active.
  public private(set) var attributedText: NSAttributedString?
  private var screen = EditorScreenTracker()
  @ObservationIgnored private var active: EditorBuffer?
  @ObservationIgnored private let highlights: EditorHighlightController

  public init(highlights: EditorHighlightController) {
    self.highlights = highlights
  }

  public var contentGeneration: Int { screen.generation }

  /// The text the editor must hold for `contentGeneration` — its check on what it adopts.
  public var expectedScreenText: String? { screen.expectedText }

  /// Call after every change to the open tabs.
  public func tabsChanged(_ tabs: EditorTabs) {
    active = tabs.active
    let generation = screen.generation
    screen.sync(activeURL: active?.url, activeText: active.map(Self.text(of:)))
    if screen.generation != generation { refresh() }
  }

  /// The editor bound to `url`, showing content generation `generation`, reports that it holds `text`.
  /// Returns whether the model may apply it (rule 3). Only the active file's editor says what the
  /// screen holds: a report from any other (a closed tab's view committing a composition as it goes)
  /// may still reach its own buffer, but must not become the tracker's record of the screen — the
  /// active file's next replacement would then go unnoticed.
  public func acceptsReport(_ text: String, from url: URL, generation: Int) -> Bool {
    guard generation == screen.generation else { return false }
    if url == active?.url { screen.screenReported(text, for: url) }
    return true
  }

  /// Shows the active buffer again: plain at once, then highlighted.
  public func refresh() {
    guard let active else {
      attributedText = nil
      return
    }
    attributedText = highlights.plainText(Self.text(of: active))
    highlight()
  }

  /// Highlights the active buffer's current text. The result lands only if the buffer is still at
  /// the same revision (rule 1).
  public func highlight() {
    guard let active else { return }
    let url = active.url
    let revision = active.snapshot.revision
    highlights.highlight(Self.text(of: active), language: LanguageForFile.syntax(for: url)) {
      [weak self] styled in
      guard let self, let current = self.active, current.url == url,
        current.snapshot.revision == revision
      else { return }
      self.attributedText = styled
    }
  }

  /// Follows the effective appearance; on a change, shows the active buffer again in the new theme.
  public func setAppearance(_ appearance: EditorAppearance) {
    guard highlights.setAppearance(appearance), active != nil else { return }
    refresh()
  }

  /// Follows the app theme's editor look; on a change, shows the active buffer again in it.
  public func setLook(_ look: EditorLook) {
    guard highlights.setLook(look), active != nil else { return }
    refresh()
  }

  /// Follows the editor font size; on a change, shows the active buffer again at it. Only the display
  /// is replaced: the buffer, with its unsaved edits, is not touched.
  public func setFontSize(_ size: CGFloat) {
    guard highlights.setFontSize(size), active != nil else { return }
    refresh()
  }

  /// Follows the editor font family; on a change, shows the active buffer again in it.
  public func setFontFamily(_ family: String?) {
    guard highlights.setFontFamily(family), active != nil else { return }
    refresh()
  }

  /// Follows the tab width; on a change, shows the active buffer again with it.
  public func setTabSize(_ size: Int) {
    guard highlights.setTabSize(size), active != nil else { return }
    refresh()
  }

  static func text(of buffer: EditorBuffer) -> String {
    String(decoding: buffer.snapshot.source, as: UTF8.self)
  }
}
