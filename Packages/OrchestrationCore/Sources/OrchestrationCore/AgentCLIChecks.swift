import CommandOSShell
import Foundation

/// No-spend checks of the installed agent CLIs that an automation launch depends on (core-three plan
/// §3.6, §3.11): the exact version (`<cli> --version`; writes run only on an allowed one, A17) and, for
/// Codex, whether the `notice.*` keys parse (`codex -c … mcp list`, which reads the config and starts no
/// server and no model). Neither calls a model.
///
/// Answers are cached per binary — its real path and modification date — so a CLI that updates itself
/// is asked again; a failed check is asked again after `failedCheckRetryInterval`. A launch reads the
/// version with `launchVersion`: off the main thread the answer now (K1), on it only the cache
/// (`cached…`), which starts a background check on a miss. An unknown answer is "no" (writes off, no
/// notice keys) — fail closed.
public final class AgentCLIChecks: @unchecked Sendable {
  /// What a check ran: the exit status (nil when it was stopped or never started) and its output.
  public typealias Runner = @Sendable (_ executable: String, _ arguments: [String], _ environment: [String: String]) -> (
    exitStatus: Int32?, output: String
  )

  public static let failedCheckRetryInterval: TimeInterval = 60
  public static let timeout: TimeInterval = 10

  private struct Key: Hashable {
    let check: String
    let path: String
    let modified: Date?

    /// `binary`'s real path and modification date: an update in place is another binary.
    init(check: String, binary: String) {
      self.check = check
      path = URL(fileURLWithPath: binary).resolvingSymlinksInPath().path
      modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
  }

  private enum Answer {
    case known(String?)
    case failed(at: Date)
    case running
  }

  private let run: Runner
  private let now: @Sendable () -> Date
  private let lock = NSLock()
  private var answers: [Key: Answer] = [:]

  public init(run: @escaping Runner = AgentCLIChecks.boundedRun, now: @escaping @Sendable () -> Date = Date.init) {
    self.run = run
    self.now = now
  }

  // MARK: Version

  /// The CLI's `--version` line (`2.1.293 (Claude Code)`, `codex-cli 0.157.1`), or nil when it could not
  /// be read. Blocks while the CLI runs: never on the main thread.
  public func version(executablePath: String, environment: [String: String]) -> String? {
    answer(Key(check: "version", binary: executablePath)) { [run] in
      let result = run(executablePath, ["--version"], environment)
      guard result.exitStatus == 0 else { return .failure }
      let line = result.output.split(whereSeparator: \.isNewline).first.map(String.init)
      return line.map(Outcome.value) ?? .failure
    }
  }

  /// The cached `--version` line; nil when there is none yet, and then a check starts in the background
  /// (`environment` is read there, never here: the login environment may not have answered yet).
  public func cachedVersion(executablePath: String, environment: @escaping @Sendable () -> [String: String]) -> String? {
    cached(Key(check: "version", binary: executablePath)) { [weak self] in
      _ = self?.version(executablePath: executablePath, environment: environment())
    }
  }

  /// The `--version` line one launch decision reads (K1). `mayWait` (off the main thread): the answer now — the cache
  /// while the binary is the one checked, else a check run here, bounded by `timeout`. Claude rewrites its own binary,
  /// at the same version too, and a check takes milliseconds: a miss read as "unknown" would launch a pane with no
  /// writes, no message tools and no team hooks for its life, or tell a rotation's fresh session it has no tools while
  /// its launch, a moment later, gets them. A check that fails or times out is nil: writes off (fail closed). Without
  /// `mayWait` (the main thread): the cache, as `cachedVersion`.
  public func launchVersion(
    executablePath: String, mayWait: Bool, environment: @escaping @Sendable () -> [String: String]
  ) -> String? {
    guard mayWait else { return cachedVersion(executablePath: executablePath, environment: environment) }
    return version(executablePath: executablePath, environment: environment())
  }

  // MARK: Codex notices

