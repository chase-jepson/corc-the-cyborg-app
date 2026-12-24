import AgentStateCore
import Darwin
import Foundation

/// The work of one `commandos-agent hook` run (plan §3.3 #1, S5 #5): read the hook's stdin, build the
/// projected line, append it to the agent's `signals.jsonl`. Before that, when the line's builder asks for
/// it — a `Stop` whose whole reply the rotation may read — the reply goes into the agent's `replies/` folder
/// (`ReplyCaptureStore`), so the file is there when its line is read. No output, no lock, no socket. The
/// process rules around it — silent stdout, exit 0, the 200 ms deadline — are `HookProcess`'s.
public enum HookRun {
  /// At most this much stdin is kept; more is drained and dropped, and the projection reads the cut
  /// bytes as unreadable (a big `tool_input` can exceed it).
  public static let maximumStdinBytes = 1024 * 1024

  public enum Outcome: Equatable, Sendable {
    case appended
    case badArguments(HelperArgumentError)
    /// The data root on the command line can't hold a spool.
    case noSpoolPath
    case notAppended(SpoolAppender.Outcome)
  }

  /// Reads `stdin` to its end, then appends one line. It writes nowhere else but a kept reply's own file. `born`: when this
  /// helper was born (`ownBirth`): the line carries it beside the time it is written (lane-mark8 item 1).
  public static func perform(
    arguments: [String], stdin: Int32, projector: SpoolLineProjector, now: () -> Date = Date.init, born: () -> Date? = ownBirth
  ) -> Outcome {
    let input = DescriptorIO.readToEnd(stdin, keepAtMost: maximumStdinBytes).data
    let invocation: HelperInvocation
    do {
      invocation = try HelperInvocation.parse(arguments)
    } catch {
      return .badArguments(error)
    }
    guard invocation.subcommand == .hook, let event = invocation.event else {
      return .badArguments(.unknownSubcommand(invocation.subcommand.rawValue))
    }
    guard let path = try? invocation.signalsFilePath() else { return .noSpoolPath }
    // Too deeply nested to decode safely: the builder gets nothing and spools the event as unreadable.
    let readable = JSONDepth.exceeds(input) ? Data() : input
    let replies = (try? invocation.dataLayout()).map { ReplyCaptureStore(layout: $0, agent: invocation.agent.agentID) }
    let line = projector.hookLine(readable, event, invocation.agent, now(), born()) { reply in
      replies?.keep(reply, generation: invocation.agent.generation)
    }
    let outcome = SpoolAppender.append(line, to: path)
    return outcome == .appended ? .appended : .notAppended(outcome)
  }

  /// When this process was born: the kernel's start time (`proc_pidinfo`, `PROC_PIDTBSDINFO`), which an `exec` keeps. Claude runs a hook as
  /// `/bin/sh -c '<helper> hook …'`, and `sh` execs a single command, so this is when Claude started the hook: in one batch with the owner's own
  /// hooks of the same event, however late this process got to run on a loaded Mac (lane-mark8 item 1). nil when it can't be read.
  public static func ownBirth() -> Date? {
    LiveProcessTable().record(of: getpid()).map { Date(timeIntervalSince1970: Double($0.identity.startMicroseconds) / 1_000_000) }
  }
}
