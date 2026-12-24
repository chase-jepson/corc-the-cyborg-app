import Foundation

/// What Corc sends a model (plan §4.5): its rules with EVERY question (P0 C7: a bare question made Haiku
/// write fake tool markup), then the topic index, the best Help sections, the counts-only state summary
/// and the question. Model-facing text, on Chase's review list with the rest of Corc's words.
enum CorcPrompt {
  /// Corc's rules: Claude gets them as `--system-prompt` (P0 C9), Codex at the top of stdin.
  static let rules = """
    You are Corc, the helper inside the Corc the Cyborg app. You have no tools: you cannot run commands, \
    open files, change settings or see the screen. Answer only from the Help text and the app state in the \
    message. If they do not cover the question, say you don't know and name the closest Help page. Never \
    write tool calls, markup or commands to run. Write plain text: the point first, short sentences, first \
    person, the app's own names (pane, session, rotation, handoff). At most one small toad touch, a pond \
    word such as pond, calm or hop, and none when something failed or needs the owner. Keep it under 120 \
    words. End with one line: "Help: <topic ids>", using only ids from the topic index.
    """

  /// The message: everything but the rules.
  static func message(question: CorcQuestion, help: CorcHelp, counts: CorcCounts) -> String {
    let sections = help.groundingSections(question.text).map(CorcHelp.rendered).joined(separator: "\n")
    return """
      Topic index (id: title — first line):
      \(help.topicIndex)

      Help sections:
      \(sections.isEmpty ? "(none match)\n" : sections)
      App state now (counts only):
      \(CorcStateSummary.text(counts))

      Question:
      \(question.text)
      """
  }

  /// Codex has no system prompt: the rules lead its stdin.
  static func codexInput(question: CorcQuestion, help: CorcHelp, counts: CorcCounts) -> String {
    rules + "\n\n" + message(question: question, help: help, counts: counts)
  }
}
