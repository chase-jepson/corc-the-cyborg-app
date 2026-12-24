import CommandOSShell
import Foundation
import PlaybookRunner

/// The Claude leg (plan §4.5, MUST-2; item 2): P0's zero-tool form on Haiku, Corc's rules as
/// `--system-prompt` (P0 C9), the message on stdin, then EOF, from the empty work folder, with the audit's
/// environment strip (no billing variable, so the plan answers, never an API key; `CLAUDE_CONFIG_DIR`
/// only for a non-default account). The stream's init must pass `ClaudeInitAttestation` before any
/// reply line is read (`ClaudeStreamWatcher`): a mismatch, or any tool call, kills the run. This
/// structure, not any prompt wording, keeps a question from making Corc act (LOW-11).
enum CorcClaudeLeg {
  static let model = "haiku"

  /// P0's pinned argv (row C9, Claude Code 2.1.310), in its order. `--tools ""` is load-bearing: under
  /// `--restricted` alone 21 tools load (P0 C2). The settings object is the audit's.
  static var arguments: [String] {
    [
      "-p", "--model", model, "--output-format", "stream-json", "--verbose", "--restricted",
      "--no-session-persistence", "--strict-mcp-config", "--no-chrome", "--permission-mode", "dontAsk",
      "--max-turns", "1", "--tools", "", "--settings", ClaudeAuditCommand.settings, "--system-prompt", CorcPrompt.rules,
    ]
  }

  /// What the init must show: no tools, a Haiku model, the work folder, no MCP server, built-in plugins
  /// only, `dontAsk`, API key source `none`; any readable CLI version (Chase's any-version ruling).
  static func expectation(work: URL) -> ClaudeInitExpectation {
    .anyVersion(model: model, tools: [], workingDirectory: work.path)
  }

  /// The audit's strip, then `GIT_CEILING_DIRECTORIES` at Corc's own folder (review MUST-1).
  static func environment(
    for account: CorcAccount, places: CorcPlaces, work: CorcWorkFolder.Prepared
  ) throws(AuditCommandError) -> [String: String] {
    try AuditEnvironment.claude(
      base: places.baseEnvironment, configHome: account.configHome, defaultConfigHome: places.defaultClaudeConfigHome,
      launchDirectory: work.work
    ).merging([CorcWorkFolder.gitCeilingVariable: work.gitCeiling]) { _, ceiling in ceiling }
  }

  static func run(
    _ account: CorcAccount, message: String, work prepared: CorcWorkFolder.Prepared, places: CorcPlaces,
    limits: CorcCallLimits, control: BoundedProcessControl, process: BoundedProcess
  ) async -> CorcLegOutcome {
    guard account.executablePath.hasPrefix("/"),
      let environment = try? environment(for: account, places: places, work: prepared)
    else { return .failed }
    let work = prepared.work
    let watcher = ClaudeStreamWatcher(expectation: expectation(work: work))
    let lines = CorcClaudeLines()
    let budget = CorcOutputBudget(limit: limits.outputLimit)
    var hooks = watcher.hooks(didStart: { _ in }, log: { lines.observe($0) })
    let watch = hooks.didReadLine
    hooks.didReadLine = { line in budget.take(line) ? (watch?(line) ?? .kill) : .kill }
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: account.executablePath), arguments: arguments, environment: environment,
      workingDirectory: work, standardInput: Data(message.utf8), inputEnd: .afterInput,
      timeout: limits.claudeTimeLimit, killGrace: limits.killGrace, stdoutLimit: CorcCallLimits.keptStdout,
      stderrLimit: CorcCallLimits.keptStderr)
    let result = await process.run(spec, control: control, hooks: hooks)
    return outcome(result, watcher: watcher, lines: lines, budget: budget)
  }

  /// P0's reader rules: `is_error`, never `subtype` (signed out ends `success` + `is_error: true`).
  static func outcome(
    _ result: BoundedProcessResult, watcher: ClaudeStreamWatcher, lines: CorcClaudeLines, budget: CorcOutputBudget
  ) -> CorcLegOutcome {
    guard !result.launchFailed, !budget.isOver, watcher.violation == nil, watcher.isAttested else { return .failed }
    let final = watcher.result
    if final?.isError == true, lines.isSignedOut || final?.report?.hasPrefix(signedOutPrefix) == true {
      return .signedOut
    }
    guard result.stop == nil, result.termination == .exited(0), let final, !final.isError,
      let report = final.report
    else { return .failed }
    return .reply(report)
  }

  /// What `claude -p` says signed out (P0 C10): "Not logged in · Please run /login".
  static let signedOutPrefix = "Not logged in"
}

/// Reads one thing from Claude's lines besides what the watcher keeps: whether an assistant message
/// says the sign-in failed (P0 C10: `"error": "authentication_failed"`). It keeps no line: a
/// `rate_limit_event` carries the account's usage and is never logged raw.
final class CorcClaudeLines: @unchecked Sendable {
  static let signedOutError = "authentication_failed"

  private let lock = NSLock()
  private var signedOut = false

  func observe(_ line: Data) {
    guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
      event["type"] as? String == "assistant", event["error"] as? String == Self.signedOutError
    else { return }
    lock.withLock { signedOut = true }
  }

  var isSignedOut: Bool { lock.withLock { signedOut } }
}
