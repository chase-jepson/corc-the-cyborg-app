import Foundation

/// The syntax-highlighting SEAM. Behind a protocol so `HighlightScheduler` is testable with a fake,
/// without depending on the real highlighter (HighlighterSwift, wired in the App target — see the
/// App/Sources/Files real conformer). A `nil` result means "couldn't highlight this" (unsupported
/// language, or the highlighter itself failed to load) — `HighlightScheduler` resolves that to plain
/// text so a caller can never forget the fallback.
///
/// A `nil` language means "guess it" (highlight.js auto-detection).
///
/// The theme travels with every call instead of living as switchable highlighter state, so no caller
/// ever changes a highlighter's theme while another thread uses it. The result's fonts and background
/// colors don't matter: `HighlightNormalizer` replaces the font and drops backgrounds before display.
public protocol SyntaxHighlighting: Sendable {
  func highlight(_ code: String, as language: String?, theme: SyntaxTheme) -> NSAttributedString?
}
