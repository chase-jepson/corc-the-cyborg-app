import Foundation
import XCTest

@testable import AgentSignalsCore

/// Corc's words as an older build typed them ("CommandOS message", "CommandOS body", "CommandOS rotation",
/// `COMMANDOS-…`). The live captures under `Fixtures/` hold them, and their geometry (where a row wraps, what
/// a capped box still shows) is the old words' own: a test that replays a capture builds its write here.
/// Today's words are what `PromptLine`, `PromptBody` and `RotationRequest` write.
enum LegacyWords {
  /// `RotationRequest.text` in the old words, as the captures hold it.
  static func request(nonce: String) -> String {
    RotationRequest.text(nonce: nonce)
      .replacingOccurrences(of: CorcWords.rotation.current, with: CorcWords.rotation.legacy)
      .replacingOccurrences(of: CorcWords.handoffBegin.current, with: CorcWords.handoffBegin.legacy)
      .replacingOccurrences(of: CorcWords.handoffEnd.current, with: CorcWords.handoffEnd.legacy)
  }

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
