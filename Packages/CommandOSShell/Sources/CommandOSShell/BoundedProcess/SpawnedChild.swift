import Darwin
import Foundation

/// A child started with `posix_spawn` as the leader of its own process group, SUSPENDED: it runs no
/// instruction until `resume()`, so the runner can record it before it does anything (review L4).
/// The runner — not Foundation — reaps it: exit is observed with `waitid(WNOWAIT)`, which leaves the
/// zombie in place, and `reap()` runs last, so until then its pid (and so its group id) cannot be
/// reused and no signal to the group can reach an unrelated process.
struct SpawnedChild {
  struct SpawnError: Error {
    let code: Int32
  }

  let identity: ProcessStartIdentity
  let stdin: Int32
  let stdout: Int32
  let stderr: Int32

  var pid: pid_t { identity.pid }

  static func spawn(_ spec: BoundedProcessSpec) -> Result<SpawnedChild, SpawnError> {
    #if DEBUG
      do {
        try ChildStartCheck.run(executable: spec.executableURL.path, workingFolder: spec.workingDirectory.path)
      } catch {
        NSLog("Corc: \(error.localizedDescription)")
        return .failure(SpawnError(code: EPERM))
      }
    #endif
    var input: [Int32] = [0, 0]
    var output: [Int32] = [0, 0]
    var errors: [Int32] = [0, 0]
    guard pipe(&input) == 0 else { return .failure(SpawnError(code: errno)) }
    guard pipe(&output) == 0 else {
      let code = errno
      closeAll(input)
      return .failure(SpawnError(code: code))
    }
    guard pipe(&errors) == 0 else {
      let code = errno
      closeAll(input + output)
      return .failure(SpawnError(code: code))
    }
    // Close-on-exec on every end, so no other process this app spawns (an agent PTY's fork+exec)
    // inherits them: a leaked stdin write end would keep the child from ever seeing EOF. The dup2
    // file actions below clear the flag on the child's 0/1/2. (macOS has no pipe2, so a spawn racing
    // the line between pipe() and here can still inherit them.)
    for descriptor in input + output + errors {
      _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, input[0], STDIN_FILENO)
    posix_spawn_file_actions_adddup2(&actions, output[1], STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&actions, errors[1], STDERR_FILENO)
    posix_spawn_file_actions_addchdir_np(&actions, spec.workingDirectory.path)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    configure(&attributes)

    let path = spec.executableURL.path
    let argv = ([path] + spec.arguments).map { strdup($0) } + [nil]
    let envp = spec.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
      argv.forEach { free($0) }
      envp.forEach { free($0) }
    }
    var pid: pid_t = 0
    let result = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
    closeAll([input[0], output[1], errors[1]])
    guard result == 0 else {
      closeAll([input[1], output[0], errors[0]])
      return .failure(SpawnError(code: result))
    }
    _ = fcntl(input[1], F_SETNOSIGPIPE, 1)
    // Read before any reap, so a child that already exited (a zombie) still reads. The fallback
    // start time 0 never matches a live process, so it can authorize no signal later.
    let identity =
      ProcessStartIdentity.read(pid: pid)
      ?? ProcessStartIdentity(pid: pid, processGroupID: pid, startMicroseconds: 0)
    return .success(SpawnedChild(identity: identity, stdin: input[1], stdout: output[0], stderr: errors[0]))
  }

  /// Own process group (pgid = pid); every other inherited descriptor closed; an EMPTY signal mask
  /// and DEFAULT handling for every signal. A thread from Swift concurrency's pool or GCD blocks
  /// SIGTERM, SIGINT, SIGHUP and SIGWINCH, and exec keeps both the mask and ignored signals — without
  /// these two flags a stop's SIGTERM would silently do nothing and only the SIGKILL would land.
  /// Started suspended, as if stopped before its first instruction. A signal whose default action
  /// ends a process (SIGTERM, SIGHUP, SIGINT) still ends it there, without it running. If this app
  /// dies before the resume, the child's group is orphaned with a stopped member, so the kernel sends
  /// it SIGHUP then SIGCONT and it ends before it runs (all measured on macOS 27: no marker written,
  /// no process left).
  private static func configure(_ attributes: inout posix_spawnattr_t?) {
    posix_spawnattr_setflags(
      &attributes,
      Int16(
        POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
          | POSIX_SPAWN_START_SUSPENDED))
    posix_spawnattr_setpgroup(&attributes, 0)
    var allSignals = sigset_t()
    sigfillset(&allSignals)
    posix_spawnattr_setsigdefault(&attributes, &allSignals)
    var noSignals = sigset_t()
    sigemptyset(&noSignals)
    posix_spawnattr_setsigmask(&attributes, &noSignals)
  }

  /// Lets the suspended child run its first instruction. Called once, after its start is recorded.
  func resume() {
    kill(pid, SIGCONT)
  }

  /// Exited (a zombie waiting for `reap`), without reaping it. Darwin's waitid also reports a STOPPED
  /// child without WSTOPPED (measured on macOS 27: CLD_STOPPED for a suspended or SIGSTOPped child),
  /// so only an exit's code counts.
  var hasExited: Bool { Self.hasExited(pid) }

  /// `hasExited` for any unreaped child of this process (the login-shell run uses it too).
  static func hasExited(_ pid: pid_t) -> Bool {
    var info = siginfo_t()
    return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
      && [CLD_EXITED, CLD_KILLED, CLD_DUMPED].contains(info.si_code)
  }

  /// Blocks until the child has exited, and leaves it unreaped (a zombie). It has no deadline of its
  /// own: it is called only after a SIGKILL sent to the child's pid itself, not only to the group it
  /// may have left. That SIGKILL also takes a stopped child out of the stopped state at once
  /// (measured), so a stop report cannot end this wait early.
  func waitUntilExited() {
    var info = siginfo_t()
    while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
  }

  /// Waits up to `timeout` for the child to exit; gives up early when a kill is requested.
  func waitForExit(timeout: TimeInterval, control: BoundedProcessControl) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if hasExited { return true }
      if control.isKillRequested { return false }
      usleep(10_000)
    }
    return hasExited
  }

  /// Signals the child and the group it leads. A child that moved itself into another group
  /// (setpgid) is out of that group, so it gets the signal by its pid too. Called only before
  /// `reap`, so the pid and the group id are still this child's.
  func signalChildAndGroup(_ signal: Int32) {
    kill(-pid, signal)
    kill(pid, signal)
  }

  /// Blocks until the child exits, reaps it, and says how it ended.
  func reap() -> BoundedProcessTermination { Self.reap(pid) }

  /// `reap` for any child of this process.
  static func reap(_ pid: pid_t) -> BoundedProcessTermination {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1, errno == EINTR {}
    let signal = status & 0x7f
    return signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
  }

  static func closeAll(_ descriptors: [Int32]) {
    descriptors.forEach { close($0) }
  }
}
