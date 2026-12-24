import Darwin
import Foundation

// POSIX_SPAWN_SETSID makes a posix_spawn child a session leader. It is not always surfaced through the
// Darwin overlay, so pin the documented macOS value (spawn.h) when the symbol is absent.
private let commandOSPosixSpawnSetSID: Int16 = 0x0400

// POSIX_SPAWN_CLOEXEC_DEFAULT: every fd not named in the file actions is closed in the child. Pinned
// for the same reason (spawn.h).
private let commandOSPosixSpawnCloexecDefault: Int16 = 0x4000

// The fallback ceiling for the child's close loop when `kern.maxfilesperproc` cannot be read. A
// forked child closes ~262k unused numbers in about 25 ms (measured), so this stays bounded.
private let fallbackDescriptorCeiling: Int32 = 262_144

// The slave device name from `openpty` (e.g. `/dev/ttysNNN`) fits comfortably; PATH_MAX-class buffer.
private let ptySlaveNameBufferSize = 128

// How long a CALLER that needs the child's identity waits for it (`execIdentity(waitingUpTo:)`). The
// child first closes every inherited fd (~245k numbers when the app is launched from a terminal), which
// takes up to ~1.3 s under load. The waiter thread itself has no timeout (see `ExecHandshake`).
private let execIdentityWaitMilliseconds = 10_000

/// The fork→exec handshake: a close-on-exec pipe. The child holds the write end until `execve` closes
/// it (or `_exit` does); the parent reads until EOF, so it knows the child now runs the harness image.
/// Replaces a 500 ms identity poll that lost the race under load — the child's fd-close loop ran long,
/// identity recorded the forked copy of this process, and teardown later refused the real leader.
private struct ExecHandshake {
  let readEnd: Int32
  let writeEnd: Int32

  init() throws {
    var ends: [Int32] = [-1, -1]
    guard pipe(&ends) == 0 else { throw PTYSessionError.forkptyFailed(errno) }
    readEnd = ends[0]
    writeEnd = ends[1]
    // Close-on-exec: other spawners must not inherit either end (a stray write end would hold the
    // parent's EOF), and the child's own `execve` closes the write end — that is the signal.
    for fd in ends {
      let flags = fcntl(fd, F_GETFD)
      if flags >= 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
    }
  }

  /// Parent side, after a successful fork: close the write end, then wait for EOF — with NO timeout.
  /// Giving up early would publish the identity of the forked copy of this process (before `setsid`,
  /// even in this process's group), and teardown would later refuse the real leader. EOF always comes:
  /// `execve` or the child's exit closes the write end. It runs on the waiter thread, never the main one.
  func awaitExec() {
    close(writeEnd)
    defer { close(readEnd) }
    var buffer: UInt8 = 0
    while read(readEnd, &buffer, 1) < 0 && errno == EINTR {}
  }

  func closeBothEnds() {
    close(readEnd)
    close(writeEnd)
  }
}

/// The terminal line discipline the slave runs in.
///
/// The fidelity "zero byte loss" battery uses `.raw`: with `OPOST` cleared the kernel does NOT rewrite
/// `0x0A` to `0x0D 0x0A`, so a master-side byte checksum can equal what the child wrote. A SEPARATE
/// leg uses `.defaultCooked` — the mode real agent CLIs run in — where `ONLCR` IS active; that leg's
/// expectations are translation-aware (see `PTYRoundTripTests`).
public enum LineDiscipline: Sendable {
  case raw
  case defaultCooked
}

/// How the child is spawned onto the PTY. Both are implemented so the spec-required comparison is
/// executable (see `testForkptyEstablishesControllingTerminalUnlikePosixSpawn`), and so mutation
/// point 8 has a real seam to flip to.
public enum SpawnMechanism: Sendable {
  /// CHOSEN. `forkpty` → libc `login_tty` performs `setsid` + `TIOCSCTTY` + `dup2` in audited,
  /// async-signal-safe C; the only Swift that runs between fork and exec is a single `execve`. The
  /// child becomes a session leader WITH the slave as its controlling terminal and foreground group,
  /// which is required for `TIOCSWINSZ` to deliver `SIGWINCH`.
  case forkptyControllingTerminal
  /// REJECTED (kept as the executable negative control). `posix_spawn` + `POSIX_SPAWN_SETSID` opens
  /// the slave via file actions. On macOS (BSD controlling-terminal semantics) file actions cannot
  /// issue `TIOCSCTTY`, so the child is a session leader with NO controlling terminal and never
  /// receives `SIGWINCH`. Empirically confirmed by the throwaway probe recorded in the report.
  case posixSpawnSessionOnly
}

public enum PTYSessionError: Error, Equatable, Sendable {
  case openptyFailed(Int32)
  case forkptyFailed(Int32)
  case posixSpawnFailed(Int32)
  case notStarted
  case alreadyStarted
  case resizeFailed(Int32)
  /// `waitpid` did not return the child pid, so no termination could be established. Fail closed (P1):
  /// never a fabricated clean exit.
  case reapFailed
  /// The live process at `childPID` no longer matches the identity captured at spawn (the binding
  /// triple). `terminate()` refuses to signal rather than risk a recycled pid (P3).
  case identityMismatch
  /// A `write(_:)` to the master failed with a non-EINTR errno. Additive for Task 5's prompt-boundary
  /// injection: the input direction fails loudly rather than silently dropping bytes.
  case writeFailed(Int32)
  /// A `write(_:within:)` did not finish in time: the child stopped reading (or another write held the
  /// session). `written` bytes went in.
  case writeTimedOut(written: Int)
}

/// How the read loop ENDED, kept distinct so a clean end-of-stream and a genuine read error are never
/// conflated (R1). Two shapes are BOTH normal ends of stream: a 0-byte read (`cleanEOF`) and a
/// -1/`EIO` (`slaveClosed`). Observed on this toolchain (see the evidence report): a normal child exit
/// yields `cleanEOF` (0-byte read); `EIO` appears on an ABNORMAL slave close. Either way, only a
/// non-EOF errno is a real fault (`readError`).
public enum ReadOutcome: Sendable, Equatable {
  /// `read` returned 0 — a clean EOF. This is the shape a normal child exit produces on this platform.
  case cleanEOF
  /// `read` returned -1 with `EIO` — an abnormal slave close. Still an end of stream, not a fault.
  case slaveClosed
  /// `read` returned -1 with any other errno — a genuine error, surfaced with the errno rather than
  /// silently treated as EOF.
  case readError(Int32)
}

