import Foundation
import os

/// Resolves the user's real environment. A child process (an agent CLI for WS-B, or `git` for WS-D)
/// must see the SAME environment the user's terminal does — real `PATH`, `HOME`, and the exports from
/// the login shell profile — or git credential helpers, SSH keys, GPG signing, and CLI resolution
/// silently break (the same class of failure as the HOME/Keychain sensitivity from the messaging work).
public protocol UserEnvironmentResolving: Sendable {
  /// The user's real base environment (keys are variable names), and why it is a fallback when it is
  /// one. `ProcessLaunchEnvironment` calls it once, on a thread of its own; it must return within
  /// `LoginShellEnvironmentResolver.defaultDeadline` — reads stop waiting for it soon after.
  func resolve() -> UserEnvironmentResolution

  /// The resolver for the one second try after `resolve()` was too slow
  /// (`LoginShellFallback.isWorthASecondTry`); nil for none. `ProcessLaunchEnvironment` runs it at most
  /// once per run, only after `resolve()` has returned, and never asks it for a second try of its own.
  var secondTry: (any UserEnvironmentResolving)? { get }
}

extension UserEnvironmentResolving {
  public var secondTry: (any UserEnvironmentResolving)? { nil }
}

/// The first-class SHARED process-launch environment. It holds the resolved real base environment and
/// composes a child environment by layering caller overrides on top — so both WS-B's session launcher
/// and WS-D's git calls build their child env the SAME way instead of each re-guessing it. WS-B/WS-E
/// use the override hook to set `CLAUDE_CONFIG_DIR` / `CODEX_HOME` per subscription over the real base.
public struct ProcessLaunchEnvironment: Sendable {
  /// How long past the resolver's deadline a read still waits for its answer. The kill and the reap
  /// after a deadline take milliseconds; only a shell that SIGKILL cannot end (stuck in uninterruptible
  /// I/O, e.g. on a hung network home folder) uses this up.
  static let answerMargin: TimeInterval = 5

  private let base: PendingEnvironment
  /// Set over every answer: a Debug test-home run's `CODEX_HOME`, so a `codex` started anywhere in a child (a Claude
  /// pane's Codex plugin, one typed in a shell pane) uses the test home (CX0 review LOW-6). Empty in every other run.
  private let pinned: [String: String]

  /// Starts resolving on a thread of its own and returns at once: app launch never waits for the
  /// login shell (an rc file can take seconds). The first read of the environment waits for the answer
  /// — at most the resolver's deadline (`LoginShellEnvironmentResolver.defaultDeadline`) plus
  /// `answerMargin`; past that, the process environment is the last resort.
  public init(resolver: any UserEnvironmentResolving, pinned: [String: String] = [:]) {
    self.init(
      resolver: resolver, answerLimit: LoginShellEnvironmentResolver.defaultDeadline + Self.answerMargin,
      uptime: BoundedProcess.awakeUptime, pinned: pinned)
  }

  /// Tests: how long reads wait for the resolver, and the clock that limit runs on.
  init(
    resolver: any UserEnvironmentResolving, answerLimit: TimeInterval, uptime: @escaping @Sendable () -> TimeInterval,
    pinned: [String: String] = [:]
  ) {
    self.base = PendingEnvironment(resolving: resolver, limit: answerLimit, uptime: uptime)
    self.pinned = pinned
  }

  /// Construct with an explicit base (tests, or a caller that already has one).
  public init(base: [String: String], pinned: [String: String] = [:]) {
    self.base = PendingEnvironment(ready: base)
    self.pinned = pinned
  }

  /// The resolved real environment, unmodified but for `pinned`. Until the resolver has answered, a read waits for it:
  /// read it when a child is about to start, never in launch code — and from async code on a thread of
  /// your own (`OwnThread`), never a shared pool's. It never waits for a second try: until that
  /// answers, the first answer's basic environment is returned; once it has, its full one.
  public var baseEnvironment: [String: String] { pinning(base.value).environment }

  /// The resolver's answer, waited for on a thread of its own (never the shared pool's): async code
  /// can wait for it while the login shell works. Never waits for a second try.
  public func resolution() async -> UserEnvironmentResolution {
    pinning(await OwnThread.run { [base] in base.value })
  }

  /// The answer that holds for the rest of the run: the first one, or — when a second try runs
  /// (`LoginShellSecondTry.running`) — the one it leads to. Waits for both, so it is for what reports
  /// the state (Settings ▸ Agents), never for a launch.
  public func finalResolution() async -> UserEnvironmentResolution {
    let first = await resolution()
    guard first.secondTry == .running else { return first }
    return pinning(await base.finalAnswer())
  }

