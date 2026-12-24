import Darwin
import Foundation

/// `LoginShellRun`'s bounds (a generic type can hold no static stored property).
enum LoginShellRunBounds {
  /// Output kept, from the start: more than any environment can hold (an exec takes 1 MB at most).
  /// The rest is still read, so the shell never blocks on a full pipe.
  static let outputLimit = 8 * 1_024 * 1_024
  /// The longest a run waits for output before it looks at the clock and the shell again.
  static let pollInterval: TimeInterval = 0.05
  /// Bytes one read takes.
  static let readSize = 64 * 1_024
  /// Reads in one pass (1 MB): output that never runs dry still lets a run look at the clock.
  static let readsPerDrain = 16
}

/// One run of the login shell for `LoginShellEnvironmentResolver`, bounded by a deadline.
///
/// The shell starts as the leader of a new session, so it has no terminal and its own process group;
/// stdin and stderr are `/dev/null`; the signal mask is empty and every signal has its default action
/// (a Swift-concurrency or GCD thread blocks SIGTERM and SIGHUP, and exec keeps the mask). Its stdout is
/// read until it holds what was asked for — never until end-of-file: a job an rc file starts in the
/// background (`(sleep 30) &!`) keeps the pipe open long after the shell has exited.
///
/// At the deadline, everything still running in the shell's process group gets SIGKILL: the shell, a
/// command it waits on, its background jobs (a shell without a terminal runs no job control, so they
/// all stay in its group). The shell is always reaped. A run that read what it needed returns at
/// once: the shell may still run an EXIT trap or a `zshexit` hook, so a thread of its own waits for it
/// to exit and reaps it — with the same deadline and group kill. Its background jobs are left alone
/// when it exits in time. Until it is reaped, the shell is in `registry`: quitting kills its group too.
struct LoginShellRun<Value> {
  enum Ending {
    /// `parse` found what was asked for.
    case complete(Value)
    /// The shell ended before `parse` found it.
    case ended(BoundedProcessTermination)
    /// The deadline passed before `parse` found it; the shell's group was killed.
    case timedOut
    /// `posix_spawn`'s error.
    case couldNotStart(Int32)
  }

  let shell: String
  let arguments: [String]
  let environment: [String: String]
  let deadline: TimeInterval
  /// The clock the deadline runs on (`BoundedProcess.awakeUptime` unless a test injects one).
  let uptime: @Sendable () -> TimeInterval
  /// Bytes whose arrival means `parse` may succeed now. The whole output is parsed only then.
  let completionTrigger: Data
  /// What was asked for, from the output so far; nil while it is not all there.
  let parse: (Data) -> Value?
  /// Told the shell's pid (its process group's id too) right after the spawn. For tests.
  let didSpawn: (pid_t) -> Void
  /// Holds the shell from its spawn until its reap.
  let registry: LoginShellRegistry

  func run() -> Ending {
    let pid: pid_t
    let stdout: Int32
    switch Self.spawn(shell: shell, arguments: arguments, environment: environment) {
    case .failure(let error):
      return .couldNotStart(error.code)
    case .success(let spawned):
      pid = spawned.pid
      stdout = spawned.stdout
    }
    registry.add(pid)
    didSpawn(pid)
    let end = uptime() + deadline
    var reader = ShellOutputReader(descriptor: stdout, trigger: completionTrigger, parse: parse)
    if case .complete(let value) = reader.read(shell: pid, until: end, uptime: uptime) {
      ShellReaper.finishOnOwnThread(shell: pid, stdout: stdout, until: end, uptime: uptime, registry: registry)
      return .complete(value)
    }
    defer { close(stdout) }
    guard let termination = ShellReaper.finish(
      shell: pid, stdout: stdout, until: end, uptime: uptime, registry: registry)
    else {
      return .timedOut
    }
    return .ended(termination)
  }

  /// A new session (so no terminal, and a process group of its own), `/dev/null` on stdin and
  /// stderr, a pipe on stdout, every other descriptor closed, an empty signal mask, default actions.
  /// Not started suspended: the group can be killed by the shell's pid, which stays its own until the
  /// reap. Returns the pid and the non-blocking read end of stdout.
  static func spawn(
    shell: String, arguments: [String], environment: [String: String]
  ) -> Result<(pid: pid_t, stdout: Int32), SpawnedChild.SpawnError> {
    var output: [Int32] = [0, 0]
    guard pipe(&output) == 0 else { return .failure(SpawnedChild.SpawnError(code: errno)) }
    output.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO)
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    var allSignals = sigset_t()
    sigfillset(&allSignals)
    posix_spawnattr_setsigdefault(&attributes, &allSignals)
    var noSignals = sigset_t()
    sigemptyset(&noSignals)
    posix_spawnattr_setsigmask(&attributes, &noSignals)

    let argv = ([shell] + arguments).map { strdup($0) } + [nil]
    let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { (argv + envp).forEach { free($0) } }
    var pid: pid_t = 0
    let result = posix_spawn(&pid, shell, &actions, &attributes, argv, envp)
    close(output[1])
    guard result == 0 else {
      close(output[0])
      return .failure(SpawnedChild.SpawnError(code: result))
    }
    _ = fcntl(output[0], F_SETFL, fcntl(output[0], F_GETFL) | O_NONBLOCK)
    return .success((pid, output[0]))
  }
}