  /// Whether Codex at `executablePath` parses the notice keys for the account at `codexHome`;
  /// `environment` is the whole run environment (its `CODEX_HOME` is `codexHome`). Blocks while Codex
  /// runs: never on the main thread.
  public func codexNoticesParse(executablePath: String, codexHome: String, environment: [String: String]) -> Bool {
    let key = Key(check: "notices|\(codexHome)", binary: executablePath)
    return answer(key) { [run] in
      let arguments = CodexConfigCheck.arguments(keys: AutomationLaunchArguments.codexNoticeKeys)
      let result = run(executablePath, arguments, environment)
      return CodexConfigCheck.passed(exitStatus: result.exitStatus, output: result.output) ? .value("ok") : .failure
    } != nil
  }

  /// The cached notice answer; false when there is none yet, and then a check starts in the background
  /// (`environment` is read there, never here).
  public func cachedCodexNoticesParse(
    executablePath: String, codexHome: String, environment: @escaping @Sendable () -> [String: String]
  ) -> Bool {
    let key = Key(check: "notices|\(codexHome)", binary: executablePath)
    return cached(key) { [weak self] in
      _ = self?.codexNoticesParse(executablePath: executablePath, codexHome: codexHome, environment: environment())
    } != nil
  }

  // MARK: Cache

  private enum Outcome {
    case value(String)
    case failure
  }

  /// The answer for `key`, running `check` when none is known (or a failed one is old enough).
  private func answer(_ key: Key, check: () -> Outcome) -> String? {
    switch lock.withLock({ answers[key] }) {
    case .known(let value)?: return value
    case .failed(let at)? where now().timeIntervalSince(at) < Self.failedCheckRetryInterval: return nil
    default: break
    }
    switch check() {
    case .value(let value):
      lock.withLock { answers[key] = .known(value) }
      return value
    case .failure:
      lock.withLock { answers[key] = .failed(at: now()) }
      return nil
    }
  }

  /// The known answer for `key` without running anything. On a miss — no check under way and no recent
  /// failure — `refresh` runs on a background queue, once.
  private func cached(_ key: Key, refresh: @escaping @Sendable () -> Void) -> String? {
    let (value, shouldRefresh): (String?, Bool) = lock.withLock {
      switch answers[key] {
      case .known(let value): return (value, false)
      case .running: return (nil, false)
      case .failed(let at) where now().timeIntervalSince(at) < Self.failedCheckRetryInterval: return (nil, false)
      case .failed, nil:
        answers[key] = .running
        return (nil, true)
      }
    }
    if shouldRefresh { DispatchQueue.global(qos: .utility).async(execute: refresh) }
    return value
  }

  // MARK: Running

  /// Runs a check with hard bounds (`BoundedProcess`): its own environment, a deadline, its output
  /// capped. Blocks the calling thread.
  public static let boundedRun: Runner = { executable, arguments, environment in
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: executable), arguments: arguments, environment: environment,
      workingDirectory: URL(fileURLWithPath: "/private/tmp", isDirectory: true), standardInput: Data(),
      inputEnd: .afterInput, timeout: timeout, killGrace: 0.5, stdoutLimit: 64 * 1024, stderrLimit: 64 * 1024)
    let result = BoundedProcess().runBlocking(spec, control: BoundedProcessControl(), hooks: BoundedProcessHooks())
    let output = String(decoding: result.stdout + result.stderr, as: UTF8.self)
    return (result.wasStopped ? nil : result.exitStatus, output)
  }
}

/// Codex's no-spend config check (C0 `config-parse-checks.txt`): `codex -c <key>=true … mcp list`
/// loads the configuration with the keys and lists servers without starting them. A key Codex can't
/// load prints "Error: failed to load …" — sometimes with exit status 0 — so the output decides too.
public enum CodexConfigCheck {
  public static func arguments(keys: [String]) -> [String] {
    keys.flatMap { ["-c", "\($0)=true"] } + ["mcp", "list"]
  }

  public static func passed(exitStatus: Int32?, output: String) -> Bool {
    guard exitStatus == 0 else { return false }
    let lowered = output.lowercased()
    return !lowered.contains("error:") && !lowered.contains("failed to load")
  }
}
