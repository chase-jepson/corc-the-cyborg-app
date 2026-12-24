import CryptoKit
import Darwin
import Foundation
import TerminalPrototype

// The unsigned child the PTY proof spawns onto the slave. It emits deterministic payloads so the
// parent can assert byte-exact fidelity. It writes the fidelity stream with raw `write(2)` to fd 1
// (never buffered stdio) so nothing the harness does perturbs the bytes under test. All out-of-band
// self-reports (the volume checksum) go to a side file, never into the fidelity stream.

/// SIGWINCH latch. The handler must be async-signal-safe: it only sets a flag. `nonisolated(unsafe)`
/// because a C signal handler runs outside any actor; `sig_atomic_t` is the type defined for exactly
/// this single-writer/single-reader flag pattern.
private nonisolated(unsafe) var sawWindowChange: sig_atomic_t = 0
private func handleWindowChange(_ signal: Int32) { sawWindowChange = 1 }

/// Pause between ticks in the winch mode — small enough that a parent resize lands mid-stream.
private let windowChangeTickIntervalMicroseconds: useconds_t = 4_000
/// How many more ticks to emit after observing SIGWINCH before exiting (bounds the run while proving
/// continuity past the resize).
private let ticksAfterWindowChangeBeforeExit = 20
/// Volume-mode write chunk (also the parent's read/hash chunk).
private let volumeChunkSize = 65_536

/// Write every byte of `data` to `fd`, retrying short writes and EINTR. Verbatim — no translation.
/// R4: a genuine write error is FATAL (fail loudly), never a silent return. The direction is
/// false-FAIL-only — a proof must never pass because output silently vanished.
private func writeAll(_ fd: Int32, _ data: Data) {
  data.withUnsafeBytes { raw in
    guard let base = raw.baseAddress else { return }
    var offset = 0
    let total = raw.count
    while offset < total {
      let written = write(fd, base + offset, total - offset)
      if written < 0 {
        if errno == EINTR { continue }
        fail("write(fd \(fd)) failed: errno=\(errno)")
      }
      offset += written
    }
  }
}

private func decodeHex(_ hex: String) -> Data? {
  let characters = Array(hex)
  guard characters.count.isMultiple(of: 2) else { return nil }
  var bytes = [UInt8]()
  bytes.reserveCapacity(characters.count / 2)
  var index = 0
  while index < characters.count {
    guard let high = characters[index].hexDigitValue, let low = characters[index + 1].hexDigitValue
    else { return nil }
    bytes.append(UInt8(high << 4 | low))
    index += 2
  }
  return Data(bytes)
}

private func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("harness: \(message)\n".utf8))
  exit(64)
}

// MARK: - Modes

/// `emit-hex <hex>`: write the exact bytes to fd 1, then exit. Drives every encoding-fidelity case
/// (UTF-8 split, combining marks, ZWJ emoji, ANSI, bracketed paste) — the parent supplies the bytes.
private func runEmitHex(_ arguments: [String]) {
  guard arguments.count >= 1, let data = decodeHex(arguments[0]) else { fail("emit-hex needs one hex argument") }
  writeAll(1, data)
}

/// `winch <maxTicks>`: report the controlling-terminal facts, then emit a contiguous tick stream. On
/// SIGWINCH it inserts a `W<rows>x<cols>` marker without disturbing the tick sequence, proving the
/// child observed the resize AND output continuity held across it.
private func runWinch(_ arguments: [String]) {
  let maxTicks = arguments.first.flatMap { Int($0) } ?? 400
  signal(SIGWINCH, handleWindowChange)

  let devTTY = open("/dev/tty", O_RDWR)
  let hasControllingTerminal = devTTY >= 0
  if devTTY >= 0 { close(devTTY) }
  let ready = "READY sid=\(getsid(0)) pgrp=\(getpgrp()) tcgetsid=\(tcgetsid(1)) ctty=\(hasControllingTerminal ? 1 : 0)\n"
  writeAll(1, Data(ready.utf8))

  var tick = 0
  var ticksAfterWinch = 0
  while tick < maxTicks {
    if sawWindowChange != 0 {
      var size = winsize()
      _ = ioctl(1, TIOCGWINSZ, &size)
      writeAll(1, Data("W\(size.ws_row)x\(size.ws_col)\n".utf8))
      sawWindowChange = 0
      ticksAfterWinch = 1
    }
    writeAll(1, Data("t\(tick)\n".utf8))
    tick += 1
    // Stop shortly after the resize is observed, but always bound the run.
    if ticksAfterWinch > 0 {
      ticksAfterWinch += 1
      if ticksAfterWinch > ticksAfterWindowChangeBeforeExit { break }
    }
    usleep(windowChangeTickIntervalMicroseconds)
  }
}

