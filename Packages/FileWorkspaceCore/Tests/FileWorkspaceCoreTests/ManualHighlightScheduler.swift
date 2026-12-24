import AppKit

@testable import FileWorkspaceCore

/// Keeps every request's delivery closure instead of highlighting, so a test decides when each result
/// reaches the main actor — including after the appearance has changed.
final class ManualHighlightScheduler: HighlightScheduling, @unchecked Sendable {
  struct Request {
    let text: String
    let style: EditorStyle
    let deliver: @MainActor @Sendable (NSAttributedString) -> Void
  }

  private let lock = NSLock()
  private var received: [Request] = []
  private let onRequest: @Sendable () -> Void

  init(onRequest: @escaping @Sendable () -> Void = {}) {
    self.onRequest = onRequest
  }

  var requests: [Request] {
    lock.withLock { received }
  }

  func scheduleHighlight(
    of text: String, language: SyntaxLanguage, style: EditorStyle,
    onResult: @escaping @MainActor @Sendable (NSAttributedString) -> Void
  ) async {
    lock.withLock { received.append(Request(text: text, style: style, deliver: onResult)) }
    onRequest()
  }
}
