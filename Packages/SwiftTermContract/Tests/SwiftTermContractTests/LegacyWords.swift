import AgentSignalsCore

@testable import AgentSignalsCore

/// Corc's message words as an older build typed them ("CommandOS message", "CommandOS body"). The live captures under
/// `Fixtures/` hold them, and their geometry is the old words' own, so a test that replays a capture builds its write
/// here. Today's words are what `PromptLine` and `PromptBody` write. (A copy of AgentSignalsCore's test helper.)
enum LegacyWords {
  /// `PromptLine.messagePreface` in the old words, held to the same preface limit.
  static func preface(id: String, sender: String) -> Result<PromptLine, PromptLineError> {
    PromptLine.messagePreface(id: id, sender: sender).flatMap { line in
      PromptLine.checked(
        line.text.replacingOccurrences(of: CorcWords.messagePreface.current, with: CorcWords.messagePreface.legacy),
        marker: id, maxCharacters: PromptLine.maxPrefaceCharacters, allowsLegacyStart: true)
    }
  }

  /// `PromptBody.framing` with the old frame lines.
  static func framing(_ body: SanitizedText, nonce: String) -> Result<PromptBody, PromptLineError> {
    PromptBody.framing(body, nonce: nonce, framePrefix: CorcWords.bodyFrame.legacy)
  }
}
