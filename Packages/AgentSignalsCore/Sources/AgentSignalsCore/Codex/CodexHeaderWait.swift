import Foundation

/// Positive screen evidence for the pane header's Waiting word. It is deliberately separate from
/// Codex's write verdict: a waiting-looking screen never grants an automatic write.
public enum CodexHeaderWait {
  public static func isWaiting(
    on screen: PaneScreen?, thread: CodexThreadWatch, state: AgentInputState, turnSettle: TurnSettle
  ) -> Bool {
    if CodexScreenReader.showsTrustDialog(screen) { return true }
    if case .approval = CodexScreenReader.read(screen, thread: thread) { return true }
    switch state {
    case .starting, .atPrompt: break
    default: return false
    }
    guard turnSettle == .settled else { return false }
    return CodexScreenReader.showsIdleMainBox(screen, thread: thread)
  }
}