/// Why the child ended, distinguished so a caller can tell a normal exit from a signal, plus how the
/// read loop terminated (R1 errno taxonomy).
public struct PTYTermination: Sendable, Equatable {
  public enum Reason: Sendable, Equatable {
    case exit
    case uncaughtSignal
  }
  public let reason: Reason
  public let status: Int32
  public let readOutcome: ReadOutcome

  public init(reason: Reason, status: Int32, readOutcome: ReadOutcome) {
    self.reason = reason
    self.status = status
    self.readOutcome = readOutcome
  }
}

/// Opens a PTY pair, spawns the terminal harness onto the slave, and reads the master into ordered
/// `TerminalFrame`s with no text normalization. This is the Session Host substrate under proof: it
/// must lose no bytes under any encoding or volume, and must establish the controlling-terminal
/// invariant the SIGWINCH proof depends on.
///
/// Concurrency contract (`@unchecked Sendable`): `start()` completes-happens-before any concurrent
/// use. `readAll` runs the read loop on ONE thread (typically a background reader). Beyond that,
/// `resize(_:_:)` and `terminate(_:)` ARE safe to call from another thread: `stateLock` serializes the
/// mutable state (`masterFD`, the reap flags, `cachedTermination`) so those cross-thread calls cannot
/// race the reader's own fd close or reap. The one lock invariant that matters: the blocking `waitpid`
/// in the reap path runs WITHOUT `stateLock` held, so a `terminate()` on another thread can always
/// still take the lock and signal — see `reapOnce`. Immutable after `start()`: `sessionID`,
/// `childPID`, and the `configuration`. `childIdentity` is published once, by the exec waiter, under
/// `execIdentityReady` (`execIdentity(waitingUpTo:)`).
public final class PTYSession: @unchecked Sendable {
  public struct Configuration: Sendable {
    public var harnessPath: String
    public var arguments: [String]
    public var environment: [String: String]
    public var lineDiscipline: LineDiscipline
    public var mechanism: SpawnMechanism
    public var readBufferSize: Int
    public var initialRows: UInt16
    public var initialColumns: UInt16
    /// The child's working directory (Task 5 additive). When set, the child `chdir`s into it BEFORE
    /// `execve` — so a launched provider session runs inside its seeded proof workspace (where its
    /// `CLAUDE.md` / `.claude/settings.json` hooks live). `nil` inherits the parent's directory
    /// (the Task-4 default, unchanged).
    public var workingDirectory: String?
    #if DEBUG
    /// Test seam (Debug builds only): an fd the forked child reads one byte from before it execs, so a test
    /// can hold the child between fork and exec. -1 (the default) does nothing.
    var holdBeforeExecForTesting: Int32 = -1
    #endif

    public init(
      harnessPath: String,
      arguments: [String],
      environment: [String: String] = ProcessInfo.processInfo.environment,
      lineDiscipline: LineDiscipline = .raw,
      // MUTATION POINT 8 (spawn mechanism): the controlling-terminal invariant. Flipping the default
      // to `.posixSpawnSessionOnly` leaves the child without a controlling terminal, so `TIOCSWINSZ`
      // no longer delivers SIGWINCH and the child reports ctty=0 — caught by the SIGWINCH-observation
      // test and the session-leader/controlling-terminal assertion.
      mechanism: SpawnMechanism = .forkptyControllingTerminal,
      readBufferSize: Int = 65_536,
      initialRows: UInt16 = 24,
      initialColumns: UInt16 = 80,
      workingDirectory: String? = nil
    ) {
      self.harnessPath = harnessPath
      self.arguments = arguments
      self.environment = environment
      self.lineDiscipline = lineDiscipline
      self.mechanism = mechanism
      self.readBufferSize = readBufferSize
      self.initialRows = initialRows
      self.initialColumns = initialColumns
      self.workingDirectory = workingDirectory
    }
  }

  public let sessionID: UUID
  public private(set) var childPID: pid_t = -1
  /// The child's identity captured right after it exec'd (P3). `terminate()` re-validates the live
  /// process against it before every signal, so a recycled pid is never signaled. Published once by
  /// the exec waiter; read it through `execIdentity(waitingUpTo:)`.
  private var childIdentity: ProcessIdentity?
  private var isExecIdentityPublished = false
  private let execIdentityReady = NSCondition()
  private let configuration: Configuration
  private var masterFD: Int32 = -1
  private var started = false

  // 4b cross-thread contract (R3): `stateLock` serializes the mutable state (`masterFD`, the reap
  // flags, `cachedTermination`) so `terminate()` may be called from a thread OTHER than the read loop
  // without a race. `reaping` is a one-shot claim so exactly one thread runs the (lock-free) `waitpid`;
  // `reaped` + `cachedTermination` publish that single reap to every caller.
  private let stateLock = NSLock()
  /// Serializes every write to the master, so writes never interleave (review-i1b B12).
  private let writeLock = NSLock()
  private var reaping = false
  private var reaped = false
  private var cachedTermination: PTYTermination?
  #if DEBUG
  /// Runs between a paste's wait for the empty input queue and its taking the write lock (internal test
  /// support, Debug builds only: `setAfterEmptyInputWaitForTesting`).
  private var afterEmptyInputWait: (@Sendable () -> Void)?
  /// Told of every byte that went into the PTY (`setWriteObserver`, Debug builds only).
  private var writeObserver: (@Sendable (Data, WritePath) -> Void)?
  #endif

  public init(sessionID: UUID = UUID(), configuration: Configuration) {
    self.sessionID = sessionID
    self.configuration = configuration
  }

  /// Safety net for the fd (item 10): if no read loop ever closed `masterFD` (e.g. `terminate()` was
  /// called without a reader), close it here. `deinit` runs only when nothing references the session,
  /// so no reader can be touching `masterFD` concurrently — this close is race-free.
  deinit {
    if masterFD >= 0 { close(masterFD) }
  }

