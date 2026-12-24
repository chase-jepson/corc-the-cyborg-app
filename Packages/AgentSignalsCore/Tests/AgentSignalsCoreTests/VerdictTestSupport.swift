import Foundation
import SessionAllocation
@testable import AgentSignalsCore

extension AgentInputStateMachine {
  /// Applies each signal in order.
  func applying(_ signals: [AgentSignal]) -> AgentInputStateMachine {
    signals.reduce(self) { $0.applying($1) }
  }

  /// A Claude generation-1 machine whose prompt went in at 1 s and whose turn ended cleanly at 5 s.
  static func claudeAtPrompt() -> AgentInputStateMachine {
    AgentInputStateMachine(subscription: testAccount, generation: 1).applying([
      signal(.sessionStarted(.startup), at: 0),
      signal(promptIn, at: 1),
      signal(.toolStarted(name: "Bash"), at: 2),
      signal(cleanStop, at: 5),
    ])
  }
}

extension TerminalModeTracker {
  /// A pane whose CLI turned bracketed paste on and printed its prompt at `lastOutput` seconds.
  static func readyForPaste(lastOutput seconds: TimeInterval = 4) -> TerminalModeTracker {
    TerminalModeTracker().feeding(Data("\u{1B}[?2004h❯ ".utf8), at: Clock.at(seconds))
  }
}

/// A verdict context where only the signal-driven rules can hold: Claude 2.1.293 allowed, paste mode
/// on, quiet since 4 s, no rotation hold, no lock, arbiter granted, and a Codex pane's screen on its main
/// conversation (CT-122; `CodexSubAgentHoldTests` holds on the others).
func openContext(
  gate: WriteGate = .allowed, terminal: TerminalModeTracker = .readyForPaste(), rotationHold: Bool = false,
  inputLocked: Bool = false, arbiter: ArbiterGrant = .granted, claudeBox: ClaudeBoxLook? = nil,
  claudeView: ClaudeViewReading? = nil, codexScreen: CodexScreenReading? = .mainConversation, planModeWait: Bool = false
) -> VerdictContext {
  VerdictContext(
    writeGate: gate, terminal: terminal, isRotationHold: rotationHold, isInputLocked: inputLocked, arbiter: arbiter,
    claudeBox: claudeBox, claudeView: claudeView, codexScreen: codexScreen, isPlanModeWait: planModeWait)
}
