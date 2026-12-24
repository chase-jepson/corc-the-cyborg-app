import Darwin
import Foundation

/// What to run, what to send, and its bounds (plan §3.4, A6).
public struct BoundedProcessSpec: Sendable {
  /// When stdin gets its EOF.
  public enum InputEnd: Sendable, Equatable {
    /// Right after the last byte. An audit CLI starts its turn only at EOF (PB0 V5).
    case afterInput
    /// Held open after the last byte until a hook returns `.finish` or the run ends. A usage probe
    /// answers first, then exits on EOF.
    case onFinish
  }

  public let executableURL: URL
  public let arguments: [String]
  /// The whole child environment: nothing is inherited from this app.
  public let environment: [String: String]
  public let workingDirectory: URL
  /// Written without blocking, inside the deadline loop — never in argv, where `ps` would show it.
  public let standardInput: Data
  public let inputEnd: InputEnd
  /// On `BoundedProcess`'s clock, which stops while the Mac sleeps.
  public let timeout: TimeInterval
  /// Between SIGTERM and SIGKILL when the run stops a child that is still running.
  public let killGrace: TimeInterval
  /// Stdout kept in `BoundedProcessResult.stdout` (the head). The line hook still sees every line.
  public let stdoutLimit: Int
  /// Stderr kept, for diagnostics only (the head).
  public let stderrLimit: Int

  public init(
    executableURL: URL, arguments: [String], environment: [String: String], workingDirectory: URL,
    standardInput: Data, inputEnd: InputEnd, timeout: TimeInterval, killGrace: TimeInterval,
    stdoutLimit: Int, stderrLimit: Int
  ) {
    self.executableURL = executableURL
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.standardInput = standardInput
    self.inputEnd = inputEnd
    self.timeout = timeout
    self.killGrace = killGrace
    self.stdoutLimit = stdoutLimit
    self.stderrLimit = stderrLimit
  }
}

/// What a hook wants after it has seen new output.
public enum BoundedProcessDecision: Sendable, Equatable {
  case proceed
  /// Close stdin, then give the child this long to exit on its own before it is stopped.
  case finish(within: TimeInterval)
  /// SIGKILL the whole tree now, with no SIGTERM grace: something it printed must not go on (an
  /// attestation mismatch).
  case kill
}

/// Called on the run's own thread, in order: `didStart` once, while the child is still suspended —
/// it has run no instruction, so a stop or kill asked for from `didStart` (a hook that could not
/// record the child) ends it by SIGKILL before it ever runs; then, each time
/// new stdout arrives, `didReadLine` for every complete line (no newline) and `didReadStdout` with
/// the kept stdout head, and each time the tree watch records new descendants,
/// `didRecordDescendants`; then `willReap` once. The last unterminated line reaches `didReadLine`
/// when the output ends.
public struct BoundedProcessHooks: Sendable {
  public var didStart: @Sendable (ProcessStartIdentity) -> Void
  public var didReadLine: (@Sendable (Data) -> BoundedProcessDecision)?
  public var didReadStdout: (@Sendable (Data) -> BoundedProcessDecision)?
  /// Descendants the tree watch just recorded — each one once, with its start time and the group it
  /// was in when seen — so the caller can put them on record before a crash could lose them (PP3).
  /// Never called with an empty list, and never after the final SIGKILL: the last look before the
  /// reap kills what it finds and reports nothing.
  public var didRecordDescendants: @Sendable ([ProcessStartIdentity]) -> Void
  /// The child has exited but is not reaped yet: a zombie that still holds its pid, so nothing the
  /// hook finds under that pid can belong to another process. For cleanup a killed child could not
  /// do itself (Claude's messaging socket).
  public var willReap: @Sendable (ProcessStartIdentity) -> Void