  /// Spawn the child onto a fresh PTY. Non-blocking — it returns once the child is forked, not once it
  /// has exec'd (sessions launch on the main thread; the child's fd-close loop can take a second under
  /// load). Call `readAll` to consume output; `childPID` is valid at once, the identity via
  /// `execIdentity(waitingUpTo:)`.
  public func start() throws {
    guard !started else { throw PTYSessionError.alreadyStarted }
    switch configuration.mechanism {
    case .forkptyControllingTerminal:
      let handshake = try startForkpty()
      started = true
      // P3: bind teardown to THIS process — the harness image, never the forked copy of this process —
      // so read the identity only after the exec handshake, on a waiter thread.
      let pid = childPID
      Thread.detachNewThread { [self] in
        handshake.awaitExec()
        publishExecIdentity(ProcessIdentity.capture(pid: pid))
      }
    case .posixSpawnSessionOnly:
      try startPosixSpawnSessionOnly()
      started = true
      publishExecIdentity(ProcessIdentity.capture(pid: childPID))  // posix_spawn returns after exec
    }
  }

  /// The child's identity as read right after it exec'd. Waits (bounded) for the exec handshake; nil
  /// when it did not arrive in time, or the child was already gone when it did.
  public func execIdentity(waitingUpTo timeout: TimeInterval) -> ProcessIdentity? {
    let deadline = Date(timeIntervalSinceNow: timeout)
    execIdentityReady.lock()
    defer { execIdentityReady.unlock() }
    while !isExecIdentityPublished {
      if !execIdentityReady.wait(until: deadline) { break }
    }
    return childIdentity
  }

  /// How long a caller that needs the identity waits for the exec handshake at most.
  public static let execIdentityTimeout = TimeInterval(execIdentityWaitMilliseconds) / 1_000

