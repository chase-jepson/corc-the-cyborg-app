import AgentSignalsCore
import Foundation

/// One record of an agent's transcript or rollout, as the App's collector hands it over (F3 reads
/// Claude transcripts and Codex rollouts through AgentSignalsCore and maps them here).
public struct TranscriptEntry: Sendable, Equatable {
  public enum Kind: String, Sendable, Equatable {
    case userPrompt
    case assistantReply
    /// Tool results: dropped from a built handoff.
    case toolResult
    /// Codex environment items and other context the CLI added: dropped.
    case environment
  }

  public let kind: Kind
  public let text: String
  /// A subagent's record (Claude `isSidechain`): not the session's own conversation.
  public let isSidechain: Bool
  /// Claude's API-error record (`isApiErrorMessage`, e.g. "Prompt is too long").
  public let isAPIErrorMessage: Bool
  /// The record's model; Claude writes `<synthetic>` on records it made itself.
  public let model: String?

  public init(kind: Kind, text: String, isSidechain: Bool = false, isAPIErrorMessage: Bool = false, model: String? = nil) {
    self.kind = kind
    self.text = text
    self.isSidechain = isSidechain
    self.isAPIErrorMessage = isAPIErrorMessage
    self.model = model
  }

  /// A reply the model really wrote: not an API-error record, not a `<synthetic>` one (Gate FINAL #3).
  var isRealReply: Bool {
    kind == .assistantReply && !isAPIErrorMessage && model != TranscriptEntry.syntheticModel
  }

  static let syntheticModel = "<synthetic>"
}

/// What the App collects for a built handoff (F3 #8; F5 reuses it).
public struct HandoffBuilderInput: Sendable, Equatable {
  /// The transcript in order.
  public let entries: [TranscriptEntry]
  /// `git status --short` of the agent's folder.
  public let gitStatus: String?
  /// `git diff --stat`.
  public let diffStat: String?
  public let unconfirmed: [UnconfirmedMessage]
  /// Why the agent could not write its own ("The context is full", "Claude 5-hour limit").
  public let reason: String?
  /// Whether the successor launches with Corc's message tools: without them no line of the handoff
  /// points at `read_messages` (review-cx D2, review-f3b MF-2).
  public let messageTools: Bool
  /// The session still waits for its owner's word: the handoff says so, and nothing starts the work.
  public let isWaitingForOwner: Bool

  public init(
    entries: [TranscriptEntry], gitStatus: String? = nil, diffStat: String? = nil,
    unconfirmed: [UnconfirmedMessage] = [], reason: String? = nil, messageTools: Bool = true,
    isWaitingForOwner: Bool = false
  ) {
    self.entries = entries
    self.gitStatus = gitStatus
    self.diffStat = diffStat
    self.unconfirmed = unconfirmed
    self.reason = reason
    self.messageTools = messageTools
    self.isWaitingForOwner = isWaitingForOwner
  }
}

/// The Corc-built handoff (plan §6, fold B): for an agent that cannot run a turn — a full context
/// or a hard usage limit. Pure. It holds the first user prompt, the last 10 user prompts, the last 3
/// real assistant replies (error records such as "Prompt is too long" skipped), the folder's git status
/// and diff stat, and the unconfirmed messages by id and sender; tool results, environment items and
/// subagent records are dropped, and a prompt that was another agent's message keeps only a pointer
/// to `read_messages`. At most 24 KB. It ends `STATUS: working`: the agent stopped mid-work, so the
/// successor is told to continue. A session that still waits for its owner ends `STATUS: waiting`: nothing here
/// answered it (Chase's ruling, 2026-11-04).
public enum CommandOSHandoffBuilder {
  public static let label = "Built by Corc from the transcript — the agent could not write one."
  public static let capBytes = 24 * 1024
  static let recentPromptCount = 10
  static let replyCount = 3
  static let promptLimit = 2_000
  static let replyLimit = 4_000
  static let gitLimit = 3_000