/// `volume <seedU64> <byteCount> <reportPath>`: `seedU64` is a DECIMAL UInt64. Writes `byteCount`
/// deterministic bytes to fd 1 while computing a rolling SHA-256, then records `sha256=<hex> bytes=<n>`
/// to `reportPath`. The parent regenerates the same stream from the seed to derive the expected hash,
/// and hashes what it received; all three must agree.
private func runVolume(_ arguments: [String]) {
  guard arguments.count >= 3,
    let seed = UInt64(arguments[0]),
    let byteCount = Int(arguments[1])
  else { fail("volume needs <seedU64-decimal> <byteCount> <reportPath>") }
  let reportPath = arguments[2]

  var generator = DeterministicByteStream(seed: seed)
  var hasher = SHA256()
  let chunkSize = volumeChunkSize
  var remaining = byteCount
  var chunk = [UInt8](repeating: 0, count: chunkSize)
  while remaining > 0 {
    let thisChunk = min(chunkSize, remaining)
    if thisChunk != chunk.count { chunk = [UInt8](repeating: 0, count: thisChunk) }
    generator.fill(&chunk)
    let data = Data(chunk)
    hasher.update(data: data)
    writeAll(1, data)
    remaining -= thisChunk
  }
  let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
  let report = "sha256=\(digest) bytes=\(byteCount)\n"
  // R4: the checksum report write is FATAL on failure. A lost report must fail the test loudly, never
  // pass silently. `Data.write` throws on error; surface it through `fail()`.
  do {
    try Data(report.utf8).write(to: URL(fileURLWithPath: reportPath), options: .atomic)
  } catch {
    fail("could not write checksum report to \(reportPath): \(error)")
  }
}

/// `volume-progress <seedU64> <byteCount> <progressFD>`: writes `byteCount` deterministic bytes to
/// fd 1 (the PTY payload) and, after each chunk, reports its cumulative byte count as `<n>\n` to
/// `progressFD` (an inherited side pipe). The side channel exists because the child is blocked on the
/// very PTY it would otherwise report through: if the host stops draining fd 1 the child blocks on
/// `write(1)` BEFORE it can report the next count, so the reported progress freezes — the backpressure
/// signal the reattachment proof reads during the detach window.
private func runVolumeProgress(_ arguments: [String]) {
  guard arguments.count >= 3,
    let seed = UInt64(arguments[0]),
    let byteCount = Int(arguments[1]),
    let progressFD = Int32(arguments[2])
  else { fail("volume-progress needs <seedU64-decimal> <byteCount> <progressFD>") }

  var generator = DeterministicByteStream(seed: seed)
  let chunkSize = volumeChunkSize
  var remaining = byteCount
  var written = 0
  var chunk = [UInt8](repeating: 0, count: chunkSize)
  while remaining > 0 {
    let thisChunk = min(chunkSize, remaining)
    if thisChunk != chunk.count { chunk = [UInt8](repeating: 0, count: thisChunk) }
    generator.fill(&chunk)
    writeAll(1, Data(chunk))          // payload → PTY (this is what blocks if the host stops draining)
    remaining -= thisChunk
    written += thisChunk
    writeAll(progressFD, Data("\(written)\n".utf8))  // out-of-band progress AFTER the payload write
    // A small per-chunk pace so the child keeps writing across a detach window long enough to observe
    // its progress (only this 4c mode is paced; the 4a volume path is untouched).
    usleep(volumeProgressChunkPaceMicroseconds)
  }
}

/// Per-chunk pace for `volume-progress` (see runVolumeProgress).
private let volumeProgressChunkPaceMicroseconds: useconds_t = 5_000

// MARK: - Fixture tree (sub-task 4b)

/// Block until a teardown signal ends this process, with a safety cap so a leaked fixture never
/// outlives the test run. Default signal disposition (SIGHUP/SIGTERM terminate) ends most fixtures;
/// the `slow` fixture ignores those and only SIGKILL stops it.
private func blockUntilTornDown() {
  var elapsed = 0
  let capSeconds = 60
  while elapsed < capSeconds {
    sleep(1)
    elapsed += 1
  }
  _exit(0)
}

/// Spawn another copy of THIS harness in a leaf mode, inheriting the current environment (so the
/// spawned process finds the `TerminalPrototype` framework via `DYLD_FRAMEWORK_PATH`) and all open
/// file descriptors (so the pid-report pipe write end survives). Returns the child pid.
private func spawnLeaf(_ modeArguments: [String]) -> pid_t {
  let executable = CommandLine.arguments[0]
  var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + modeArguments).map { strdup($0) }
  argv.append(nil)
  defer { for pointer in argv where pointer != nil { free(pointer) } }
  var pid: pid_t = 0
  let rc = posix_spawn(&pid, executable, nil, nil, &argv, environ)
  guard rc == 0 else { fail("posix_spawn(\(modeArguments)) failed: rc=\(rc)") }
  return pid
}

