import CommandOSShell
import Darwin
import Foundation

/// What a run checks in its CLI's process tree (PP8 #6, plan §4.4 Working folder and Processes).
/// Codex prints no init, so its working folder is checked on the process itself right after spawn,
/// while it is still suspended; and a descendant that is a turned-off tool is killed.
public struct AuditProcessRules: Equatable, Sendable {
  /// The root's working folder right after spawn, as the kernel spells it (`realpath`); nil: not
  /// checked.
  public let workingDirectory: String?
  /// A descendant whose executable path contains one of these is killed. Only the executable: an
  /// audit's own `rg Chrome` mentions a name without running it.
  public let bannedExecutableParts: [String]
  /// A descendant that runs the CLI's own executable with one of these as its first argument
  /// (`codex app-server`) is killed.
  public let bannedSubcommands: [String]

  public static let none = AuditProcessRules(workingDirectory: nil, bannedExecutableParts: [], bannedSubcommands: [])

  /// Banned processes are looked for again while the run goes on (`AuditProcessWatch.recheck`).
  var needsRechecks: Bool { !bannedExecutableParts.isEmpty || !bannedSubcommands.isEmpty }

  public init(workingDirectory: String?, bannedExecutableParts: [String], bannedSubcommands: [String]) {
    self.workingDirectory = workingDirectory
    self.bannedExecutableParts = bannedExecutableParts
    self.bannedSubcommands = bannedSubcommands
  }
}

/// Why the process watch stopped an audit. Both are fence breaches.
public enum AuditProcessViolation: Equatable, Sendable, AuditViolation {
  /// The root started in another folder than the copy (what the kernel reported).
  case workingDirectory(String)
  /// A banned process ran in the tree (its executable, and the subcommand when that is why).
  case bannedProcess(String)
  /// The root's own executable could not be read, so the subcommand rule could not apply.
  case rootExecutableUnreadable

  /// What `workingDirectory` carries when the folder could not be read.
  public static let unreadable = "an unreadable folder"

  public var isFenceBreach: Bool { true }

  public var message: String {
    switch self {
    case .workingDirectory(let folder): "the CLI started in \(folder), not in the copy"
    case .bannedProcess(let process): "the audit started a process it may not run (\(process))"
    case .rootExecutableUnreadable: "Corc could not read which program the CLI runs, so it could not check its processes"
    }
  }
}

/// What the watch reads of a process. Each read fails safe: what can't be read is nil.
struct ProcessInspector: Sendable {
  var identity: @Sendable (Int32) -> ProcessStartIdentity?
  var workingDirectory: @Sendable (Int32) -> String?
  var executablePath: @Sendable (Int32) -> String?
  var arguments: @Sendable (Int32) -> [String]?

  static let live = ProcessInspector(
    identity: { ProcessStartIdentity.read(pid: $0) },
    workingDirectory: { RunProcessReaper.workingFolder(of: $0) },
    executablePath: executablePath(of:),
    arguments: arguments(of:))

  /// `PROC_PIDPATHINFO_MAXSIZE` (a macro Swift does not import).
  static let pathBufferSize = 4 * Int(MAXPATHLEN)

  /// `proc_pidpath`: the executable's real path.
  static func executablePath(of pid: Int32) -> String? {
    guard pid > 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: pathBufferSize)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
  }

  /// `KERN_PROCARGS2`: readable for every process of this user, OS binaries included (only their
  /// environment is hidden).
  static func arguments(of pid: Int32) -> [String]? {
    guard pid > 0 else { return nil }
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
    return buffer.withUnsafeBytes { arguments(fromProcessArguments: UnsafeRawBufferPointer(rebasing: $0.prefix(size))) }
  }

  /// The `argc` arguments after the exec path and its NUL padding; nil when the buffer has another
  /// shape.
  static func arguments(fromProcessArguments bytes: UnsafeRawBufferPointer) -> [String]? {
    guard bytes.count >= MemoryLayout<Int32>.size else { return nil }
    let argc = Int(bytes.loadUnaligned(as: Int32.self))
    guard argc >= 0, argc < bytes.count else { return nil }
    var index = MemoryLayout<Int32>.size
    func string() -> String? {
      guard let end = bytes[index...].firstIndex(of: 0) else { return nil }
      defer { index = end + 1 }
      return String(decoding: UnsafeRawBufferPointer(rebasing: bytes[index..<end]), as: UTF8.self)
    }
    guard string() != nil else { return nil }
    while index < bytes.count, bytes[index] == 0 { index += 1 }
    var arguments: [String] = []
    for _ in 0..<argc {
      guard index < bytes.count, let argument = string() else { return nil }
      arguments.append(argument)
    }
    return arguments
  }
}