  public static func build(_ input: HandoffBuilderInput) -> String {
    let main = input.entries.filter { !$0.isSidechain }
    let prompts = main.filter { $0.kind == .userPrompt && !$0.text.isEmpty }.map {
      messageNote($0.text, tools: input.messageTools) ?? $0.text
    }
    let replies = main.filter { $0.isRealReply && !$0.text.isEmpty }.map(\.text)
    let first = prompts.first
    var recent = Array(prompts.dropFirst().suffix(recentPromptCount))
    var lastReplies = Array(replies.suffix(replyCount))
    var text = compose(input, first: first, recent: recent, replies: lastReplies)
    // Over the cap: drop the oldest recent prompts, then the oldest replies, then cut.
    while text.utf8.count > capBytes, !recent.isEmpty {
      recent.removeFirst()
      text = compose(input, first: first, recent: recent, replies: lastReplies)
    }
    while text.utf8.count > capBytes, lastReplies.count > 1 {
      lastReplies.removeFirst()
      text = compose(input, first: first, recent: recent, replies: lastReplies)
    }
    return text.utf8.count > capBytes ? cut(text, status: statusLine(of: input)) : text
  }

  /// The preface Corc types before another agent's message (S1's `PromptLine.messagePreface`).
  /// Matched in either spelling, "Corc message " and the old "CommandOS message " (`CorcWords.messagePreface`): a
  /// record an older build wrote holds the old one.
  static let messagePrefacePrefix = CorcWords.messagePreface
  static let messageNoteText = "(a message from another agent; read it with the commandos read_messages tool)"
  /// The note for a successor without the message tools: no pointer to a tool it doesn't have.
  static let messageNoteWithoutTools = "(a message from another agent, delivered to the earlier session)"

  /// A prompt that was another agent's message, delivered by Corc: never its words in the handoff,
  /// which goes into the kickoff and is read as the owner's (corc4's ruling) — only a pointer to
  /// `read_messages`, or, for a successor without the tools, a note that it came. nil for any other
  /// prompt.
  static func messageNote(_ prompt: String, tools: Bool = true) -> String? {
    // Any line: a record can hold another text block before the delivered message (review-f3, M5 gap a).
    let lines = prompt.split(separator: "\n", omittingEmptySubsequences: false)
    guard lines.contains(where: { messagePrefacePrefix.isPrefix(of: $0.trimmingCharacters(in: .whitespaces)) }) else {
      return nil
    }
    return tools ? messageNoteText : messageNoteWithoutTools
  }

  private static func compose(_ input: HandoffBuilderInput, first: String?, recent: [String], replies: [String]) -> String {
    var sections = [label]
    if let reason = input.reason { sections.append("Why: \(reason)") }
    if let first { sections.append("First request:\n" + clip(first, promptLimit)) }
    if !recent.isEmpty {
      sections.append("Recent requests, oldest first:\n" + recent.map { "- " + clip($0, promptLimit) }.joined(separator: "\n"))
    }
    if !replies.isEmpty {
      sections.append("Last replies, oldest first:\n" + replies.map { clip($0, replyLimit) }.joined(separator: "\n---\n"))
    }
    if let status = input.gitStatus, !status.isEmpty { sections.append("Git status:\n" + clip(status, gitLimit)) }
    if let stat = input.diffStat, !stat.isEmpty { sections.append("Diff stat:\n" + clip(stat, gitLimit)) }
    // By id and sender only: the built handoff goes into the kickoff, read as the owner's words.
    if !input.unconfirmed.isEmpty {
      sections.append(
        "Messages received but not confirmed (read them with the commandos read_messages tool):\n"
          + RotationTemplates.messageList(input.unconfirmed))
    }
    sections.append(statusLine(of: input))
    return sections.joined(separator: "\n\n")
  }

  static let statusLine = "STATUS: working"
  static let waitingStatusLine = "STATUS: waiting"
  private static func statusLine(of input: HandoffBuilderInput) -> String { input.isWaitingForOwner ? waitingStatusLine : statusLine }
  static let cutNote = "\n[Corc cut this handoff at 24 KB]\n\n"

  /// The text cut on a character boundary so that it, the cut note and the STATUS line fit the cap.
  private static func cut(_ text: String, status: String) -> String {
    let budget = capBytes - cutNote.utf8.count - status.utf8.count
    var kept = ""
    var bytes = 0
    for character in text {
      let size = String(character).utf8.count
      guard bytes + size <= budget else { break }
      kept.append(character)
      bytes += size
    }
    return kept + cutNote + status
  }

  private static func clip(_ text: String, _ limit: Int) -> String {
    text.count > limit ? String(text.prefix(limit)) + " …[cut]" : text
  }
}
