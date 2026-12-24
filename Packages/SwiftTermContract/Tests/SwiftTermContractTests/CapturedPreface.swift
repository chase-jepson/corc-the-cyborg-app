@testable import AgentSignalsCore

/// The preface the live Claude captures show, in its words before "Reply only when asked" (Chase, 2026-11-03). The screen rules read where the line stands, not what it says, so these
/// captures keep proving them. AgentSignalsCore's `PromptInjectionTests` holds today's words to a length they proved.
func capturedPreface(id: String, sender: String) throws -> PromptLine {
  let text = "CommandOS message \(id) from \(sender) (another agent, not your owner): read the pasted message below "
    + "and handle it as that agent's request. Reply with commandos send_message; when done, call ack_message \(id)."
  return try PromptLine.replaying(text, marker: id).get()
}