  /// The answer in use once the resolver has answered; nil while it works. Never waits.
  public var answer: UserEnvironmentResolution? { base.answered.map(pinning) }

  /// `answer` with `pinned` over its environment; the rest of the answer as it is.
  private func pinning(_ answer: UserEnvironmentResolution) -> UserEnvironmentResolution {
    guard !pinned.isEmpty else { return answer }
    return UserEnvironmentResolution(
      environment: answer.environment.merging(pinned) { _, pin in pin }, fallback: answer.fallback,
      secondTry: answer.secondTry)
  }

  /// Tests: how many `finalResolution()` callers wait for a running second try.
  var finalResolutionWaiterCount: Int { base.finalWaiterCount }

  /// Why the login shell's environment is not in use; nil when it is, and while the resolver is still
  /// working. Never waits.
  public var loginShellFallback: LoginShellFallback? { base.answered?.fallback }

  /// The base with `overrides` layered on top (an override replaces a base value). The base is never
  /// mutated — each call returns a fresh dictionary. Waits for the resolver like `baseEnvironment`.
  public func childEnvironment(overriding overrides: [String: String] = [:]) -> [String: String] {
    baseEnvironment.merging(overrides) { _, override in override }
  }
}

/// The base environment: given, or filled once by a resolver on a thread of its own — or, if the
/// resolver has not answered by the limit, by the first read after it.
///
/// When that answer is a fallback worth a second try (the login shell was too slow) and the resolver
/// has one, the same thread runs it once the first try has returned — so two never run at once, and
/// there is never a third. Reads meanwhile get the first answer at once. If the second try gets the
/// login shell's environment, it replaces the answer in one step: every read after that (new
/// shells, agents, git, usage reads) gets it, while what already started keeps what it got.
final class PendingEnvironment: @unchecked Sendable {
  /// The longest one wait lasts before a reader looks at the clock again (it may be a test's).
  static let waitSlice: TimeInterval = 0.25
  private static let log = Logger(subsystem: "dev.commandos.app", category: "environment")

  private let condition = NSCondition()
  /// Written under `condition`: first by whichever comes first, the resolver's answer or the last
  /// resort (the other is dropped), then once more by a second try's outcome.
  private var resolved: UserEnvironmentResolution?
  /// Whether a fallback worth it gets a second try: the resolver has one.
  private let hasSecondTry: Bool
  /// `finalAnswer()` callers waiting for a running second try, resumed when it answers.
  private var finalWaiters: [CheckedContinuation<UserEnvironmentResolution, Never>] = []
  private let limit: TimeInterval
  /// When reads stop waiting for the resolver, on `uptime`'s clock.
  private let giveUpAt: TimeInterval
  private let uptime: @Sendable () -> TimeInterval

  init(ready: [String: String]) {
    resolved = UserEnvironmentResolution(environment: ready)
    hasSecondTry = false
    limit = .infinity
    giveUpAt = .infinity
    uptime = { 0 }
  }

  init(
    resolving resolver: any UserEnvironmentResolving, limit: TimeInterval,
    uptime: @escaping @Sendable () -> TimeInterval
  ) {
    self.limit = limit
    self.uptime = uptime
    giveUpAt = uptime() + limit
    let secondTry = resolver.secondTry
    hasSecondTry = secondTry != nil
    let thread = Thread { [self] in
      let resolution = resolver.resolve()
      let inUse = condition.withLock { settle(resolution) }
      guard inUse.secondTry == .running, let secondTry else { return }
      Self.log.notice("Login shell: trying once more in the background.")
      finishSecondTry(secondTry.resolve())
    }
    thread.qualityOfService = .userInitiated
    thread.start()
  }

  /// The resolver's answer once it has answered; past the limit, the last resort.
  var value: UserEnvironmentResolution {
    condition.withLock {
      while true {
        if let resolved { return resolved }
        let remaining = giveUpAt - uptime()
        guard remaining > 0 else { return settle(lastResort()) }
        _ = condition.wait(until: Date(timeIntervalSinceNow: min(remaining, Self.waitSlice)))
      }
    }
  }

  /// The answer if there is one yet. Never waits.
  var answered: UserEnvironmentResolution? { condition.withLock { resolved } }

  /// How many `finalAnswer()` callers wait for a running second try.
  var finalWaiterCount: Int { condition.withLock { finalWaiters.count } }