/// Applies `AuditProcessRules` to one run: `started` with the root while it is still suspended,
/// `recorded` with each batch of descendants the tree watch records. A process can exec another
/// binary in the same pid after it was recorded — Codex's `sandbox-exec` wrapper execs the real
/// command — so while banned processes are looked for, every recorded descendant still present is
/// judged again every `recheckInterval` until `finish`. The first violation is kept and `kill` is
/// called once (a SIGKILL to the whole tree, `BoundedProcessControl.kill`); after it, nothing more is
/// judged. `started` and `recorded` come on the run's thread, re-checks on the watch's own queue.
///
/// Honest limit: a process that execs a banned binary and exits between two looks is not seen.
final class AuditProcessWatch: @unchecked Sendable {
  /// As often as `BoundedProcess`'s own tree watch looks.
  static let recheckInterval: TimeInterval = 0.1

  private let rules: AuditProcessRules
  private let kill: @Sendable () -> Void
  private let inspector: ProcessInspector
  /// nil: no timer (tests call `recheck` themselves).
  private let recheckInterval: TimeInterval?
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "commandos.audit-process-watch")
  private var rootExecutable: String?
  private var watched: [ProcessStartIdentity] = []
  private var storedViolation: AuditProcessViolation?
  private var timer: DispatchSourceTimer?
  private var isFinished = false

  init(
    rules: AuditProcessRules, kill: @escaping @Sendable () -> Void, inspector: ProcessInspector = .live,
    recheckInterval: TimeInterval? = nil
  ) {
    self.rules = rules
    self.kill = kill
    self.inspector = inspector
    self.recheckInterval = recheckInterval
  }

  deinit {
    timer?.cancel()
  }

  var violation: AuditProcessViolation? { lock.withLock { storedViolation } }

  func started(_ root: ProcessStartIdentity) {
    guard rules != .none else { return }
    let executable = inspector.executablePath(root.pid)
    lock.withLock { rootExecutable = executable }
    startRechecks()
    if let expected = rules.workingDirectory {
      let folder = inspector.workingDirectory(root.pid)
      guard folder == expected else { return stop(.workingDirectory(folder ?? AuditProcessViolation.unreadable)) }
    }
    // The subcommand rule compares with the root's own executable: unread, it would be off with no
    // sign (review LOW-6). Fail closed instead.
    if executable == nil, !rules.bannedSubcommands.isEmpty { stop(.rootExecutableUnreadable) }
  }

  func recorded(_ descendants: [ProcessStartIdentity]) {
    guard rules.needsRechecks, violation == nil else { return }
    lock.withLock { watched += descendants }
    judge(descendants)
  }

  /// Judges every recorded descendant again; drops the ones that are gone.
  func recheck() {
    guard violation == nil else { return }
    let present = lock.withLock { () -> [ProcessStartIdentity] in
      watched = watched.filter { recorded in inspector.identity(recorded.pid).map(recorded.isSameProcess) ?? false }
      return watched
    }
    judge(present)
  }

  /// Ends the re-checks: the run is over.
  func finish() {
    lock.withLock {
      isFinished = true
      timer?.cancel()
      timer = nil
    }
  }

  private func judge(_ processes: [ProcessStartIdentity]) {
    let root = lock.withLock { rootExecutable }
    for process in processes {
      guard let found = banned(process, rootExecutable: root) else { continue }
      stop(.bannedProcess(found))
      return
    }
  }

  private func startRechecks() {
    guard rules.needsRechecks, let interval = recheckInterval else { return }
    lock.withLock {
      guard !isFinished, timer == nil else { return }
      let timer = DispatchSource.makeTimerSource(queue: queue)
      timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(20))
      timer.setEventHandler { [weak self] in self?.recheck() }
      timer.resume()
      self.timer = timer
    }
  }

  /// What makes `process` banned, read only while it is still the recorded process.
  private func banned(_ process: ProcessStartIdentity, rootExecutable: String?) -> String? {
    guard let path = inspector.executablePath(process.pid) else { return nil }
    let arguments = inspector.arguments(process.pid) ?? []
    guard let live = inspector.identity(process.pid), live.isSameProcess(as: process) else { return nil }
    if rules.bannedExecutableParts.contains(where: { path.contains($0) }) { return path }
    guard path == rootExecutable, arguments.count > 1, rules.bannedSubcommands.contains(arguments[1]) else {
      return nil
    }
    return "\(path) \(arguments[1])"
  }

  private func stop(_ violation: AuditProcessViolation) {
    let isFirst = lock.withLock { () -> Bool in
      guard storedViolation == nil else { return false }
      storedViolation = violation
      timer?.cancel()
      timer = nil
      return true
    }
    if isFirst { kill() }
  }
}

extension AuditAttestation {
  /// The process rules the run applies: none for Claude (its init attests the working folder, and
  /// its children stay in its group — PB0 A5); Codex's own.
  public var processRules: AuditProcessRules {
    switch self {
    case .claudeInit: .none
    case .codexEvents(let expectation): expectation.processRules
    }
  }
}
