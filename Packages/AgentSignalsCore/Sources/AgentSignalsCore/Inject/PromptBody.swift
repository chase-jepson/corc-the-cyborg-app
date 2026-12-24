import Foundation

/// A write's body, framed by a fixed first and last line that carry the body's own nonce (§3.5,
/// review #4), with an empty line after the first. The frame gives every body at least 3 line breaks,
/// so Claude collapses it into a `[Pasted text #N]` placeholder and, on an account with the wrapper,
/// wraps it in `<pasted_content>`: Claude 2.1.295 does that only past min(rows − 10, 2) line breaks or
/// 800 UTF-16 units (V1i W; C0's "over 2 lines" meant line breaks). With 2 line breaks, a one-line
/// message from another agent was stored as the owner's own typed words. The nonce lets the recipient's
/// prompt record prove the body arrived, not only the preface; the start line's size proves it arrived
/// whole (`BodyFrame`, V1h delta 2; the empty line is whitespace, which the size never counts). Only
/// this module can make one: the stored text is private.
public struct PromptBody: Sendable, Equatable {
  private let value: String
  /// The body's own nonce (8–64 hex digits, `PromptMarkers`), distinct from the preface's id.
  public let nonce: String

  public var text: String { value }

  private init(value: String, nonce: String) {
    self.value = value
    self.nonce = nonce
  }

  public static func framing(_ body: SanitizedText, nonce: String) -> Result<PromptBody, PromptLineError> {
    framing(body, nonce: nonce, framePrefix: CorcWords.bodyFrame.current)
  }

  /// `framePrefix` is "Corc body " for every writer. Only a test passes the old "CommandOS body ", to replay a capture an
  /// older build made.
  static func framing(_ body: SanitizedText, nonce: String, framePrefix: String) -> Result<PromptBody, PromptLineError> {
    guard PromptMarkers.isValid(nonce) else { return .failure(.markerMissing) }
    let text = [
      BodyFrame.startLine(nonce, size: BodyFrame.size(of: body.text), prefix: framePrefix), "", body.text,
      BodyFrame.endLine(nonce, prefix: framePrefix),
    ].joined(separator: "\n")
    return .success(PromptBody(value: text, nonce: nonce.lowercased()))
  }
}
