import Foundation
import SessionAllocation

/// What the Playbooks window says about a playbook's model: a name Corc does not know (Chase's
/// ruling R19, 2026-10-02), and a playbook paused because the CLI did not know it (R18).
public enum PlaybookModelText {
  /// Beside a model name Corc does not know (R19).
  public static let unknownWarning = "Not a known model"

  /// The warning's help: what it means, and that the playbook still runs.
  public static let unknownHelp =
    "Corc does not know this model name. The playbook still runs: a new model can come out before Corc "
    + "knows it. If the CLI does not know the name either, the run ends as Model not found, and an On playbook pauses."

  /// `unknownWarning` when Corc does not know the model a run of `playbook` asks for; nil when
  /// it does. `model: default` asks for the audit default.
  public static func warning(for playbook: PlaybookDefinition, known: PlaybookKnownModels) -> String? {
    known.knows(playbook.resolvedModel, for: playbook.provider) ? nil : unknownWarning
  }

  /// Turn On's and Run Now's line for a model Corc does not know; nil when it knows it.
  public static func confirmLine(model: String, provider: Provider, known: PlaybookKnownModels) -> String? {
    guard !known.knows(model, for: provider) else { return nil }
    return "\(unknownWarning): “\(shownName(model))”. If the CLI does not know it either, the run ends as Model not found."
  }

  /// The detail pane's note for a playbook paused because its model was not found (R18). The way back
  /// is Fix → Approve Changes → Resume: a new model name puts it in Needs review, where Resume is off.
  /// The refused name is the record's (`PlaybookRecord.refusedModel`), whatever runs came since; a
  /// record from before that field has none, and then the newest run's when that run ended "Model not
  /// found". With neither, the note names none. `definition` (the file; nil when it can't be read):
  /// once its model is another name, the note names the new one instead of asking for a fix again.
  public static func pausedNote(
    refusedModel: String?, newestOutcome: PlaybookRunOutcome?, definition: PlaybookDefinition?
  ) -> String {
    let fix = "Fix the model name in PLAYBOOK.md, approve the change, then Resume."
    guard let refused = refusedModel ?? refusal(in: newestOutcome) else {
      return "Paused: its model was not found. \(fix)"
    }
    guard let definition, !isSameName(definition.resolvedModel, refused, for: definition.provider) else {
      return "Paused: model “\(shownName(refused))” not found. \(fix)"
    }
    return "Paused after model “\(shownName(refused))” was not found. Its model is now "
      + "“\(shownName(definition.resolvedModel))”: Resume puts it back on its schedule."
  }

  /// The model a run's CLI refused; nil for any other outcome.
  private static func refusal(in outcome: PlaybookRunOutcome?) -> String? {
    if case .modelNotFound(let model)? = outcome?.result { model } else { nil }
  }

  /// Claude's names in any case (`ClaudeModelName`); Codex's exactly as written.
  private static func isSameName(_ a: String, _ b: String, for provider: Provider) -> Bool {
    switch provider {
    case .claude: ClaudeModelName.isSameName(a, b)
    case .codex: a == b
    }
  }

  /// A model name on one line, no longer than a playbook's header allows.
  static func shownName(_ model: String) -> String {
    PlainText.cleaned(model, limit: PlaybookParser.maximumModelLength)
  }
}