private func reportPID(_ writeFD: Int32, role: String, pid: pid_t) {
  writeAll(writeFD, Data("role=\(role) pid=\(pid)\n".utf8))
}

/// `tree <writeFD>`: the session LEADER of the owned fixture tree. Spawns four leaves: a child (which
/// spawns a grandchild), a child that really `setsid()`s into a new session/group (the teardown escapee),
/// a slow child that ignores SIGHUP/SIGTERM, and a hupignore child that ignores SIGHUP only. Every spawned
/// pid is reported up `writeFD` so the controller captures its identity at spawn. Then the leader blocks
/// until torn down.
private func runTree(_ arguments: [String]) {
  guard let writeFD = arguments.first.flatMap({ Int32($0) }) else {
    fail("tree needs <writeFD>")
  }
  // Each leaf reports its OWN pid only AFTER reaching steady state (setsid done, handlers armed), so a
  // reader never observes a fixture before it has escaped its session or ignored its signals — the
  // fixture-readiness race that made the escapee/escalation assertions flaky under load.
  _ = spawnLeaf(["leaf", "child", "\(writeFD)"])
  _ = spawnLeaf(["leaf", "setsid", "\(writeFD)"])
  _ = spawnLeaf(["leaf", "slow", "\(writeFD)"])
  _ = spawnLeaf(["leaf", "hupignore", "\(writeFD)"])
  blockUntilTornDown()
}

/// `leaf <kind> [writeFD]`: one fixture process.
/// - `child <writeFD>`: spawns a grandchild, reports it up `writeFD`, then blocks.
/// - `grandchild`: blocks.
/// - `setsid`: calls `setsid()` (new session + process group), then blocks. Used both as the tree's
///   escapee (spawned by the leader → still a ppid-descendant) and, when spawned directly by the test,
///   as the unrelated control (its own session, ppid = the test, so it is NOT in the owned tree).
/// - `slow`: ignores SIGHUP and SIGTERM, then blocks — only SIGKILL stops it (drives the escalation).
private func runLeaf(_ arguments: [String]) {
  guard let kind = arguments.first else { fail("leaf needs <kind>") }
  // Optional: when the tree spawns a leaf it passes the report fd; a leaf spawned DIRECTLY by a test
  // (the unrelated control, the older stranger) gets no fd and simply does not self-report.
  let writeFD: Int32? = arguments.dropFirst().first.flatMap { Int32($0) }
  func announce(_ role: String) {
    if let writeFD { reportPID(writeFD, role: role, pid: getpid()) }
  }
  switch kind {
  case "child":
    // The grandchild self-reports; then this child reports itself.
    if let writeFD { _ = spawnLeaf(["leaf", "grandchild", "\(writeFD)"]) }
    announce("child")
    blockUntilTornDown()
  case "grandchild":
    announce("grandchild")
    blockUntilTornDown()
  case "setsid":
    _ = setsid()  // escape into a new session/group BEFORE announcing
    announce("setsid")
    blockUntilTornDown()
  case "slow":
    signal(SIGHUP, SIG_IGN)
    signal(SIGTERM, SIG_IGN)  // arm BEFORE announcing, so the controller's SIGHUP is always ignored
    announce("slow")
    blockUntilTornDown()
  case "hupignore":
    // Ignores SIGHUP only — falls at the SIGTERM stage, proving the escalation ladder sends the
    // RIGHT signal per stage (R6), not a uniform SIGTERM/SIGKILL. Arm before announcing.
    signal(SIGHUP, SIG_IGN)
    announce("hupignore")
    blockUntilTornDown()
  case "fdclose":
    // Closes its slave fds (the master then reads EIO) but keeps running — the P2 corner where a
    // blocking reap must NOT hold the lock, so a cross-thread terminate() can still signal it.
    close(0)
    close(1)
    close(2)
    blockUntilTornDown()
  default:
    fail("unknown leaf kind \(kind)")
  }
}

// MARK: - Entry

let arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first else { fail("no mode") }
let rest = Array(arguments.dropFirst())
switch mode {
case "emit-hex": runEmitHex(rest)
case "winch": runWinch(rest)
case "volume": runVolume(rest)
case "volume-progress": runVolumeProgress(rest)
case "tree": runTree(rest)
case "leaf": runLeaf(rest)
default: fail("unknown mode \(mode)")
}
