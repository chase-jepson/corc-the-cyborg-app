import Foundation

/// The safe point (I4): a rotation starts only here. Pure.
///
/// - An agent-written handoff needs the positive at-prompt verdict (§3.4): a clean turn end, nothing
///   since, quiet, paste mode on, no user input, no limit or failed-turn hold. Quiet output alone never
///   counts — the App passes `atPrompt` only on an allowed verdict.
/// - A Corc-built handoff types nothing into the predecessor, so it also starts when the last turn
///   failed (limit, full context, error): no turn is running then.
/// - Background processes and the git index lock hold both, until Rotate Anyway (PF13).
public enum SafePointRule {
  /// nil at a safe point; else why not.
  ///
  /// `settingAside`: protected operations another hold names (lane-mark15 L1b: a `git` in the CLI's own trees while the CLI's own hold stands); they hold nothing here.
  public static func wait(
    for observation: RotationObservation, origin: HandoffOrigin, overriddenProcesses: Set<ProtectedOperation.Identity>, settingAside: [ProtectedOperation] = []
  ) -> RotationWait? {
    let holding = holding(observation, overriddenProcesses: overriddenProcesses).filter { !settingAside.contains($0) }
    if let inputWait = inputWait(observation.input, origin: origin) {
      // lane-mark10 item 3 (headed-mark2 M4, headed-mark): processes that hold keep their banner, with Rotate Anyway, while the pane is only busy. A moment's output or the agent's
      // turn made it "Rotating when the agent pauses." with Cancel alone, so Rotate Anyway flashed by. Only the busy reason (lane-mark12 item 6, review-mark3 R5-5): a usage
      // limit, a full context and a failed turn wait in their own words. Every other wait of the input keeps its own words.
      if case .busy = observation.input, !holding.isEmpty { return .backgroundProcesses(holding) }
      return inputWait
    }
    return holding.isEmpty ? nil : .backgroundProcesses(holding)
  }

  /// The background processes and git index lock that hold the safe point. Rotate Anyway passes only the processes it named (retire stops them), each by its identity (lane-mark10
  /// item 7); the git index lock and git itself are always waited for — stopping git mid-write would leave a stale lock (review-f3 M3).
  static func holding(_ observation: RotationObservation, overriddenProcesses: Set<ProtectedOperation.Identity>) -> [ProtectedOperation] {
    observation.protectedOperations.filter { operation in
      guard operation.kind == .process, operation.pid != nil, !operation.isGit else { return true }
      return !overriddenProcesses.contains(operation.identity)
    }
  }

  /// Whether `wait` is only the pane's busy input (`notAtPrompt`): the agent works, or its output has not settled.
  static func isBusyInput(_ wait: RotationWait?) -> Bool {
    if case .notAtPrompt? = wait { return true }
    return false
  }

  private static func inputWait(_ input: RotationInputState, origin: HandoffOrigin) -> RotationWait? {
    switch (input, origin) {
    case (.atPrompt, _): nil
    case (.limitBlocked, .commandOSBuilt), (.contextExhausted, .commandOSBuilt), (.turnFailed, .commandOSBuilt): nil
    case (.limitBlocked, .agentWritten): .notAtPrompt("usage limit")
    case (.contextExhausted, .agentWritten): .notAtPrompt("context full")
    case (.turnFailed, .agentWritten): .notAtPrompt("the last turn ended with an error")
    case (.busy(let reason), _): .notAtPrompt(reason)
    case (.idleHold(let words), _): .idleHold(words)
    case (.beforeFirstTurn, _): .firstTurn
    case (.exited, _): .sessionEnded
    }
  }
}
