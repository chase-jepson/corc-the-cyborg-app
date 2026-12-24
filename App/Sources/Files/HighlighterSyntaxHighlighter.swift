import AppKit
import FileWorkspaceCore
import Highlighter

/// The real `SyntaxHighlighting` conformer — a thin wrapper over HighlighterSwift (`import Highlighter`,
/// the product name; the package is HighlighterSwift). `Highlighter()` itself is failable (it fails if
/// its bundled `highlight.min.js` or default theme can't load); when it does, or when none of a
/// theme's names load, every call for that theme returns nil and `HighlightScheduler` falls back to
/// plain text per the locked nil-handling rule — there's no separate "highlighter unavailable" state to
/// plumb through the UI.
///
/// One `Highlighter` per theme, each themed once when it is built and never re-themed. Calls can
/// overlap: a cancelled highlight that is already computing runs to completion while the next one
/// starts, on another thread. That is safe only because a built `Highlighter` is never mutated —
/// its theme is read-only, and JavaScriptCore serializes calls into its context. A shared `Highlighter`
/// switched with `setTheme` would have its theme replaced under a highlight still running. Built
/// lazily, on the first highlight's background thread, so the JavaScript engine never loads on main.
final class HighlighterSyntaxHighlighter: SyntaxHighlighting, @unchecked Sendable {
  private let lock = NSLock()
  /// A cached `nil` is a theme that failed to load: it is not retried on every keystroke.
  private var highlighters: [SyntaxTheme: Highlighter?] = [:]

  func highlight(_ code: String, as language: String?, theme: SyntaxTheme) -> NSAttributedString? {
    highlighter(for: theme)?.highlight(code, as: language)
  }

  private func highlighter(for theme: SyntaxTheme) -> Highlighter? {
    lock.lock()
    defer { lock.unlock() }
    if let cached = highlighters[theme] { return cached }
    let built = Self.makeHighlighter(theme)
    highlighters[theme] = .some(built)
    return built
  }

  /// A highlighter showing the first of `theme`'s names that loads, or nil if none does.
  private static func makeHighlighter(_ theme: SyntaxTheme) -> Highlighter? {
    guard let highlighter = Highlighter() else { return nil }
    guard theme.names.contains(where: { highlighter.setTheme($0) }) else { return nil }
    return highlighter
  }
}