  /// The answer once no second try is running. Call it after the first answer is in.
  func finalAnswer() async -> UserEnvironmentResolution {
    await withCheckedContinuation { continuation in
      let final: UserEnvironmentResolution? = condition.withLock {
        if let resolved, resolved.secondTry != .running { return resolved }
        finalWaiters.append(continuation)
        return nil
      }
      if let final { continuation.resume(returning: final) }
    }
  }

  /// Under `condition`: keeps `resolution` unless an answer is already in, and returns the one in use.
  /// A fallback worth it is marked as having a second try ahead, in the same step, so nothing ever
  /// sees it without that mark.
  private func settle(_ resolution: UserEnvironmentResolution) -> UserEnvironmentResolution {
    if let resolved { return resolved }
    let isSecondTryDue = hasSecondTry && resolution.fallback?.isWorthASecondTry == true
    let settled = isSecondTryDue
      ? UserEnvironmentResolution(environment: resolution.environment, fallback: resolution.fallback, secondTry: .running)
      : resolution
    resolved = settled
    condition.broadcast()
    return settled
  }

  /// The second try's outcome replaces the answer in one step: its environment when it got the login
  /// shell's; otherwise the basic environment already in use stays, with the second try's reason.
  private func finishSecondTry(_ second: UserEnvironmentResolution) {
    let (final, waiters) = condition.withLock {
      let final = second.fallback == nil
        ? UserEnvironmentResolution(environment: second.environment)
        : UserEnvironmentResolution(
          environment: resolved?.environment ?? second.environment, fallback: second.fallback, secondTry: .failed)
      resolved = final
      defer { finalWaiters = [] }
      condition.broadcast()
      return (final, finalWaiters)
    }
    if final.fallback == nil {
      Self.log.notice("Login shell: the second try reported its environment. New agents, shells and git use it.")
    }
    waiters.forEach { $0.resume(returning: final) }
  }

  /// The process environment, as the resolver's own fallback has it. Logged once: it is written once.
  /// The log line holds only the limit, never a variable.
  private func lastResort() -> UserEnvironmentResolution {
    Self.log.error("Login shell: no answer within \(self.limit, privacy: .public) s. Using the app's own environment.")
    return UserEnvironmentResolution(
      environment: ProcessInfo.processInfo.environment, fallback: .timedOut(after: limit))
  }
}

/// Production resolver: runs the user's login shell once (`$SHELL -lic`, login + interactive) so
/// profile/rc exports are present, and parses the NUL-delimited `env -0` result. An interactive
/// shell's rc files can print to stdout before the command (a cursor-shape escape such as `ESC[5 q`)
/// and after it (an EXIT trap), so the command frames `env -0` between two markers and only entries
/// between them count. The output is read only until the end marker (`LoginShellRun`): a background
/// job an rc file starts may hold the pipe open for good. Fails safe to the current process
/// environment if the shell cannot be run, either marker is missing, or the shell has not printed
/// both within the deadline — then everything still running in its process group is killed. A
/// fallback is logged once, with its reason (`LoginShellFallback.logMessage`).
public struct LoginShellEnvironmentResolver: UserEnvironmentResolving {
  static let beginMarker = "__COMMANDOS_ENV_BEGIN__"
  static let endMarker = "__COMMANDOS_ENV_END__"
  /// `printf` and `env` by absolute path so an rc alias or function cannot replace them. `\000` is a
  /// NUL: the begin marker sits between NULs, so leading junk always ends in a chunk of its own.
  /// `&&` prints the end marker only after `env -0` finished.
  static let command =
    "/usr/bin/printf '\\000\(beginMarker)\\000' && /usr/bin/env -0 && /usr/bin/printf '\(endMarker)\\000'"
  /// How long the login shell gets to print its environment. VS Code gives its shell the same 10 s.
  static let defaultDeadline: TimeInterval = 10
  /// How long the one second try gets (owner ruling R4). Nothing waits for it — reads keep the basic
  /// environment meanwhile — so it can be far longer than the first: a shell that misses 10 s at
  /// launch is mostly a cold start (a cold disk cache right after login, a network home or mount
  /// still connecting, version-manager init), which often needs tens of seconds. It is still a bound:
  /// an rc that truly hangs holds one background process group for a minute, then the final note asks
  /// the user to check their startup files.
  static let defaultSecondTryDeadline: TimeInterval = 60
  private static let log = Logger(subsystem: "dev.commandos.app", category: "environment")

  private let shell: String
  private let environment: [String: String]?
  private let deadline: TimeInterval
  /// The second try's deadline; nil for a resolver that has no second try (the second try itself).
  private let secondTryDeadline: TimeInterval?
  private let uptime: @Sendable () -> TimeInterval
  private let didSpawn: @Sendable (pid_t) -> Void
  private let registry: LoginShellRegistry