  public init(
    didStart: @escaping @Sendable (ProcessStartIdentity) -> Void = { _ in },
    didReadLine: (@Sendable (Data) -> BoundedProcessDecision)? = nil,
    didReadStdout: (@Sendable (Data) -> BoundedProcessDecision)? = nil,
    didRecordDescendants: @escaping @Sendable ([ProcessStartIdentity]) -> Void = { _ in },
    willReap: @escaping @Sendable (ProcessStartIdentity) -> Void = { _ in }
  ) {
    self.didStart = didStart
    self.didReadLine = didReadLine
    self.didReadStdout = didReadStdout
    self.didRecordDescendants = didRecordDescendants
    self.willReap = willReap
  }
}

/// Stops a run from another thread (Stop, quit, a usage stop). Each run checks it at least every
/// 50 ms.
public final class BoundedProcessControl: @unchecked Sendable {
  private let lock = NSLock()
  private var stopRequested = false
  private var killRequested = false

  public init() {}

  /// SIGTERM to the tree, then SIGKILL after the spec's `killGrace`.
  public func stop() { lock.withLock { stopRequested = true } }
  /// SIGKILL to the tree now, also during a SIGTERM grace already under way.
  public func kill() {
    lock.withLock {
      stopRequested = true
      killRequested = true
    }
  }

  var isStopRequested: Bool { lock.withLock { stopRequested } }
  var isKillRequested: Bool { lock.withLock { killRequested } }
}

/// Why the runner had to signal a child that was still running.
public enum BoundedProcessStop: Sendable, Equatable {
  case deadline
  case stopRequested
  case killRequested
  case hookKilled
}

public enum BoundedProcessTermination: Sendable, Equatable {
  case exited(Int32)
  case signaled(Int32)
}

public struct BoundedProcessResult: Sendable, Equatable {
  /// nil when the child never started.
  public let identity: ProcessStartIdentity?
  /// nil when the child never started.
  public let termination: BoundedProcessTermination?
  /// `posix_spawn`'s error when the child could not start.
  public let spawnError: Int32?
  /// nil when the child exited on its own.
  public let stop: BoundedProcessStop?
  public let stdout: Data
  public let stderr: Data
  public let standardInputBytesWritten: Int

  public var processID: Int32 { identity?.pid ?? 0 }
  public var launchFailed: Bool { termination == nil }
  public var wasStopped: Bool { stop != nil }

  /// The exit code, or the signal that ended the child — `Process.terminationStatus`'s convention.
  public var exitStatus: Int32? {
    switch termination {
    case .exited(let code): code
    case .signaled(let signal): signal
    case nil: nil
    }
  }

  static func notStarted(spawnError: Int32?) -> BoundedProcessResult {
    BoundedProcessResult(
      identity: nil, termination: nil, spawnError: spawnError, stop: nil, stdout: Data(), stderr: Data(),
      standardInputBytesWritten: 0)
  }
}

/// Runs one child with hard bounds. The child is spawned as the leader of its own process group,
/// with an empty signal mask and default signal handling whatever the spawning thread blocks or
/// this app ignores (a Swift-concurrency or GCD thread blocks SIGTERM, and exec keeps a mask), and
/// with every other descriptor closed. It is spawned suspended and resumed only after `didStart`
/// has returned, so no crash can leave it running before it is on record; the deadline starts at
/// the resume. Stdin is written without blocking inside the deadline loop.
/// Descendants that leave the group (setsid) are recorded with their start times while it runs, and
/// each is handed to `didRecordDescendants` as it is recorded. A stop sends SIGTERM, then SIGKILL, to
/// the group and to each recorded descendant that is still the same process. At the end, SIGKILL
/// sweeps the group and the recorded tree again and again until nothing in them is alive, for at most
/// `killSweepBudget`, and the child is always reaped.
///
/// Honest limit: a descendant that leaves the group AND loses its parent between two 100 ms looks
/// at the tree is never recorded, so a stop cannot reach it. Likewise, a child that a recorded
/// descendant outside the group forks as the kill lands is reached only through that descendant (its
/// children, or the group it leads), so only until the descendant is reaped — by its own parent, or
/// by launchd at once when that parent is gone.
public struct BoundedProcess: Sendable {
  /// After the child exits, how long a grandchild that holds the pipes open is waited for.
  public static let drainGrace: TimeInterval = 0.5
  /// A longer stdout line reaches `didReadLine` cut to this length.
  public static let maximumLineLength = 16 * 1_024 * 1_024
  static let treeRefreshInterval: TimeInterval = 0.1
  /// How long the final sweep goes on while something it signals is still alive. A SIGKILLed process
  /// is gone within a pass or two; only one that keeps forking, or one stuck in the kernel, lasts.
  static let killSweepBudget: TimeInterval = 0.5
  /// Between two passes of the final sweep.
  static let killSweepInterval: TimeInterval = 0.01

