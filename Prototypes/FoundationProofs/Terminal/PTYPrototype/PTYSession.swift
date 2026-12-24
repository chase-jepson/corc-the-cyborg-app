import Darwin
import Foundation

// POSIX_SPAWN_SETSID makes a posix_spawn child a session leader. It is not always surfaced through the
// Darwin overlay, so pin the documented macOS value (spawn.h) when the symbol is absent.
private let commandOSPosixSpawnSetSID: Int16 = 0x0400

// The slave device name from `openpty` (e.g. `/dev/ttysNNN`) fits comfortably; PATH_MAX-class buffer.
private let ptySlaveNameBufferSize = 128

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
/// `childPID`, `childIdentity` (except the internal `setChildIdentityForTesting` seam), and the
/// `configuration`.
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
  /// The child's identity captured at spawn (P3). `terminate()` re-validates the live process against
  /// it before every signal, so a recycled pid is never signaled.
  private var childIdentity: ProcessIdentity?
  private let configuration: Configuration
  private var masterFD: Int32 = -1
  private var started = false

  // 4b cross-thread contract (R3): `stateLock` serializes the mutable state (`masterFD`, the reap
  // flags, `cachedTermination`) so `terminate()` may be called from a thread OTHER than the read loop
  // without a race. `reaping` is a one-shot claim so exactly one thread runs the (lock-free) `waitpid`;
  // `reaped` + `cachedTermination` publish that single reap to every caller.
  private let stateLock = NSLock()
  private var reaping = false
  private var reaped = false
  private var cachedTermination: PTYTermination?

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

  /// Spawn the child onto a fresh PTY. Non-blocking; call `readAll` to consume output.
  public func start() throws {
    guard !started else { throw PTYSessionError.alreadyStarted }
    switch configuration.mechanism {
    case .forkptyControllingTerminal:
      try startForkpty()
    case .posixSpawnSessionOnly:
      try startPosixSpawnSessionOnly()
    }
    // P3: bind teardown to THIS process. Captured once, right after the child pid is known — waiting
    // out the fork→exec window in which `proc_pidpath` can transiently report the pre-exec image.
    childIdentity = captureStableChildIdentity()
    started = true
  }

  /// Capture the child's identity, tolerating the brief fork→exec race: `proc_pidpath` can momentarily
  /// report the parent image the child was forked from, before `execve` replaces it with the harness.
  /// Poll (bounded) until the captured executable matches the binary we actually spawned. `execve`
  /// completes in microseconds, so this returns on the first iteration in practice.
  private func captureStableChildIdentity() -> ProcessIdentity? {
    var harnessStat = stat()
    let expectedInode: UInt64? =
      stat(configuration.harnessPath, &harnessStat) == 0 ? UInt64(harnessStat.st_ino) : nil
    let deadline = monotonicNanoseconds() + 500_000_000  // 500 ms bound
    while true {
      let captured = ProcessIdentity.capture(pid: childPID)
      if let captured, expectedInode == nil || captured.executableFileID == expectedInode {
        return captured
      }
      if monotonicNanoseconds() >= deadline {
        return captured ?? ProcessIdentity.capture(pid: childPID)
      }
      usleep(1_000)
    }
  }

  // MARK: Spawn — chosen mechanism

  private func startForkpty() throws {
    var winsize = makeWinsize()
    var master: Int32 = -1

    let argv = CStringArray([configuration.harnessPath] + configuration.arguments)
    let envp = CStringArray(configuration.environment.map { "\($0.key)=\($0.value)" })
    // strdup the cwd BEFORE the fork (plain C memory survives fork); the child only runs syscalls.
    let cwdCString = configuration.workingDirectory.map { strdup($0) } ?? nil

    let pid: pid_t
    if configuration.lineDiscipline == .raw {
      var termios = makeRawTermios()
      pid = forkpty(&master, nil, &termios, &winsize)
    } else {
      // `.defaultCooked`: nil termios → the system default line discipline (ONLCR active).
      pid = forkpty(&master, nil, nil, &winsize)
    }

    if pid == 0 {
      // CHILD. Async-signal-safe only: argv/envp/cwd were malloc'd before the fork; chdir/execve/_exit
      // are syscalls. No Swift allocation, logging, or ARC traffic runs here.
      if let cwdCString {
        // Fail CLOSED: if a working directory was requested but the child cannot enter it, do NOT exec
        // in the wrong directory (that would run the session outside its seeded workspace).
        if chdir(cwdCString) != 0 { _exit(126) }
      }
      execve(argv.pointer[0], argv.pointer, envp.pointer)
      _exit(127)
    }

    argv.free()
    envp.free()
    if let cwdCString { Darwin.free(cwdCString) }
    if pid < 0 { throw PTYSessionError.forkptyFailed(errno) }
    masterFD = master
    childPID = pid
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
    } else {
      openResult = openpty(&master, &slave, &nameBuffer, nil, &winsize)
    }
    guard openResult == 0 else { throw PTYSessionError.openptyFailed(errno) }
    let slavePath = String(cString: nameBuffer)

    var attributes = posix_spawnattr_t(nil as OpaquePointer?)
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    posix_spawnattr_setflags(&attributes, commandOSPosixSpawnSetSID)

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
        // EINTR: retry. Everything else ends the stream, but the taxonomy is preserved (R1): EIO is
        // the macOS slave-closed EOF; any other errno is surfaced as a genuine error, never silently
        // folded into EOF.
        if errnoValue == EINTR { continue }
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
  /// a genuine write error throws `writeFailed(errno)` rather than silently dropping bytes.
  public func write(_ data: Data) throws {
    stateLock.lock()
    let fd = (started && masterFD >= 0) ? masterFD : -1
    stateLock.unlock()
    guard fd >= 0 else { throw PTYSessionError.notStarted }
    if data.isEmpty { return }
    try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
      guard let base = raw.baseAddress else { return }
      var offset = 0
      let total = raw.count
      while offset < total {
        // MUTATION POINT (input write): write the FULL span. Truncating the byte count (e.g.
        // `let total = raw.count - 1`) drops the last byte — the child echoes 54 of 55 bytes and the
        // write round-trip test's byte-exact echo assertion goes RED (recorded in the messaging report).
        let written = Darwin.write(fd, base + offset, total - offset)
        if written < 0 {
          let errnoValue = errno
          if errnoValue == EINTR { continue }
          throw PTYSessionError.writeFailed(errnoValue)
        }
        offset += written
      }
    }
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
    guard let recorded = childIdentity else { throw PTYSessionError.identityMismatch }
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

  /// Internal test support (reached via `@testable`): overwrite the identity `terminate()` validates
  /// against, to simulate a recycled pid — the signal must then be refused (P3).
  func setChildIdentityForTesting(_ identity: ProcessIdentity?) {
    childIdentity = identity
  }

  private func closeMaster() {
    stateLock.lock()
    defer { stateLock.unlock() }
    if masterFD >= 0 {
      close(masterFD)
      masterFD = -1
    }
  }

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
