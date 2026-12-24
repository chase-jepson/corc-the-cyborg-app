import CommandOSShell
import Foundation

/// What a probe process produced. The parsers read `stdout`; the store maps the rest to failures.
public struct ProbeRunResult: Sendable, Equatable {
  public let stdout: Data
  /// For diagnostics only, capped at `ProcessProbeRunner.stderrLimit` bytes.
  public let stderr: String
  /// nil when the process could not start.
  public let exitStatus: Int32?
  /// No answer before the deadline; the child was stopped.
  public let timedOut: Bool
  /// The child's pid (0 if it never started) — lets tests prove it was reaped.
  public let processID: Int32

  public var launchFailed: Bool { exitStatus == nil }
}

public protocol ProbeRunning: Sendable {
  func run(_ command: ProbeCommand) async -> ProbeRunResult
}

/// Runs one probe with hard bounds — the only place UsageCore starts a process. It delegates the
/// spawn, the deadline loop, the group kill and the reap to CommandOSShell's `BoundedProcess`, and
/// adds the probe's own rule: the request is written, stdin stays open until the answer arrives,
/// then stdin closes so the CLI exits. At the deadline stdin closes and the probe's whole process
/// group (and any descendant that left it) gets SIGTERM, then SIGKILL. Anything the probe left
/// running is killed too, and the child is always reaped, so no zombie and no orphan is left.
/// Output is capped; stderr is truncated.
///
/// Cancelling the calling task ("Turn usage off") stops the probe the same way within one poll
/// (≤ 50 ms) plus the kill grace, and a probe cancelled before it starts never spawns. A cancelled
/// run reads as timed out (or never started); callers that cancel drop its result.
public struct ProcessProbeRunner: ProbeRunning {
  public static let stdoutLimit = 1_024 * 1_024
  public static let stderrLimit = 4 * 1_024
  /// After the answer, how long the CLI gets to exit on its own before it is stopped.
  public let exitGrace: TimeInterval
  /// Between SIGTERM and SIGKILL.
  public let killGrace: TimeInterval
  /// Seconds on the clock the probe deadlines run on. It stops while the Mac sleeps, so a probe
  /// caught by system sleep is not "timed out" at wake (which would back off 5 min, "no answer").
  let uptime: @Sendable () -> TimeInterval

  public init(exitGrace: TimeInterval = 3, killGrace: TimeInterval = 1) {
    self.init(exitGrace: exitGrace, killGrace: killGrace, uptime: BoundedProcess.awakeUptime)
  }

  init(exitGrace: TimeInterval = 3, killGrace: TimeInterval = 1, uptime: @escaping @Sendable () -> TimeInterval) {
    self.exitGrace = exitGrace
    self.killGrace = killGrace
    self.uptime = uptime
  }

  public func run(_ command: ProbeCommand) async -> ProbeRunResult {
    let exitGrace = exitGrace
    let answered = AnswerLatch()
    let hooks = BoundedProcessHooks(didReadStdout: { stdout in
      guard !answered.isSet, command.isAnswered(stdout) else { return .proceed }
      answered.set()
      return .finish(within: exitGrace)
    })
    let result = await BoundedProcess(uptime: uptime).run(spec(for: command), hooks: hooks)
    return ProbeRunResult(
      stdout: result.stdout,
      stderr: String(decoding: result.stderr, as: UTF8.self),
      exitStatus: result.exitStatus,
      timedOut: !answered.isSet && result.wasStopped,
      processID: result.processID)
  }

  private func spec(for command: ProbeCommand) -> BoundedProcessSpec {
    BoundedProcessSpec(
      executableURL: command.executableURL, arguments: command.arguments, environment: command.environment,
      workingDirectory: command.workingDirectory, standardInput: command.standardInput, inputEnd: .onFinish,
      timeout: command.timeout, killGrace: killGrace, stdoutLimit: Self.stdoutLimit, stderrLimit: Self.stderrLimit)
  }
}

/// Set once from the run's thread when the answer arrives; read after the run.
private final class AnswerLatch: @unchecked Sendable {
  private let lock = NSLock()
  private var answered = false

  var isSet: Bool { lock.withLock { answered } }
  func set() { lock.withLock { answered = true } }
}