  let uptime: @Sendable () -> TimeInterval
  /// Told each time a suspended child is let run. For tests: a resume that a SIGKILL follows within
  /// microseconds leaves no trace a test can read (measured: kqueue and SIGCHLD show none).
  let didResume: @Sendable (ProcessStartIdentity) -> Void
  /// Told after each SIGKILL pass of the final sweep, before it looks for what is still alive. For
  /// tests: a process that joins the group right then is the late fork a single pass would miss.
  let didSweep: @Sendable (ProcessStartIdentity) -> Void

  /// `uptime`: the clock deadlines run on (`awakeUptime` unless a test injects one).
  public init(uptime: @escaping @Sendable () -> TimeInterval = BoundedProcess.awakeUptime) {
    self.init(uptime: uptime, didResume: { _ in })
  }

  init(
    uptime: @escaping @Sendable () -> TimeInterval, didResume: @escaping @Sendable (ProcessStartIdentity) -> Void,
    didSweep: @escaping @Sendable (ProcessStartIdentity) -> Void = { _ in }
  ) {
    self.uptime = uptime
    self.didResume = didResume
    self.didSweep = didSweep
  }

  /// `CLOCK_UPTIME_RAW`: monotonic, and it does not advance while the system sleeps, so a run caught
  /// by sleep is not "timed out" at wake.
  public static func awakeUptime() -> TimeInterval {
    TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
  }

  /// The wall time the Mac last woke from sleep (`kern.waketime`); nil when it has not slept since boot
  /// or the kernel won't say. It is the kernel's own record of the wake: unlike
  /// `NSWorkspace.didWakeNotification`, it waits on no event that may come after the first read at the
  /// wake (review-cx LOW-b).
  public static func lastWake() -> Date? {
    wallTime(sysctl: "kern.waketime")
  }

  /// The wall time a `timeval` sysctl holds (`kern.waketime`, `kern.boottime`); nil when it is zero or
  /// can't be read.
  static func wallTime(sysctl name: String) -> Date? {
    var time = timeval()
    var size = MemoryLayout<timeval>.size
    guard sysctlbyname(name, &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
    return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1_000_000)
  }

  /// Runs on a thread of its own, never a shared pool's: a hung child blocks only this run.
  /// Cancelling the calling task is a `stop()`; a run cancelled before it starts never spawns.
  public func run(
    _ spec: BoundedProcessSpec, control: BoundedProcessControl = BoundedProcessControl(),
    hooks: BoundedProcessHooks = BoundedProcessHooks()
  ) async -> BoundedProcessResult {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        Thread.detachNewThread {
          continuation.resume(returning: runBlocking(spec, control: control, hooks: hooks))
        }
      }
    } onCancel: {
      control.stop()
    }
  }

  /// Blocks the calling thread until the child is gone and reaped.
  public func runBlocking(
    _ spec: BoundedProcessSpec, control: BoundedProcessControl, hooks: BoundedProcessHooks
  ) -> BoundedProcessResult {
    guard !control.isStopRequested else { return .notStarted(spawnError: nil) }
    let child: SpawnedChild
    switch SpawnedChild.spawn(spec) {
    case .failure(let error): return .notStarted(spawnError: error.code)
    case .success(let spawned): child = spawned
    }
    hooks.didStart(child.identity)
    var run = BoundedRun(
      spec: spec, control: control, hooks: hooks, uptime: uptime, didSweep: didSweep, child: child)
    if control.isStopRequested { return run.killUnresumed() }
    child.resume()
    didResume(child.identity)
    run.loop()
    return run.stopAndReap()
  }
}
