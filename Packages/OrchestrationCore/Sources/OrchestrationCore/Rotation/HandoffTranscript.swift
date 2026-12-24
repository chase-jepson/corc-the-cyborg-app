import AgentSignalsCore
import Foundation
import SessionAllocation
import SessionRotation

/// The transcript part of a Corc-built handoff (core-three F3 #8, fold B; F5 reuses it): the CLI's
/// own file — Claude's transcript, Codex's rollout — read as `TranscriptEntry`s for
/// `CommandOSHandoffBuilder`. The file's head is read for the first prompt and its tail for the recent
/// turns; a long middle is skipped. Tool results stay marked as such, so the builder drops them.
public enum HandoffTranscript {
  public static let headBytes = 256 * 1024
  public static let tailBytes = 4 * 1024 * 1024

  /// Blocks on the file: run it off the main thread.
  public static func entries(
    path: String, provider: Provider, headBytes: Int = headBytes, tailBytes: Int = tailBytes
  ) throws -> [TranscriptEntry] {
    let lines = try lines(path: path, headBytes: headBytes, tailBytes: tailBytes)
    switch provider {
    case .claude: return lines.compactMap { claudeEntry(ClaudeTranscriptParser.parse(line: $0)) }
    case .codex: return lines.compactMap { codexEntry(CodexRolloutRecordParser.parse(line: $0).record) }
    }
  }

  /// Whole lines of the file's head and tail; a line cut at either edge is dropped.
  static func lines(path: String, headBytes: Int, tailBytes: Int) throws -> [Data] {
    let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    let size = Int(try handle.seekToEnd())
    try handle.seek(toOffset: 0)
    guard size > headBytes + tailBytes else { return split(try handle.readToEnd() ?? Data(), dropFirst: false) }
    let head = try handle.read(upToCount: headBytes) ?? Data()
    try handle.seek(toOffset: UInt64(size - tailBytes))
    let tail = try handle.readToEnd() ?? Data()
    return split(head, dropFirst: false).dropLast() + split(tail, dropFirst: true)
  }

  private static func split(_ data: Data, dropFirst: Bool) -> [Data] {
    let parts = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true).map { Data($0) }
    return dropFirst ? Array(parts.dropFirst()) : parts
  }

  public static func claudeEntry(_ record: ClaudeTranscriptRecord) -> TranscriptEntry? {
    switch record {
    case .userPrompt(let prompt):
      // A prompt Claude started itself — a cron or `/loop` fire, a background task's notification, an
      // auto-continuation — is the CLI's context, never the owner's request: the built handoff goes into the
      // successor's kickoff, read as the owner's words (V1j, lane-cl3c).
      TranscriptEntry(kind: prompt.isClaudeStarted ? .environment : .userPrompt, text: prompt.text)
    case .teammateMessage(let prompt):
      // A teammate's idle notice or message to the lead (V1n delta 5): Claude's context, never the owner's words.
      TranscriptEntry(kind: .environment, text: prompt.text)
    case .queuedCommand(let command):
      // A prompt folded into a running turn (V1i N(b)): the owner's typed one, or a notification.
      TranscriptEntry(kind: command.origin == "human" ? .userPrompt : .environment, text: command.text)
    case .assistant(let reply): reply.text.isEmpty ? nil : TranscriptEntry(kind: .assistantReply, text: reply.text)
    case .apiError(let failure):
      TranscriptEntry(kind: .assistantReply, text: failure.error ?? "API error", isAPIErrorMessage: true)
    case .toolResult: TranscriptEntry(kind: .toolResult, text: "")
    case .compactSummary: TranscriptEntry(kind: .environment, text: "")
    case .turnDuration, .compactBoundary, .sidechain, .personCommand, .stopHookFeedback, .other, .malformed: nil
    }
  }

  public static func codexEntry(_ record: CodexRolloutRecord) -> TranscriptEntry? {
    switch record {
    case .userMessage(let text, let isContextItem):
      TranscriptEntry(kind: isContextItem ? .environment : .userPrompt, text: text)
    case .agentMessage(let text): TranscriptEntry(kind: .assistantReply, text: text)
    case .sessionMeta, .turnStarted, .turnAborted, .turnCompleted, .tokenCount, .compacted, .goalCommand,
      .subAgentThread, .other, .malformed:
      nil
    }
  }
}

/// The agent's saved handoffs (`agents/<id>/handoffs/`, §3.7): the newest handoff (not a kickoff) is
/// what Show Handoff opens when this run has none of its own.
public enum HandoffFiles {
  /// File names are `<gen>-<UTC time>.md`; kickoffs end in `-kickoff.md`.
  public static func latestHandoff(in names: [String]) -> String? {
    names
      .filter { $0.hasSuffix(".md") && !$0.hasSuffix("-kickoff.md") }
      .compactMap { name -> (UInt64, String)? in
        guard let dash = name.firstIndex(of: "-"), let generation = UInt64(name[..<dash]) else { return nil }
        return (generation, name)
      }
      .max { ($0.0, $0.1) < ($1.0, $1.1) }?.1
  }
}
