import Foundation

/// The words Corc types into agent panes and reads back from them (rename ruling 2026-10-28: "CommandOS is no
/// more … you are now Corc"). WRITERS use `current` only. READERS accept `current` and `legacy`, forever: a
/// session an older build started keeps its old instructions, so it may still answer `COMMANDOS-READY <nonce>`,
/// wrap a handoff in `COMMANDOS-HANDOFF-BEGIN` / `-END`, or hold old `CommandOS message` and `CommandOS body`
/// lines in its record, on its screen or in a queue. Every reader keeps the same nonce checks and the same
/// strictness for both forms: this file is the one place that lists the spellings.
public enum CorcWords {
  /// One family of words: the form a writer types, the form an older build typed.
  public struct Family: Sendable, Equatable {
    public let current: String
    public let legacy: String

    /// `current` first, then `legacy`: what a reader looks for.
    public var accepted: [String] { [current, legacy] }

    /// Whether `text` starts with either spelling.
    public func isPrefix(of text: String) -> Bool { accepted.contains { text.hasPrefix($0) } }

    /// `text` after the first spelling it starts with, or nil when it starts with neither.
    public func remainder(of text: String) -> Substring? {
      for word in accepted where text.hasPrefix(word) { return text.dropFirst(word.count) }
      return nil
    }
  }

  /// The word every line Corc types starts with (`PromptLine`).
  public static let start = Family(current: "Corc", legacy: "CommandOS")
  /// `Corc message <id> from <sender> …`: the preface before another agent's message.
  public static let messagePreface = Family(current: "Corc message ", legacy: "CommandOS message ")
  /// `Corc body <nonce> starts (<N> non-space characters)` and `Corc body <nonce> ends` (`BodyFrame`).
  public static let bodyFrame = Family(current: "Corc body ", legacy: "CommandOS body ")
  /// `Corc rotation <nonce>: …`: the handoff request and "Continue".
  public static let rotation = Family(current: "Corc rotation ", legacy: "CommandOS rotation ")
  /// The rotation's reply lines, each followed by a space and the nonce.
  public static let handoffBegin = Family(current: "CORC-HANDOFF-BEGIN", legacy: "COMMANDOS-HANDOFF-BEGIN")
  public static let handoffEnd = Family(current: "CORC-HANDOFF-END", legacy: "COMMANDOS-HANDOFF-END")
  public static let ready = Family(current: "CORC-READY", legacy: "COMMANDOS-READY")

  /// What follows "Corc" in a line Corc types: its commands (Chase, 2026-11-11: "only lines copying Corc's commands").
  /// Lowercase, no separators, as a reader folds a line.
  public static let corcCommandStarts = ["corcmessage", "corcbody", "corcrotation", "corchandoff", "corcresume", "corcready"]
  /// Lowercase starts a body line must not have (as a reader folds them): a body line that reads like one of
  /// Corc's own gets a visible prefix (`PromptSanitizer`). The old "commandos" holds for ANY line that starts with
  /// it, as before; "corc" only for a line that copies one of Corc's commands, so "Corc is ready" stays as written.
  public static let reservedLineStarts = ["commandos"] + corcCommandStarts
}
