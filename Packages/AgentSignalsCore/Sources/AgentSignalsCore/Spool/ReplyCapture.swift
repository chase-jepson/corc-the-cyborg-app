import CryptoKit
import Foundation

/// A Claude `Stop`'s whole reply, kept beside the spool (plan §3.3 "Turn content", R-C1b). A `Stop` line holds
/// 1 KB of its reply. The rotation needs the whole of two replies — the handoff and a successor's readiness
/// reply — and the transcript's turn, the other source, comes only at `turn_duration`, which Claude does not
/// write while background agents or teammates run. So for a `Stop` whose reply holds a rotation marker and does
/// not fit the line, the hook helper keeps the whole reply in a file of the agent's own and names it on the line
/// (`reply_file`, with `reply_sha256`); the rotation's turn watch reads it. Any other `Stop` keeps 1 KB, as
/// before: Corc does not store every reply.
///
/// The file's text is the agent's own, as the transcript's is: its reader hands it to the same checks.
public enum ReplyCapture {
  /// The words a rotation's reply lines open with, each followed by a space and the rotation's nonce.
  /// SessionRotation's `RotationTemplates` builds its lines from these, so the helper looks for the words the
  /// request asked for.
  /// These are what a request asks for (writers). Readers also accept the old `COMMANDOS-…` words
  /// (`CorcWords`): a session an older build started keeps asking for and answering with them.
  public static let handoffBeginWord = CorcWords.handoffBegin.current
  public static let handoffEndWord = CorcWords.handoffEnd.current
  public static let readyWord = CorcWords.ready.current
  /// Every word a reply's marker line may open with, new and old.
  static let words = [CorcWords.handoffBegin, CorcWords.handoffEnd, CorcWords.ready].flatMap(\.accepted).map { Array($0.utf8) }
  /// The largest reply kept: AgentStateCore's `ReplyCaptureStore.maximumBytes` (this package does not import
  /// it; the helper's tests pin the two equal). A longer reply is not even scanned: the hook has 200 ms.
  public static let maximumBytes = 256 * 1024

  /// Whether `reply` holds a rotation marker: one of the words, a space, and a marker as `PromptMarkers` reads
  /// one (8–64 hex digits, no letter or digit after it). Anywhere in the text, not only alone on a line: a
  /// handoff whose markers are badly placed is still read whole, and refused for what it is. It reads the
  /// text's UTF-8 bytes, one search per word, so its work grows with the text's length only.
  public static func holdsRotationMarker(_ reply: String) -> Bool {
    var reply = reply
    return reply.withUTF8 { bytes in words.contains { holds($0, in: bytes) } }
  }

  /// Whether `word`, a space and a marker stand somewhere in `bytes` (libc's `memmem`; the search goes on
  /// after each `word` that no marker follows).
  private static func holds(_ word: [UInt8], in bytes: BodyFrame.Bytes) -> Bool {
    guard let base = bytes.baseAddress else { return false }
    return word.withUnsafeBytes { needle in
      var from = 0
      while from + word.count < bytes.count,
        let hit = memmem(base + from, bytes.count - from, needle.baseAddress, needle.count)
      {
        let after = UnsafePointer(hit.assumingMemoryBound(to: UInt8.self)) - base + word.count
        if after < bytes.count, bytes[after] == UInt8(ascii: " "), PromptMarkers.run(startingAt: after + 1, in: bytes) != nil {
          return true
        }
        from = after
      }
      return false
    }
  }

  /// Whether `end` is a `Stop` whose reply the rotation may need: the whole of it is in a kept file, or it is
  /// whole on its line and holds a rotation marker. The pane hands such a `Stop` line on as it reads it
  /// (`PaneSignalEvent.stopReply`).
  public static func isRotationReply(_ end: TurnEnd) -> Bool {
    if end.capture != nil { return true }
    guard let head = end.replyHead, end.replyLength == head.utf8.count else { return false }
    return holdsRotationMarker(head)
  }

  /// What a `Stop` line says of its kept reply: the file's token and the SHA-256 of its bytes.
  public struct Reference: Sendable, Equatable {
    static let fileLength = 32
    static let digestLength = 64

    /// 32 lowercase hex digits: the reader builds the file's name from it, so it is never a path.
    public let file: String
    /// 64 lowercase hex digits.
    public let digest: String

    /// nil unless both have their exact shape: a spool line is read, never trusted.
    public init?(file: String?, digest: String?) {
      guard let file, let digest, Self.isHex(file, count: Self.fileLength), Self.isHex(digest, count: Self.digestLength)
      else { return nil }
      self.file = file
      self.digest = digest
    }

    private static func isHex(_ text: String, count: Int) -> Bool {
      text.utf8.count == count && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
  }

  /// The SHA-256 of `bytes`, as lowercase hex.
  public static func digest(of bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  /// Keeps a `Stop`'s `reply` whole when the rotation may need it: it is longer than the head its line keeps,
  /// no longer than `maximumBytes`, and holds a rotation marker. `keep` writes the bytes and returns the file's
  /// token, or nil when it kept nothing (no folder, an error). nil: the line names no file.
  static func kept(_ reply: String, by keep: (Data) -> String?) -> Reference? {
    let size = reply.utf8.count
    guard size > SignalSpool.replyHeadBytes, size <= maximumBytes, holdsRotationMarker(reply) else { return nil }
    let bytes = Data(reply.utf8)
    guard let file = keep(bytes) else { return nil }
    return Reference(file: file, digest: digest(of: bytes))
  }
}

extension TurnEnd {
  /// This end's whole reply, from the bytes of the file its line names. nil unless they are the reply the line
  /// describes — its length, its SHA-256 — and UTF-8: a cut, changed or foreign file never reads as the reply,
  /// and this end stays partial.
  public func capturedReply(from bytes: Data) -> String? {
    guard let capture, bytes.count == replyLength, ReplyCapture.digest(of: bytes) == capture.digest else { return nil }
    return String(data: bytes, encoding: .utf8)
  }
}
