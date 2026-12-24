import Foundation

extension RotationCoordinator {
  /// The predecessor's delivered-but-unconfirmed messages, for the built handoff and the successor's
  /// kickoff: none when the successor launches without Corc's message tools (review-cx D2). Its
  /// kickoff then carries neither the "read them with read_messages" line nor the wire ids, which would
  /// send it to the user's own same-named server or to a tool it doesn't have. The messages stay in the
  /// ledger, unconfirmed, as they would without a rotation.
  func kickoffMessages(for run: RotationRun) async -> [UnconfirmedMessage] {
    guard await successorHasMessageTools() else { return [] }
    return await environment.messages.unconfirmed(for: run.predecessor)
  }

  /// Whether the running rotation's successor launches with the message tools: asked of the launcher
  /// ONCE per run, so the built handoff, the kickoff and the launch request all go by one answer
  /// (review-f3b MF-2). No run: none.
  func successorHasMessageTools() async -> Bool {
    guard let current = run else { return false }
    if let known = current.successorMessageTools { return known }
    let answer = await environment.launcher.launchesWithMessageTools(for: current.target, replacing: current.predecessor)
    if run?.id == current.id { run?.successorMessageTools = answer }
    return answer
  }
}
