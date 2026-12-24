import AgentStateCore
import Foundation

/// Builds the `signals.jsonl` line for a hook run or a status-line update. The line format belongs to
/// AgentSignalsCore, which writes it (`ClaudeHookProjection`, `StatusLineProjection`) and reads it
/// (`SignalSpoolReader`), so writer and reader cannot drift. Only the `commandos-agent` executable
/// links AgentSignalsCore and passes those builders in; this library never imports it (pinned by
/// `PackageBoundaryTests`). It appends what they return and keeps its own timing rules.
public struct SpoolLineProjector: Sendable {
  /// The line for one hook run: its stdin (up to `HookRun.maximumStdinBytes`), the `--event` argument, when the line is written (`at`) and
  /// when the helper was born (`born`, the kernel's start time of this process; nil when it couldn't be read: lane-mark8 item 1).
  /// `keepReply` keeps a reply whole in the agent's `replies/` folder and returns its file's token, nil when
  /// it kept nothing; the builder calls it for a reply its line must name (a `Stop` the rotation may read).
  public let hookLine:
    @Sendable (
      _ stdin: Data, _ event: String, _ agent: AgentRef, _ at: Date, _ born: Date?, _ keepReply: @escaping (Data) -> String?
    ) -> Data
  /// The line for one status-line update: the stdin Claude gave the status line.
  public let statusLine: @Sendable (_ stdin: Data, _ agent: AgentRef, _ at: Date) -> Data

  public init(
    hookLine: @escaping @Sendable (Data, String, AgentRef, Date, Date?, @escaping (Data) -> String?) -> Data,
    statusLine: @escaping @Sendable (Data, AgentRef, Date) -> Data
  ) {
    self.hookLine = hookLine
    self.statusLine = statusLine
  }
}

extension HelperInvocation {
  /// `agents/<id>/signals.jsonl` under the data root given on the command line.
  public func signalsFilePath() throws -> String {
    try dataLayout().signalsFile(agent.agentID).path
  }
}