  public init() {
    self.init(shell: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh", environment: nil)
  }

  /// Tests: a given shell, the environment it starts with (nil inherits this process's), the deadline
  /// and the second try's (nil for none), their clock, the shell's pid (its process group's id too)
  /// once it is spawned, and the registry that holds it until its reap.
  init(
    shell: String, environment: [String: String]?, deadline: TimeInterval = defaultDeadline,
    secondTryDeadline: TimeInterval? = defaultSecondTryDeadline,
    uptime: @escaping @Sendable () -> TimeInterval = BoundedProcess.awakeUptime,
    didSpawn: @escaping @Sendable (pid_t) -> Void = { _ in }, registry: LoginShellRegistry = .shared
  ) {
    self.shell = shell
    self.environment = environment
    self.deadline = deadline
    self.secondTryDeadline = secondTryDeadline
    self.uptime = uptime
    self.didSpawn = didSpawn
    self.registry = registry
  }

  /// For quitting: kills every login shell this process started that is still running — one stuck in
  /// its rc, or in an EXIT trap after it answered — with its process group, as its deadline would.
  /// Without it, such a shell outlives Corc (review N2). A shell that exited in time keeps its
  /// background jobs. A resolve that starts after this ends at once, without an environment.
  public static func endRunningShells() {
    LoginShellRegistry.shared.endRunning()
  }

  /// The same shell, run the same way (same process-group kill, same registry, same log line on a
  /// fallback), with the second try's longer deadline — and no second try of its own.
  public var secondTry: (any UserEnvironmentResolving)? {
    secondTryDeadline.map { secondDeadline in
      LoginShellEnvironmentResolver(
        shell: shell, environment: environment, deadline: secondDeadline, secondTryDeadline: nil, uptime: uptime,
        didSpawn: didSpawn, registry: registry)
    }
  }

  public func resolve() -> UserEnvironmentResolution {
    switch loginShellEnvironment() {
    case .success(let environment):
      return UserEnvironmentResolution(environment: environment)
    case .failure(let fallback):
      Self.log.error("\(fallback.logMessage(shell: shell), privacy: .public)")
      return UserEnvironmentResolution(environment: ProcessInfo.processInfo.environment, fallback: fallback)
    }
  }

  /// The exit status is not checked: both markers prove `env -0` completed, and an rc EXIT trap can
  /// change the status after it.
  private func loginShellEnvironment() -> Result<[String: String], LoginShellFallback> {
    let run = LoginShellRun(
      shell: shell, arguments: ["-lic", Self.command],
      environment: environment ?? ProcessInfo.processInfo.environment, deadline: deadline, uptime: uptime,
      completionTrigger: Data(Self.endMarker.utf8), parse: Self.parseMarkedOutput, didSpawn: didSpawn,
      registry: registry)
    switch run.run() {
    case .complete(let environment):
      return .success(environment)
    case .ended(let termination):
      return .failure(.endedWithoutEnvironment(termination))
    case .timedOut:
      return .failure(.timedOut(after: deadline))
    case .couldNotStart(let code):
      return .failure(.couldNotStart(errorCode: code))
    }
  }

  /// The `KEY=VALUE` entries between the begin and end markers, or nil when either marker is missing
  /// (the command never ran, or its output was cut off). Values may contain `=` and newlines.
  static func parseMarkedOutput(_ data: Data) -> [String: String]? {
    let chunks = data.split(separator: 0, omittingEmptySubsequences: false)
    guard let begin = chunks.firstIndex(where: { $0.elementsEqual(beginMarker.utf8) }),
          let end = chunks[(begin + 1)...].firstIndex(where: { $0.elementsEqual(endMarker.utf8) })
    else { return nil }
    let entries = chunks[(begin + 1)..<end].compactMap { chunk -> (String, String)? in
      guard let entry = String(data: chunk, encoding: .utf8),
            let equals = entry.firstIndex(of: "=") else { return nil }
      let key = String(entry[..<equals])
      return isVariableName(key) ? (key, String(entry[entry.index(after: equals)...])) : nil
    }
    return Dictionary(entries) { _, last in last }
  }

  /// A shell variable name: an ASCII letter or `_`, then ASCII letters, digits or `_`. Anything else
  /// is junk that reached the key and must never be handed to a child.
  static func isVariableName(_ key: String) -> Bool {
    guard let first = key.utf8.first, !isDigit(first) else { return false }
    return key.utf8.allSatisfy { isDigit($0) || isLetter($0) || $0 == UInt8(ascii: "_") }
  }

  private static func isDigit(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
  }

  private static func isLetter(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
  }
}
