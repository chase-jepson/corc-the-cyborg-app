import AgentSignalsCore
import Foundation

/// What a Relaunch of a Codex session carries (CX8d, R4 of the first real rotation; CX8e): its model, which the launch already names, and its effort. A rotation carries effort by `-c`, and a Relaunch
/// of that fresh session had none: its status row read `default`, because `codex resume -m` takes the launch's model settings and not the rollout's.
///
/// Nothing about permissions. `codex resume` restores approval and sandbox from the rollout unless the launch names one (0.166.0, `ResumePermissions`, `PersistedResumeSettings`), and a word from Corc
/// could be stale: `/permissions` writes no `turn_context` until the next turn, so it could widen what the owner just narrowed. History's Resume carries nothing.
///
/// Effort only on the model that record ran: another model may not take the word.
public enum CodexRelaunchCarry {
  /// `settings`: what the rollout says. `model`: the Relaunch's.
  public static func effort(from settings: CodexSessionSettings, model: String) -> String? {
    settings.model == model ? settings.effort : nil
  }

  /// From conversation `id`'s rollout under `sessionsDirectory`. Nil when it can't be found or read: the launch goes as it did. Walks the folder and reads the file: call it off the main thread.
  public static func effort(sessionsDirectory: URL, conversation id: String, model: String) -> String? {
    guard let file = CodexConversationLocator.rolloutFile(sessionsDirectory: sessionsDirectory, conversation: id),
      let settings = CodexSessionSettings.ofRollout(at: file)
    else { return nil }
    return effort(from: settings, model: model)
  }
}
