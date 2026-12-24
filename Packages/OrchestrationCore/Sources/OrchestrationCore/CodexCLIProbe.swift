import CommandOSShell
import Darwin
import Foundation

/// Which Codex launches take `--no-daemon` on the CLI installed right now.
public struct CodexCLIOptions: Sendable, Equatable {
  /// `codex --help` lists it.
  public let launchOffersNoDaemon: Bool
  /// `codex resume --help` lists it.
  public let resumeOffersNoDaemon: Bool

  public init(launchOffersNoDaemon: Bool, resumeOffersNoDaemon: Bool) {
    self.launchOffersNoDaemon = launchOffersNoDaemon
    self.resumeOffersNoDaemon = resumeOffersNoDaemon
  }
}

/// Asks the installed Codex CLI whether it takes `--no-daemon` (`codex --help` and
/// `codex resume --help`, ~10 ms each). Codex updates itself while the app runs (0.156.1 → 0.157.1 on
/// 2026-09-27 added the shared background server), so the answer is cached per installed binary — its
/// real path and modification date. A definite answer lasts as long as that binary; a failed probe
/// (e.g. a slow first run after an update) lasts only `failedProbeRetryInterval`, then it is asked
/// again — never on every launch, never for good. `warm` asks at app start, off the main thread, so a launch normally finds the answer
/// ready. Every read is bounded: a CLI (or a wrapper script) that never finishes is stopped.
public final class CodexCLIProbe: @unchecked Sendable {
  private struct BinaryKey: Hashable {
    let path: String
    let modified: Date?
  }

  private enum Answer {
    case known(CodexCLIOptions)
    case failed(at: Date)
  }

  /// How long a failed probe stands before the binary is asked again.
  public static let failedProbeRetryInterval: TimeInterval = 60

  /// A healthy `codex --help` returns in milliseconds.
  public static let defaultTimeout: TimeInterval = 3
  private let timeout: TimeInterval
  private let now: @Sendable () -> Date
  /// The CLI's environment; nil: this app's own, inherited.
  private let environment: [String: String]?
  private let lock = NSLock()
  private var answers: [BinaryKey: Answer] = [:]

  /// `environment`: what the CLI runs with — the App passes its own environment through
  /// `AgentToolchain.codexCheckEnvironment`, so a Debug run's test home reaches `--help` too (CX0, A9); nil
  /// inherits this app's.
  public init(
    timeout: TimeInterval = CodexCLIProbe.defaultTimeout, now: @escaping @Sendable () -> Date = Date.init,
    environment: [String: String]? = nil
  ) {
    self.timeout = timeout
    self.now = now
    self.environment = environment
  }

  /// Probe `executablePath` in the background now, so the first launch does not wait for it.
  public func warm(executablePath: String) {
    guard !executablePath.isEmpty else { return }
    DispatchQueue.global(qos: .utility).async { [self] in
      _ = options(executablePath: executablePath)
    }
  }

  /// The installed CLI's options, or nil when they could not be read (the launch then passes no
  /// `--no-daemon` and says so).
  public func options(executablePath: String) -> CodexCLIOptions? {
    let key = Self.key(for: executablePath)
    switch lock.withLock({ answers[key] }) {
    case .known(let options)?: return options
    case .failed(let at)? where now().timeIntervalSince(at) < Self.failedProbeRetryInterval: return nil
    default: break
    }
    let probed = Self.probe(executablePath: key.path, environment: environment, timeout: timeout)
    let answer = probed.map(Answer.known) ?? .failed(at: now())
    lock.withLock { answers[key] = answer }
    return probed
  }

  private static func probe(
    executablePath: String, environment: [String: String]?, timeout: TimeInterval
  ) -> CodexCLIOptions? {
    let deadline = Date().addingTimeInterval(timeout)
    let help = { (arguments: [String]) in
      helpText(executablePath: executablePath, arguments: arguments, environment: environment, deadline: deadline)
    }
    guard let launchHelp = help(["--help"]), let resumeHelp = help(["resume", "--help"]) else { return nil }
    return CodexCLIOptions(
      launchOffersNoDaemon: CodexCLIHelp.offersNoDaemon(helpText: launchHelp),
      resumeOffersNoDaemon: CodexCLIHelp.offersNoDaemon(helpText: resumeHelp))
  }

  private static func key(for executablePath: String) -> BinaryKey {
    let path = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath().path
    let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    return BinaryKey(path: path, modified: modified)
  }

  /// The command's output, or nil when it could not run, did not finish by `deadline`, or failed.
  private static func helpText(
    executablePath: String, arguments: [String], environment: [String: String]?, deadline: Date
  ) -> String? {
    #if DEBUG
      do {
        try ChildStartCheck.run(executable: executablePath, workingFolder: FileManager.default.currentDirectoryPath)
      } catch {
        NSLog("Corc: \(error.localizedDescription)")
        return nil
      }
    #endif
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executablePath)
    process.arguments = arguments
    if let environment { process.environment = environment }
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      NSLog("Corc: couldn't ask Codex for its options: \(error.localizedDescription)")
      return nil
    }
    let command = arguments.joined(separator: " ")
    guard let data = readToEnd(output.fileHandleForReading.fileDescriptor, deadline: deadline) else {
      process.terminate()
      NSLog("Corc: codex \(command) didn't finish in time")
      return nil
    }
    let exited = waitForExit(process, deadline: deadline)
    guard exited, process.terminationReason == .exit, process.terminationStatus == 0 else {
      if !exited { process.terminate() }
      NSLog("Corc: codex \(command) didn't finish normally")
      return nil
    }
    return String(decoding: data, as: UTF8.self)
  }

  /// Reads `fd` to end of file, or nil when `deadline` passes first. Never blocks past `deadline`,
  /// even when a leftover child process keeps the pipe open.
  private static func readToEnd(_ fd: Int32, deadline: Date) -> Data? {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 16 * 1_024)
    while true {
      let remaining = deadline.timeIntervalSinceNow
      guard remaining > 0 else { return nil }
      var pollFD = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pollFD, 1, Int32(max(1, min(remaining, 1) * 1_000)))
      if ready < 0, errno == EINTR { continue }
      guard ready >= 0 else { return nil }
      if ready == 0 { continue }
      let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { return nil }
      if count == 0 { return data }
      data.append(contentsOf: buffer[0..<count])
    }
  }

  private static func waitForExit(_ process: Process, deadline: Date) -> Bool {
    while process.isRunning {
      guard Date() < deadline else { return false }
      usleep(5_000)
    }
    return true
  }
}