/// Waits for a login shell to exit and reaps it, bounded by the run's deadline.
enum ShellReaper {
  /// `finish` on a thread of its own, which then closes `stdout`: for a run that already has its
  /// answer, so nothing waits for the shell's EXIT trap.
  static func finishOnOwnThread(
    shell pid: pid_t, stdout: Int32, until end: TimeInterval, uptime: @escaping @Sendable () -> TimeInterval,
    registry: LoginShellRegistry
  ) {
    let thread = Thread {
      _ = finish(shell: pid, stdout: stdout, until: end, uptime: uptime, registry: registry)
      close(stdout)
    }
    thread.qualityOfService = .utility
    thread.start()
  }

  /// Waits for the shell to exit, still draining its output (so it never blocks on a full pipe), until
  /// `end`; then kills its group if it is still running. Always reaps it, out of `registry` first.
  /// nil when the deadline passed first. Leaves `stdout` open.
  static func finish(
    shell pid: pid_t, stdout: Int32, until end: TimeInterval, uptime: () -> TimeInterval,
    registry: LoginShellRegistry
  ) -> BoundedProcessTermination? {
    var reader = ShellOutputReader<Never>(descriptor: stdout, trigger: Data(), parse: { _ in nil })
    while !SpawnedChild.hasExited(pid) {
      guard uptime() < end else {
        kill(-pid, SIGKILL)
        kill(pid, SIGKILL)
        registry.remove(pid)
        _ = SpawnedChild.reap(pid)
        return nil
      }
      reader.discardAvailable(waitingAtMost: LoginShellRunBounds.pollInterval)
    }
    registry.remove(pid)
    return SpawnedChild.reap(pid)
  }
}

/// Reads the shell's stdout without blocking. Keeps the head of it (`LoginShellRunBounds.outputLimit`).
struct ShellOutputReader<Value> {
  enum State {
    case complete(Value)
    /// End-of-file: every writer closed it.
    case endOfOutput
    /// The shell exited and what it wrote is read; a background job may still hold the pipe.
    case shellExited
    case deadline
  }

  let descriptor: Int32
  let trigger: Data
  let parse: (Data) -> Value?
  private(set) var output = Data()
  private var isAtEnd = false
  /// Where the next look for `trigger` starts.
  private var searchedUpTo = 0

  init(descriptor: Int32, trigger: Data, parse: @escaping (Data) -> Value?) {
    self.descriptor = descriptor
    self.trigger = trigger
    self.parse = parse
  }

  /// Reads until the output is complete, the output ends, the shell has exited and its output is
  /// read, or `end` passes. Whether the shell exited is read BEFORE each drain, so a drain after it
  /// that read all there was has everything the shell wrote.
  mutating func read(shell pid: pid_t, until end: TimeInterval, uptime: () -> TimeInterval) -> State {
    while true {
      let hasExited = SpawnedChild.hasExited(pid)
      let isDrained = drain()
      if let value = parsedOutput() { return .complete(value) }
      if isAtEnd { return .endOfOutput }
      if hasExited, isDrained { return .shellExited }
      let remaining = end - uptime()
      guard remaining > 0 else { return .deadline }
      waitForInput(atMost: min(remaining, LoginShellRunBounds.pollInterval))
    }
  }

  /// While the shell finishes: reads and drops what it still prints, so it never blocks on a full
  /// pipe (an EXIT trap may print), and waits up to `interval` for more.
  mutating func discardAvailable(waitingAtMost interval: TimeInterval) {
    let kept = output.count
    drain()
    output = output.prefix(kept)
    if isAtEnd {
      usleep(useconds_t(interval * 1_000_000))
    } else {
      waitForInput(atMost: interval)
    }
  }

  private func waitForInput(atMost interval: TimeInterval) {
    var target = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    _ = poll(&target, 1, Int32(max(1, interval * 1_000)))
  }

  /// What is readable now, without blocking, in at most `LoginShellRunBounds.readsPerDrain` reads.
  /// true when it read all there was (or the output ended); false when it stopped with more to read.
  @discardableResult
  private mutating func drain() -> Bool {
    guard !isAtEnd else { return true }
    var buffer = [UInt8](repeating: 0, count: LoginShellRunBounds.readSize)
    for _ in 0..<LoginShellRunBounds.readsPerDrain {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count > 0 {
        output.append(contentsOf: buffer[0..<min(count, max(0, LoginShellRunBounds.outputLimit - output.count))])
        continue
      }
      if count < 0, errno == EINTR { continue }
      // 0 is end-of-file; EAGAIN is "nothing more now"; any other error ends the reading.
      if count == 0 || errno != EAGAIN { isAtEnd = true }
      return true
    }
    return false
  }

  /// Parses the whole output only when the trigger has arrived since the last look.
  private mutating func parsedOutput() -> Value? {
    let start = max(0, searchedUpTo - trigger.count)
    searchedUpTo = output.count
    guard start < output.count, output.range(of: trigger, in: start..<output.count) != nil else { return nil }
    return parse(output)
  }
}
