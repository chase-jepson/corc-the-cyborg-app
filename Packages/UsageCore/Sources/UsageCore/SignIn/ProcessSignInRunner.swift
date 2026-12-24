import CommandOSShell
import Foundation

/// How one sign-in check's process ended — what the parsers read.
public struct SignInRunResult: Sendable, Equatable {
  /// The code the CLI exited with on its own. nil when it never started, was stopped (the time limit,
  /// a quit) or ended by a signal: then nothing it printed counts.
  public let exitCode: Int32?
  public let stdout: Data
  /// Capped at `ProcessSignInRunner.stderrLimit` bytes. Codex answers here.
  public let stderr: Data
  /// The child's pid (0 if it never started) — lets tests prove it was killed and reaped.
  public let processID: Int32
  /// The child was still running when the run had to stop it.
  public let wasStopped: Bool

  public init(exitCode: Int32?, stdout: Data, stderr: Data, processID: Int32 = 0, wasStopped: Bool = false) {
    self.exitCode = exitCode
    self.stdout = stdout
    self.stderr = stderr
    self.processID = processID
    self.wasStopped = wasStopped
  }
}

public protocol SignInRunning: Sendable {
  func run(_ command: SignInCommand) async -> SignInRunResult
}

/// Runs one sign-in check with hard bounds, through CommandOSShell's `BoundedProcess` — the same spawn,
/// deadline, group kill and reap as the usage probes (`ProcessProbeRunner`). Stdin closes at once, so a
/// CLI that waits for input exits instead. At the deadline the check's whole process group (and any
/// descendant that left it) gets SIGTERM, then SIGKILL, and the child is always reaped. Cancelling the
/// calling task stops it the same way; a check cancelled before it starts never spawns.
public struct ProcessSignInRunner: SignInRunning {
  public static let stdoutLimit = 64 * 1_024
  public static let stderrLimit = 4 * 1_024
  /// Between SIGTERM and SIGKILL.
  public let killGrace: TimeInterval
  /// The clock the deadline runs on. It stops while the Mac sleeps, so a check caught by sleep is not
  /// timed out at wake.
  let uptime: @Sendable () -> TimeInterval

  public init(killGrace: TimeInterval = 1) {
    self.init(killGrace: killGrace, uptime: BoundedProcess.awakeUptime)
  }

  init(killGrace: TimeInterval = 1, uptime: @escaping @Sendable () -> TimeInterval) {
    self.killGrace = killGrace
    self.uptime = uptime
  }

  public func run(_ command: SignInCommand) async -> SignInRunResult {
    let result = await BoundedProcess(uptime: uptime).run(
      BoundedProcessSpec(
        executableURL: command.executableURL, arguments: command.arguments, environment: command.environment,
        workingDirectory: command.workingDirectory, standardInput: Data(), inputEnd: .afterInput,
        timeout: command.timeout, killGrace: killGrace, stdoutLimit: Self.stdoutLimit,
        stderrLimit: Self.stderrLimit))
    return SignInRunResult(
      exitCode: Self.exitCode(result), stdout: result.stdout, stderr: result.stderr,
      processID: result.processID, wasStopped: result.wasStopped)
  }

  /// Only a code the child exited with on its own: a signal number is not an exit code (SIGHUP is 1, the
  /// code that means "signed out").
  static func exitCode(_ result: BoundedProcessResult) -> Int32? {
    guard !result.wasStopped, case .exited(let code) = result.termination else { return nil }
    return code
  }
}
