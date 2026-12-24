import CommandOSShell
import Foundation

/// Steps 8–9 for any provider (PP8): one built command in a `BoundedProcess`, watched by the stream
/// watcher its attestation names and by its process rules. Public so a probe harness can run a
/// command it built itself the same way a run does (PP9).
public enum AuditAgentRun {
  /// `didStart` gets the CLI's identity while it is still suspended; `didRecordDescendants` gets each
  /// descendant the tree watch records, as it is recorded (PP3). Both run before the process rules
  /// look, so whatever a rule kills is already on record. `logLimit`: what `agent.log` keeps.
  public static func run(
    _ command: AuditCommand, process: BoundedProcess, control: BoundedProcessControl, logLimit: Int,
    didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async -> AgentRunResult {
    await run(
      command, process: process, control: control, logLimit: logLimit, inspector: .live, didStart: didStart,
      didRecordDescendants: didRecordDescendants)
  }

  static func run(
    _ command: AuditCommand, process: BoundedProcess, control: BoundedProcessControl, logLimit: Int,
    inspector: ProcessInspector, didStart: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void
  ) async -> AgentRunResult {
    let watcher = command.attestation.makeWatcher()
    // A kill from the process rules is a SIGKILL to the whole tree, during a SIGTERM grace too.
    let processes = AuditProcessWatch(
      rules: command.attestation.processRules, kill: { control.kill() }, inspector: inspector,
      recheckInterval: AuditProcessWatch.recheckInterval)
    let log = LineLogBox(limit: logLimit)
    let refusal = AuditModelRefusalWatch(command.attestation)
    var hooks = watcher.hooks(
      didStart: { root in
        didStart(root)
        processes.started(root)
      },
      log: { line in
        log.append(line)
        refusal.observe(line)
      })
    hooks.didRecordDescendants = { descendants in
      didRecordDescendants(descendants)
      processes.recorded(descendants)
    }
    let result = await process.run(command.processSpec, control: control, hooks: hooks)
    processes.finish()
    // A process-rule kill comes first: the stream watcher may then see the cut-off output.
    return AgentRunResult(
      identity: result.identity, termination: result.termination, stop: result.stop,
      violation: processes.violation ?? watcher.auditViolation, result: watcher.finalResult(), log: log.contents,
      refusedModel: refusal.refusedModel)
  }
}

extension AuditAttestation {
  /// A fresh watcher for one run of the command.
  public func makeWatcher() -> any AuditStreamWatching {
    switch self {
    case .claudeInit(let expectation): ClaudeStreamWatcher(expectation: expectation)
    case .codexEvents(let expectation): CodexStreamWatcher(expectation: expectation)
    }
  }
}