  /// SIGKILL a child whose identity is not known yet (still between fork and exec): by pid, and by its
  /// process group once it leads one (forkpty's `login_tty` runs `setsid` first thing). Safe without an
  /// identity because it acts only while the child is NOT reaped: an unreaped child — alive, or a
  /// zombie — still holds its pid, so the pid (and a group it leads) cannot belong to anyone else. Under
  /// `stateLock`, so the read loop cannot start its reap in between. Returns whether it signaled.
  @discardableResult
  public func killUnreapedChild() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard started, childPID > 0, !reaping, !reaped else { return false }
    if getpgid(childPID) == childPID { killpg(childPID, SIGKILL) }
    kill(childPID, SIGKILL)
    return true
  }

  private func publishExecIdentity(_ identity: ProcessIdentity?) {
    execIdentityReady.lock()
    childIdentity = identity
    isExecIdentityPublished = true
    execIdentityReady.broadcast()
    execIdentityReady.unlock()
  }

  // MARK: Spawn — chosen mechanism

  /// Forks the child and returns its exec handshake; the caller waits on it off this thread.
  private func startForkpty() throws -> ExecHandshake {
    var winsize = makeWinsize()
    var master: Int32 = -1

    let argv = CStringArray([configuration.harnessPath] + configuration.arguments)
    let envp = CStringArray(configuration.environment.map { "\($0.key)=\($0.value)" })
    // strdup the cwd BEFORE the fork (plain C memory survives fork); the child only runs syscalls.
    let cwdCString = configuration.workingDirectory.map { strdup($0) } ?? nil
    // Computed BEFORE the fork: the child may only run async-signal-safe calls.
    let closeLimit = Self.inheritedDescriptorCloseLimit()
    // Exec handshake: the child keeps the close-on-exec write end through its close loop, so `execve`
    // closes it and the parent reads EOF only once the harness image is running.
    let handshake = try ExecHandshake()
    #if DEBUG
    let holdFD = configuration.holdBeforeExecForTesting
    #else
    let holdFD: Int32 = -1
    #endif
    // The child's signals start clean: every disposition default, none blocked. Most programs, Claude
    // among them, reset neither themselves, and both survive exec.
    // - Mask: a fork copies the calling thread's mask. On GCD / Swift concurrency threads macOS blocks
    //   20 signals, every asynchronous one: SIGWINCH, SIGINT, SIGTERM, SIGHUP, SIGCHLD, SIGALRM,
    //   SIGTSTP, SIGCONT and SIGUSR1/2 among them. A session started there (Relaunch, Own copy) never
    //   heard a resize.
    // - Dispositions: an ignored signal stays ignored. An app started with `&` by a non-interactive
    //   shell (Scripts/snapshot.sh) ignores SIGINT and SIGQUIT, and so did every session child.
    // The reset runs BEFORE the unblock: the app's own handlers are still installed in the child until
    // exec, so a signal pending at the unblock meets the default action, never an app handler.
    var defaultAction = sigaction()
    defaultAction.__sigaction_u.__sa_handler = SIG_DFL
    let signalLimit = NSIG
    var unblockedMask = sigset_t()

    let pid: pid_t
    if configuration.lineDiscipline == .raw {
      var termios = makeRawTermios()
      pid = forkpty(&master, nil, &termios, &winsize)
    } else if var cooked = Self.defaultCookedTermios {
      // `.defaultCooked`: the system default line discipline (ONLCR active) plus IUTF8.
      pid = forkpty(&master, nil, &cooked, &winsize)
    } else {
      pid = forkpty(&master, nil, nil, &winsize)
    }

    if pid == 0 {
      // CHILD. Async-signal-safe only: argv/envp/cwd were malloc'd before the fork; close/chdir/
      // sigaction/sigprocmask/execve/_exit are syscalls. No Swift allocation, logging, or ARC traffic
      // runs here, and the loops are `while` over a plain Int32 (a `for … in` range can call generic
      // stdlib code in a debug build).
      //
      // Close every inherited fd above the slave's 0/1/2. Without this the session holds whatever the
      // app has open without FD_CLOEXEC — another session's master (so that session never sees its
      // hangup), a pipe end another child is waiting on for EOF, files, sockets. macOS has no public
      // `closefrom`, and closing an unused number is a cheap EBADF, so a plain loop is the simplest
      // correct option.
      var fd: Int32 = STDERR_FILENO + 1
      while fd < closeLimit {
        if fd != handshake.writeEnd && fd != holdFD { close(fd) }
        fd += 1
      }
      if let cwdCString {
        // Fail CLOSED: if a working directory was requested but the child cannot enter it, do NOT exec
        // in the wrong directory (that would run the session outside its seeded workspace).
        if chdir(cwdCString) != 0 { _exit(126) }
      }
      #if DEBUG
      if holdFD >= 0 {
        var byte: UInt8 = 0
        _ = read(holdFD, &byte, 1)  // test seam only: wait for the test to release the child
      }
      #endif
      var signalNumber: Int32 = 1
      while signalNumber < signalLimit {
        if signalNumber != SIGKILL && signalNumber != SIGSTOP { sigaction(signalNumber, &defaultAction, nil) }
        signalNumber += 1
      }
      sigprocmask(SIG_SETMASK, &unblockedMask, nil)
      execve(argv.pointer[0], argv.pointer, envp.pointer)
      _exit(127)  // exits close the write end too: the parent's wait ends either way
    }

    argv.free()
    envp.free()
    if let cwdCString { Darwin.free(cwdCString) }
    if pid < 0 {
      handshake.closeBothEnds()
      throw PTYSessionError.forkptyFailed(errno)
    }
    Self.markCloseOnExec(master)
    Self.markNonBlocking(master)
    masterFD = master
    childPID = pid
    return handshake
  }

  /// One past the highest fd number this process can hold: the soft `RLIMIT_NOFILE`, clamped by the
  /// kernel's per-process ceiling (`kern.maxfilesperproc`), which also tames an `RLIM_INFINITY` soft
  /// limit. Allocates nothing the child uses, so call it before the fork.
  static func inheritedDescriptorCloseLimit() -> Int32 {
    var kernelCeiling: Int32 = 0
    var size = MemoryLayout<Int32>.size
    if sysctlbyname("kern.maxfilesperproc", &kernelCeiling, &size, nil, 0) != 0 || kernelCeiling <= 0 {
      kernelCeiling = fallbackDescriptorCeiling
    }
    var limit = rlimit()
    // RLIM_INFINITY is the largest rlim_t, so `min` clamps it to the kernel ceiling too.
    guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return kernelCeiling }
    return Int32(min(limit.rlim_cur, rlim_t(kernelCeiling)))
  }

  /// Mark the master close-on-exec in the parent. The session's own child never needs it (it has the
  /// slave on 0/1/2), and other spawners in the app — Foundation `Process`, git runners, raw
  /// `posix_spawn` — do not close fds for us, so an inheritable master would leak into their children
  /// and hold this session's PTY open. FD_CLOEXEC only affects exec; the parent's reads and writes are
  /// unchanged. forkpty has no atomic close-on-exec flag, so a spawn on another thread in the instant
  /// before this call can still inherit the master; other PTY sessions are covered by their close loop.
  private static func markCloseOnExec(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFD)
    if flags >= 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
  }

  // MARK: Spawn — rejected mechanism (executable negative control)

  private func startPosixSpawnSessionOnly() throws {
    var master: Int32 = -1
    var slave: Int32 = -1
    var nameBuffer = [CChar](repeating: 0, count: ptySlaveNameBufferSize)
    var winsize = makeWinsize()

    let openResult: Int32
    if configuration.lineDiscipline == .raw {
      var termios = makeRawTermios()
      openResult = openpty(&master, &slave, &nameBuffer, &termios, &winsize)
    } else if var cooked = Self.defaultCookedTermios {
      openResult = openpty(&master, &slave, &nameBuffer, &cooked, &winsize)
    } else {
      openResult = openpty(&master, &slave, &nameBuffer, nil, &winsize)
    }
    guard openResult == 0 else { throw PTYSessionError.openptyFailed(errno) }
    // The slave too: the child opens it by path, so no spawner — including this one — should inherit it.
    Self.markCloseOnExec(master)
    Self.markCloseOnExec(slave)
    let slavePath = String(decoding: nameBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)

    var attributes = posix_spawnattr_t(nil as OpaquePointer?)
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // CLOEXEC_DEFAULT: the child gets only the fds the file actions below set up (0/1/2).
    // SETSIGMASK / SETSIGDEF: clean signals, as the forkpty child gets them — none blocked, every
    // disposition default.
    var unblockedMask = sigset_t()
    var everySignal = sigset_t()
    sigfillset(&everySignal)
    posix_spawnattr_setsigmask(&attributes, &unblockedMask)
    posix_spawnattr_setsigdefault(&attributes, &everySignal)
    posix_spawnattr_setflags(
      &attributes,
      commandOSPosixSpawnSetSID | commandOSPosixSpawnCloexecDefault
        | Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETSIGDEF))

    var fileActions = posix_spawn_file_actions_t(nil as OpaquePointer?)
    posix_spawn_file_actions_init(&fileActions)
    defer { posix_spawn_file_actions_destroy(&fileActions) }
    // First tty open AFTER SETSID — but on macOS this does NOT confer a controlling terminal.
    posix_spawn_file_actions_addopen(&fileActions, 0, slavePath, O_RDWR, 0)
    posix_spawn_file_actions_adddup2(&fileActions, 0, 1)
    posix_spawn_file_actions_adddup2(&fileActions, 0, 2)
    posix_spawn_file_actions_addclose(&fileActions, master)
    posix_spawn_file_actions_addclose(&fileActions, slave)

    let argv = CStringArray([configuration.harnessPath] + configuration.arguments)
    let envp = CStringArray(configuration.environment.map { "\($0.key)=\($0.value)" })
    defer { argv.free(); envp.free() }

    var pid: pid_t = -1
    let rc = posix_spawn(&pid, configuration.harnessPath, &fileActions, &attributes, argv.pointer, envp.pointer)
    close(slave)
    guard rc == 0 else {
      close(master)
      throw PTYSessionError.posixSpawnFailed(rc)
    }
    Self.markNonBlocking(master)
    masterFD = master
    childPID = pid
  }

  // MARK: Read loop

  /// Read the master to EOF, delivering each read as an ordered frame, then reap the child. Blocking;
  /// run it on a background queue and bound the wait with a timeout at the call site.
  @discardableResult
  public func readAll(sink: (TerminalFrame) -> Void) throws -> PTYTermination {
    guard started, masterFD >= 0 else { throw PTYSessionError.notStarted }
    var sequence: UInt64 = 0
    var buffer = [UInt8](repeating: 0, count: configuration.readBufferSize)
    var outcome: ReadOutcome = .cleanEOF

    readLoop: while true {
      let bytesRead = buffer.withUnsafeMutableBytes { raw in
        read(masterFD, raw.baseAddress, configuration.readBufferSize)
      }
      if bytesRead < 0 {
        let errnoValue = errno
        // EINTR: retry. EAGAIN: the non-blocking master (N1) has nothing yet — wait on `poll`, then
        // read again. Everything else ends the stream, but the taxonomy is preserved (R1): EIO is
        // the macOS slave-closed EOF; any other errno is surfaced as a genuine error, never silently
        // folded into EOF.
        if errnoValue == EINTR { continue }
        if errnoValue == EAGAIN || errnoValue == EWOULDBLOCK {
          var target = pollfd(fd: masterFD, events: Int16(POLLIN), revents: 0)
          _ = poll(&target, 1, -1)
          continue
        }
        outcome = Self.classifyReadError(errnoValue)
        break readLoop
      }
      if bytesRead == 0 { outcome = .cleanEOF; break readLoop }

      let monotonic = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
      // MUTATION POINT 2 (read length): the full count of bytes this read returned. Truncating it
      // (e.g. `bytesRead - 1`) drops a byte per read — caught by the 100 MB checksum test.
      let count = bytesRead
      // MUTATION POINT 4 (byte fidelity): the payload is the verbatim bytes. Routing it through a
      // String round-trip (`Data(String(decoding:as:UTF8.self).utf8)`) rewrites invalid/partial
      // scalars and reorders combining marks — caught by the split-code-point, combining, and emoji
      // tests, which compare raw bytes.
      let payload = Data(buffer[0..<count])
      // MUTATION POINT 7 (bracketed paste): wrappers pass through untouched. Stripping ESC[200~ /
      // ESC[201~ here is caught by the bracketed-paste test.
      let frameBytes = payload
      let frame = TerminalFrame(
        sessionID: sessionID,
        sequence: sequence,
        monotonicNanoseconds: monotonic,
        bytes: frameBytes)
      sequence &+= 1
      // MUTATION POINT 1 (no frame drop) & MUTATION POINT 3 (in-order delivery): deliver every frame
      // exactly once, in read order. Skipping a `sink(frame)` (drop) or buffering to swap adjacent
      // frames (reorder) is caught by the ordering/continuity test's strict sequence + reconstruction
      // assertions.
      sink(frame)
    }

    // Fail closed (P1): if the child could not be reaped, surface it rather than fabricate a clean exit.
    guard let termination = reapChild(readOutcome: outcome) else {
      throw PTYSessionError.reapFailed
    }
    return termination
  }

  /// Classify a read `errno` into the R1 taxonomy. Pure and directly tested: EIO is the macOS
  /// slave-closed EOF; any other errno is a genuine `readError`. Collapsing this to always return
  /// `.slaveClosed` is the mutation the classifier test catches.
  static func classifyReadError(_ errnoValue: Int32) -> ReadOutcome {
    errnoValue == EIO ? .slaveClosed : .readError(errnoValue)
  }

  // MARK: Window size

  /// Deliver a window-size change to the child via the master. On the chosen mechanism this reaches
  /// the child as `SIGWINCH` because the child is the foreground process group of its controlling
  /// terminal.
  ///
  /// Synchronized (R3): safe to call from a thread other than the read loop. Takes `stateLock` so a
  /// resize cannot race the master-fd close during teardown.
  public func resize(rows: UInt16, columns: UInt16) throws {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard started, masterFD >= 0 else { throw PTYSessionError.notStarted }
    var winsize = Darwin.winsize(ws_row: rows, ws_col: columns, ws_xpixel: 0, ws_ypixel: 0)
    // MUTATION POINT 6 (window resize): the TIOCSWINSZ ioctl. Skipping it means the child never
    // observes SIGWINCH — caught by the SIGWINCH-observation test.
    let rc = ioctl(masterFD, TIOCSWINSZ, &winsize)
    guard rc == 0 else { throw PTYSessionError.resizeFailed(errno) }
  }

  /// The terminal's size now (`TIOCGWINSZ` on the master): the last `resize`, or the initial size. A
  /// rotation starts its successor at its cell's size from this. nil before start or after teardown.
  /// Synchronized like `resize`, so the fd cannot be closed mid-call.
  public func windowSize() -> (rows: UInt16, columns: UInt16)? {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard started, masterFD >= 0 else { return nil }
    var winsize = Darwin.winsize()
    guard ioctl(masterFD, TIOCGWINSZ, &winsize) == 0 else { return nil }
    return (winsize.ws_row, winsize.ws_col)
  }

  /// The terminal's foreground process group (`tcgetpgrp` on the master): the program the terminal is
  /// talking to right now — a shell's job, or the shell itself. nil before start or after teardown.
  /// Synchronized like `resize`, so the fd cannot be closed mid-call.
  public func foregroundProcessGroup() -> pid_t? {
    stateLock.lock()
    defer { stateLock.unlock() }
    guard started, masterFD >= 0 else { return nil }
    let group = tcgetpgrp(masterFD)
    return group > 0 ? group : nil
  }

  // MARK: Input (Task 5 additive — safe-boundary prompt injection)

  /// Write bytes to the child through the PTY master — the INPUT direction of the same fd the read loop
  /// drains. Additive for Task 5's `safePointPromptInjection` (O-3): the Session Host injects an envelope
  /// into a live session's input at a confirmed safe boundary (herdr bracketed-paste honesty + delayed
  /// Enter live one layer up, in `ClaudePromptBoundaryLiveTransport`). A PTY master is full-duplex, so a
  /// write races nothing in the read loop: the kernel serializes it against the child's own reads, and
  /// this path touches none of the reader's frame/reap state.
  ///
  /// Cross-thread contract (R3, mirrors the read loop): snapshot `masterFD` under `stateLock` — so it
  /// cannot race the teardown close/recycle — then write OUTSIDE the lock. A blocking write must never
  /// hold `stateLock`, or it could stall a concurrent `terminate()`/`resize()` that needs it. During an
  /// active injection the session is alive and no teardown is closing the fd, exactly the window in which
  /// the read loop, too, reads the fd unlocked. Writes the FULL buffer, retrying short writes and EINTR;
  /// a genuine write error throws `writeFailed(errno)` rather than silently dropping bytes. The owner's
  /// keys and pastes come this way: they never wait for the child's input queue to empty (review-cl1b
  /// LOW-4) — only `write(_:within:)`'s pastes do, and never while they hold the write lock.
  public func write(_ data: Data) throws {
    stateLock.lock()
    let fd = (started && masterFD >= 0) ? masterFD : -1
    stateLock.unlock()
    guard fd >= 0 else { throw PTYSessionError.notStarted }
    if data.isEmpty { return }
    // One write at a time, whole (review-i1b B12): keys, the read loop's color replies and automation's
    // pastes never interleave inside one another.
    writeLock.lock()
    defer { writeLock.unlock() }
    #if DEBUG
    try observingWrite(data, path: .plain) { try Self.writeWhole(data, to: fd, deadline: nil, progress: $0) }
    #else
    try Self.writeWhole(data, to: fd, deadline: nil)
    #endif
  }

  /// Writes `data` whole within `seconds`, or throws `writeTimedOut` (review-i1b B1): a child that
  /// stopped reading can never wedge the caller. It waits for the session's write lock until the
  /// deadline, then writes as `write(_:)` does — whole remaining spans, waiting on `poll` whenever the
  /// non-blocking master is full — until the deadline.
  ///
  /// Automation's pastes come this way. One that starts with a paste's start marker goes into an empty
  /// input queue (V1h delta 3): the kernel takes as much of a write as the queue (about 1 KB) has room
  /// for, so with 1 or 2 bytes free it took `ESC` or `ESC[` alone — and Claude reads a lone `ESC` that
  /// waits about 50 ms as the Escape key, losing the paste's first ~2 KB. It waits for the empty queue
  /// before it takes the write lock, so the owner's keys never wait behind it (review-cl1b LOW-4); if a
  /// write queued bytes meanwhile, it lets the lock go and waits again. Past the deadline, nothing of the
  /// paste was written.
  public func write(_ data: Data, within seconds: TimeInterval) throws {
    stateLock.lock()
    let fd = (started && masterFD >= 0) ? masterFD : -1
    stateLock.unlock()
    guard fd >= 0 else { throw PTYSessionError.notStarted }
    if data.isEmpty { return }
    let deadline = Date().addingTimeInterval(seconds)
    let startsPaste = data.starts(with: Self.pasteStart)
    while true {
      if startsPaste {
        try Self.waitForEmptyInput(fd, deadline: deadline)
        #if DEBUG
        stateLock.lock()
        let hook = afterEmptyInputWait
        stateLock.unlock()
        hook?()
        #endif
      }
      guard writeLock.lock(before: deadline) else { throw PTYSessionError.writeTimedOut(written: 0) }
      if startsPaste, let queued = Self.queuedInputBytes(fd), queued > 0 {
        writeLock.unlock()
        continue
      }
      defer { writeLock.unlock() }
      #if DEBUG
      try observingWrite(data, path: .bounded) { try Self.writeWhole(data, to: fd, deadline: deadline, progress: $0) }
      #else
      try Self.writeWhole(data, to: fd, deadline: deadline)
      #endif
      return
    }
  }

  /// Writes all of `data` to the non-blocking master (review-i1b round 2, N1): each `write` call takes
  /// everything still to go, so a bracketed paste's start marker and its first chunk go in ONE call and
  /// a reader sees whole spans, never the byte-at-a-time trickle that split `ESC[200~`. A full master
  /// (`EAGAIN`) waits on `poll` — forever without a deadline, until it otherwise. A paste's start marker
  /// always begins a write call of its own (V1h delta 3); only `write(_:within:)` waits for the empty
  /// queue first, and only before a write that starts with one.
  static func writeWhole(
    _ data: Data, to fd: Int32, deadline: Date?, progress: UnsafeMutablePointer<Int>? = nil
  ) throws {
    try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      guard let base = raw.baseAddress else { return }
      let pasteStarts = pasteStartOffsets(in: raw)
      var offset = 0
      let total = raw.count
      while offset < total {
        if let deadline, deadline.timeIntervalSinceNow <= 0 { throw PTYSessionError.writeTimedOut(written: offset) }
        let end = pasteStarts.first { $0 > offset } ?? total
        // MUTATION POINT (input write): write the FULL span. Truncating the byte count (e.g.
        // `let total = raw.count - 1`) drops the last byte — the child echoes 54 of 55 bytes and the
        // write round-trip test's byte-exact echo assertion goes RED (recorded in the messaging report).
        let written = Darwin.write(fd, base + offset, end - offset)
        if written >= 0 {
          offset += written
          progress?.pointee = offset
          continue
        }
        let errnoValue = errno
        if errnoValue == EINTR { continue }
        guard errnoValue == EAGAIN || errnoValue == EWOULDBLOCK else { throw PTYSessionError.writeFailed(errnoValue) }
        var target = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&target, 1, pollTimeoutMilliseconds(until: deadline))
        if ready < 0, errno != EINTR { throw PTYSessionError.writeFailed(errno) }
        if ready > 0, target.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { throw PTYSessionError.writeFailed(EIO) }
      }
    }
  }

  static let pasteStart: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E]  // ESC [ 2 0 0 ~
  static let emptyInputPollMicroseconds: useconds_t = 1_000

  /// Where each bracketed paste starts in `bytes`, in order.
  static func pasteStartOffsets(in bytes: UnsafeRawBufferPointer) -> [Int] {
    guard bytes.count >= pasteStart.count else { return [] }
    return (0...(bytes.count - pasteStart.count)).filter { offset in
      bytes[offset] == pasteStart[0] && pasteStart.indices.allSatisfy { bytes[offset + $0] == pasteStart[$0] }
    }
  }

  /// Waits until the child has read everything queued for it, at most until `deadline`: past it, nothing
  /// of the paste was written (`writeTimedOut`). A master whose queue can't be read waits for nothing.
  static func waitForEmptyInput(_ fd: Int32, deadline: Date) throws {
    while let queued = queuedInputBytes(fd), queued > 0 {
      guard Date() < deadline else { throw PTYSessionError.writeTimedOut(written: 0) }
      usleep(emptyInputPollMicroseconds)
    }
  }

  /// The bytes written to the master that the child has not read yet: `FIONREAD` on a macOS master
  /// counts the slave's input queue. nil when it can't be read.
  static func queuedInputBytes(_ fd: Int32) -> Int? {
    var count: Int32 = 0
    return ioctl(fd, fionread, &count) == 0 ? Int(count) : nil
  }

  /// `FIONREAD`, `_IOR('f', 127, int)`: a C macro Swift does not import.
  static let fionread: UInt = 0x4004_667F

  /// `poll`'s timeout for `deadline`: -1 (wait) with none, else the milliseconds left, rounded up and
  /// saturated at `Int32.max` (a deadline weeks away must not trap).
  static func pollTimeoutMilliseconds(until deadline: Date?, now: Date = Date()) -> Int32 {
    guard let deadline else { return -1 }
    let milliseconds = (deadline.timeIntervalSince(now) * 1000).rounded(.up)
    guard milliseconds > 0 else { return 0 }
    return milliseconds >= Double(Int32.max) ? Int32.max : Int32(milliseconds)
  }

  /// The master is non-blocking (N1): reads wait on `poll`, writes go out as whole spans.
  private static func markNonBlocking(_ fd: Int32) {
    let flags = fcntl(fd, F_GETFL)
    if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
  }

  // MARK: Teardown

  /// Bounded cross-thread teardown (R3): identity-validated SIGTERM → grace → SIGKILL of the child,
  /// then a bounded reap. Callable from any thread and idempotent — if the read loop already reaped,
  /// the cached termination is returned. Throws `identityMismatch` (P3) if the live process no longer
  /// matches the identity captured at spawn (never a blind kill), or `reapFailed` never — a reap that
  /// cannot be confirmed returns nil, not a fabricated exit.
  @discardableResult
  public func terminate(gracePeriod: TimeInterval = 0.25) throws -> PTYTermination? {
    let pid = childPID
    guard pid > 0 else { return cachedTerminationSnapshot() }
    if isReaped() { return cachedTerminationSnapshot() }

    // P3: validate identity before EACH signal; a mismatch refuses rather than risk a recycled pid.
    try signalIfAuthorized(pid, SIGTERM)
    if !waitForExitOrReap(pid, timeout: gracePeriod) {
      try signalIfAuthorized(pid, SIGKILL)
      _ = waitForExitOrReap(pid, timeout: gracePeriod)
    }
    // Bounded reap (P2): the WNOHANG poll never blocks holding the lock.
    let termination = reapOnce(readOutcome: .slaveClosed, blocking: false, budget: gracePeriod)
    // NOTE (item 10): terminate() does NOT close `masterFD`. The read loop owns that fd and reads it
    // unlocked per iteration; a cross-thread close here would race that read (and could recycle the fd
    // number under it). The fd is closed by the read loop's own `reapChild`, or — if no read loop ever
    // ran — by `deinit` (which runs only when no reader can still reference the session). No leak, no
    // race.
    return termination
  }

  /// P3: signal `pid` only if the live process still matches the identity captured at spawn. A gone
  /// child is a no-op (the reap confirms it); a MISMATCH throws — never a blind kill of a recycled pid.
  private func signalIfAuthorized(_ pid: pid_t, _ sig: Int32) throws {
    guard let recorded = execIdentity(waitingUpTo: Self.execIdentityTimeout) else {
      throw PTYSessionError.identityMismatch
    }
    guard let live = ProcessIdentity.capture(pid: pid) else { return }  // already gone; nothing to signal
    guard recorded.authorizesSignal(matching: live) else { throw PTYSessionError.identityMismatch }
    kill(pid, sig)
  }

  private func reapChild(readOutcome: ReadOutcome) -> PTYTermination? {
    closeMaster()
    // The read loop has nothing else to do; it may block until the child dies. A cross-thread
    // terminate() can still signal because the wait does NOT hold `stateLock`.
    return reapOnce(readOutcome: readOutcome, blocking: true, budget: 0)
  }

  /// Reap the child exactly once. The single `waitpid` runs WITHOUT `stateLock` held (P2): a blocking
  /// wait under the lock would deadlock a cross-thread `terminate()` that must still be able to signal
  /// the child (a child that closed its slave fds but keeps running is exactly this corner). A one-shot
  /// `reaping` claim guarantees a single waiter; other callers wait (bounded) for the published result.
  /// Fails closed (P1): returns nil if `waitpid` does not return the child pid — never a fabricated
  /// clean exit. `blocking` = the read loop (waits until death); `!blocking` = a bounded caller
  /// (terminate), which WNOHANG-polls within `budget`.
  private func reapOnce(readOutcome: ReadOutcome, blocking: Bool, budget: TimeInterval) -> PTYTermination? {
    stateLock.lock()
    if let cached = cachedTermination { stateLock.unlock(); return cached }
    if reaping {
      stateLock.unlock()
      return awaitCachedTermination(budget: max(budget, 0.25))
    }
    reaping = true
    stateLock.unlock()

    var status: Int32 = 0
    var result: pid_t = -1
    if blocking {
      while true {
        result = waitpid(childPID, &status, 0)
        if result == -1 && errno == EINTR { continue }
        break
      }
    } else {
      let deadline = monotonicNanoseconds() + UInt64(max(budget, 0) * 1_000_000_000)
      while true {
        result = waitpid(childPID, &status, WNOHANG)
        if result == -1 && errno == EINTR { continue }
        if result == 0 && monotonicNanoseconds() < deadline {
          usleep(2_000)
          continue
        }
        break
      }
    }

    stateLock.lock()
    defer { stateLock.unlock() }
    reaping = false
    if let cached = cachedTermination { return cached }
    guard let termination = Self.terminationFromWaitpid(
      result: result, childPID: childPID, status: status, readOutcome: readOutcome)
    else {
      return nil  // P1: fail closed — reap not confirmed.
    }
    cachedTermination = termination
    reaped = true
    return termination
  }

  /// Build the termination from a `waitpid` result, or nil if it did not reap our child (P1 fail-closed
  /// guard). Pure and directly tested: dropping the `result == childPID` check fabricates a clean
  /// exit(0) on a failed wait.
  static func terminationFromWaitpid(
    result: pid_t, childPID: pid_t, status: Int32, readOutcome: ReadOutcome
  ) -> PTYTermination? {
    guard result == childPID else { return nil }
    if (status & 0o177) == 0 {
      return PTYTermination(reason: .exit, status: (status >> 8) & 0xFF, readOutcome: readOutcome)
    } else {
      return PTYTermination(reason: .uncaughtSignal, status: status & 0o177, readOutcome: readOutcome)
    }
  }

  private func awaitCachedTermination(budget: TimeInterval) -> PTYTermination? {
    let deadline = monotonicNanoseconds() + UInt64(max(budget, 0) * 1_000_000_000)
    while monotonicNanoseconds() < deadline {
      if let cached = cachedTerminationSnapshot() { return cached }
      usleep(2_000)
    }
    return cachedTerminationSnapshot()
  }

  private func monotonicNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

  #if DEBUG
  /// Which write call put bytes in: `write(_:)` (keys, focus and mouse reports, the terminal's answers) or
  /// `write(_:within:)` (automation's pastes and Enter, a staged successor's cursor answer).
  public enum WritePath: String, Sendable {
    case plain
    case bounded
  }

  /// Debug builds only (lane-prec's PTY tap): `observer` is told of every byte that goes into the PTY, from
  /// any writer, in write order — under the write lock, right after the write — with the call it came
  /// through. A write that failed part way reports the part that went in. Nil stops it.
  public func setWriteObserver(_ observer: (@Sendable (Data, WritePath) -> Void)?) {
    stateLock.lock()
    writeObserver = observer
    stateLock.unlock()
  }

  /// Runs `write` (holding the write lock) and tells the observer what went in. `write` is handed a counter
  /// of the bytes it has written, for the part of a write that failed.
  private func observingWrite(
    _ data: Data, path: WritePath, _ write: (UnsafeMutablePointer<Int>) throws -> Void
  ) throws {
    stateLock.lock()
    let observer = writeObserver
    stateLock.unlock()
    var written = 0
    guard let observer else { return try write(&written) }
    do {
      try write(&written)
      observer(data, path)
    } catch {
      if written > 0 { observer(data.prefix(written), path) }
      throw error
    }
  }

  /// Internal test support (reached via `@testable`): `hook` runs after a paste's wait for the empty input
  /// queue, before it takes the write lock — where another write can land (review-cl1b LOW-c).
  func setAfterEmptyInputWaitForTesting(_ hook: (@Sendable () -> Void)?) {
    stateLock.lock()
    afterEmptyInputWait = hook
    stateLock.unlock()
  }

  /// Internal test support (reached via `@testable`): overwrite the identity `terminate()` validates
  /// against, to simulate a recycled pid — the signal must then be refused (P3).
  func setChildIdentityForTesting(_ identity: ProcessIdentity?) {
    _ = execIdentity(waitingUpTo: Self.execIdentityTimeout)  // the waiter must not overwrite it later
    publishExecIdentity(identity)
  }
  #endif

  private func closeMaster() {
    stateLock.lock()
    defer { stateLock.unlock() }
    if masterFD >= 0 {
      close(masterFD)
      masterFD = -1
    }
  }

  #if DEBUG
  /// Internal test support (reached via `@testable`): the live master fd, so a test can check its flags.
  var masterFileDescriptorForTesting: Int32 {
    stateLock.lock()
    defer { stateLock.unlock() }
    return masterFD
  }
  #endif

  private func isReaped() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return reaped
  }

  private func cachedTerminationSnapshot() -> PTYTermination? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return cachedTermination
  }

  /// Poll (bounded) until the child is reaped by whoever is reaping, or is no longer alive. Returns
  /// true if it has exited/been reaped within the timeout.
  private func waitForExitOrReap(_ pid: pid_t, timeout: TimeInterval) -> Bool {
    let deadlineNanos = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + UInt64(timeout * 1_000_000_000)
    while clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadlineNanos {
      if isReaped() { return true }
      if kill(pid, 0) != 0 && errno == ESRCH { return true }
      usleep(5_000)
    }
    return isReaped() || (kill(pid, 0) != 0 && errno == ESRCH)
  }

  // MARK: Helpers

  private func makeWinsize() -> Darwin.winsize {
    Darwin.winsize(
      ws_row: configuration.initialRows,
      ws_col: configuration.initialColumns,
      ws_xpixel: 0,
      ws_ypixel: 0)
  }

  /// The system's default cooked line discipline — read from a scratch PTY, so it is exactly what a
  /// nil termios would give — plus IUTF8, so the kernel's line editor erases a whole UTF-8 character
  /// on Backspace instead of one byte of it. Nil (fall back to the plain default) if no PTY opens.
  static let defaultCookedTermios: termios? = {
    var master: Int32 = -1
    var slave: Int32 = -1
    guard openpty(&master, &slave, nil, nil, nil) == 0 else { return nil }
    defer {
      close(slave)
      close(master)
    }
    var cooked = termios()
    guard tcgetattr(slave, &cooked) == 0 else { return nil }
    cooked.c_iflag |= tcflag_t(IUTF8)
    return cooked
  }()

  private func makeRawTermios() -> termios {
    var raw = termios()
    cfmakeraw(&raw)
    // MUTATION POINT 5 (CRLF translation): OPOST stays cleared in the raw leg so 0x0A is not rewritten
    // to 0x0D 0x0A. Re-enabling output post-processing here (`raw.c_oflag |= OPOST | ONLCR`) corrupts
    // the master stream — caught by the 100 MB raw-mode checksum test.
    raw.c_oflag &= ~tcflag_t(OPOST)
    return raw
  }
}

/// A malloc-backed, NULL-terminated C string array whose pointers survive `fork` unchanged (plain C
/// memory, not Swift-managed), so the child can hand them to `execve` without touching the Swift
/// allocator between fork and exec.
private final class CStringArray {
  let pointer: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
  private let count: Int

  init(_ strings: [String]) {
    count = strings.count
    pointer = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: count + 1)
    for (index, string) in strings.enumerated() {
      pointer[index] = strdup(string)
    }
    pointer[count] = nil
  }

  func free() {
    for index in 0..<count {
      Darwin.free(pointer[index])
    }
    pointer.deallocate()
  }
}
