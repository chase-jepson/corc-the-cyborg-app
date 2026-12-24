import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionMessaging

/// What the signals tell the message ledger (core-three F2 #2, A11, A13). Pure.
public enum MessagingEvidence {
  /// A prompt the pane's agent recorded, as the ledger takes it: the markers of the whole prompt, the
  /// generation the record names (the pane's own when it names none), and its origin — `.owner` only
  /// when the keystroke tap proved the owner sent it (I1b), so only Chase's own prompt starts the loop
  /// guard over. Everything else, Corc's own rotation writes included, is `.other`: it never resets
  /// the guard.
  public static func recordedPrompt(_ prompt: PanePrompt, of agent: AgentRef) -> RecordedPrompt {
    let generation = Generation(rawValue: prompt.generation) ?? agent.generation
    return RecordedPrompt(
      recipient: AgentRef(agentID: agent.agentID, generation: generation), markers: prompt.markers,
      origin: prompt.isOwnerProven ? .owner : .other, recordedAt: prompt.at)
  }

  /// The prompts among one drain's events.
  public static func recordedPrompts(in events: [PaneSignalEvent], of agent: AgentRef) -> [RecordedPrompt] {
    events.compactMap { event in
      guard case .prompt(let prompt) = event else { return nil }
      return recordedPrompt(prompt, of: agent)
    }
  }

  /// A drain that ended a turn, cleanly or not: the recipient's loop looks again.
  public static func endsATurn(_ events: [PaneSignalEvent]) -> Bool {
    events.contains { event in
      guard case .signal(let signal) = event else { return false }
      switch signal.kind {
      case .turnEnded, .turnFailed, .sessionStarted: return true
      default: return false
      }
    }
  }
}
