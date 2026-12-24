import Foundation

/// Rotate To…'s model menu (review-f3 B9): only names Corc already knows, never free text, so a
/// typo can't cost a handoff turn and then fail. The picked account's provider gives the list — Claude's
/// presets from Settings ▸ Agents, the account's Codex model list — and the model the session would run
/// there is the one picked: in the list's place when it is listed, first when it is not (a full id like
/// `claude-opus-5-5`, or a Settings default the list lacks).
public enum RotateToModels {
  public static func names(current: String, known: [String]) -> [String] {
    var seen = Set<String>()
    let listed = known.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    let session = current.trimmingCharacters(in: .whitespaces)
    return session.isEmpty || seen.contains(session) ? listed : [session] + listed
  }
}
