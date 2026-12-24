import CryptoKit
import Darwin
import Foundation
import XCTest

@testable import TerminalPrototype

/// Sub-task 4c — reattachment and environmental honesty.
///
/// Consumer model (plan-review I1, RECORDED DEVIATION): the disconnect target is an in-process consumer
/// stand-in for the renderer AND the engine. The real XPC transport is NOT re-exercised here — it is
/// already proven in Task 2; substituting a stand-in for the 4c reattachment proof is a deliberate,
/// recorded deviation, not a silent one.
final class ReattachmentTests: XCTestCase {

  static var productsDirectory: URL {
    Bundle(for: ReattachmentTests.self).bundleURL.deletingLastPathComponent()
  }
  static var harnessPath: String { productsDirectory.appendingPathComponent("TerminalHarness").path }
  static func childEnvironment() -> [String: String] {
    ["DYLD_FRAMEWORK_PATH": productsDirectory.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
  }

  private func seedPayload(seed: UInt64, byteCount: Int) -> Data {
    var generator = DeterministicByteStream(seed: seed)
    return generator.nextData(count: byteCount)
  }
  private func sha(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private func makeSession(seed: UInt64, byteCount: Int, progressFD: Int32) -> PTYSession {
    PTYSession(configuration: PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["volume-progress", "\(seed)", "\(byteCount)", "\(progressFD)"],
      environment: Self.childEnvironment(),
      lineDiscipline: .raw,          // raw so the master bytes equal the child's writes byte-for-byte
      readBufferSize: 4096))          // small buffer → many frames → a real detach window
  }

  // MARK: - Control: an uninterrupted run reassembles to the seed payload

  func testUninterruptedRunReassemblesToTheSeedPayload() throws {
    let seed: UInt64 = 0xC0FFEE, bytes = 512 * 1024
    var pfd: [Int32] = [0, 0]; XCTAssertEqual(pipe(&pfd), 0)
    _ = fcntl(pfd[0], F_SETFD, FD_CLOEXEC)
    let session = makeSession(seed: seed, byteCount: bytes, progressFD: pfd[1])
    try session.start()
    close(pfd[1])
    let drain = PipeDrain(fd: pfd[0])                 // keep the progress pipe empty so the child never blocks on it
    let collector = FrameByteCollector()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { _ = try? session.readAll { collector.receive($0) }; done.signal() }
    XCTAssertEqual(done.wait(timeout: .now() + 60), .success, "run did not finish")
    drain.stop(); close(pfd[0])

    XCTAssertEqual(collector.everySequenceReceivedExactlyOnce(), true, "gaps or duplicates in the stream")
    XCTAssertEqual(sha(collector.reassembled()), sha(seedPayload(seed: seed, byteCount: bytes)),
      "uninterrupted reassembly must equal the seed payload")
  }

  // MARK: - Reattachment continuity + non-empty detach window

  func testReattachReplaysTheGapWithByteForByteContinuity() throws {
    let seed: UInt64 = 0xA11CE, bytes = 512 * 1024
    var pfd: [Int32] = [0, 0]; XCTAssertEqual(pipe(&pfd), 0)
    _ = fcntl(pfd[0], F_SETFD, FD_CLOEXEC)
    let session = makeSession(seed: seed, byteCount: bytes, progressFD: pfd[1])
    try session.start()
    close(pfd[1])
    let drain = PipeDrain(fd: pfd[0])
    let host = ReattachableFrameHost()
    let collector = FrameByteCollector()
    host.reattach(afterSequence: nil, sink: collector.receive)     // initial live attach

    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { _ = try? session.readAll { host.ingest($0) }; done.signal() }

    XCTAssertTrue(waitUntil({ (host.lastLoggedSequence ?? 0) >= 20 }, timeout: 15), "no frames flowed")
    let lastSeen = host.detach()
    // Let a NON-EMPTY detach window accumulate: frames produced while detached (delivered later ONLY
    // via replay).
    XCTAssertTrue(waitUntil({ (host.lastLoggedSequence ?? 0) >= (lastSeen ?? 0) + 20 }, timeout: 15),
      "detach window never grew")
    let liveBeforeReattach = collector.receivedSequences()   // what the consumer got LIVE (pre-replay)
    let replayed = host.reattach(afterSequence: lastSeen, sink: collector.receive)

    XCTAssertEqual(done.wait(timeout: .now() + 60), .success, "run did not finish")
    drain.stop(); close(pfd[0])

    // Non-vacuous detach: a real, non-empty range was produced while detached and reached the consumer
    // ONLY via replay (its lowest sequence is strictly after the consumer's last live sequence).
    guard let replayed else { return XCTFail("nothing was replayed — detach window was empty") }
    XCTAssertGreaterThan(replayed.upperBound, replayed.lowerBound, "detach window must be non-empty")
    XCTAssertEqual(replayed.lowerBound, (lastSeen ?? 0) + 1, "replay must resume exactly after the last seen sequence")
    // Non-vacuous: the detach-window frames reached the consumer ONLY via replay — none of them were
    // delivered LIVE before the reattach. A no-op detach (consumer never really detaches) would have
    // delivered them live, and this intersection would be non-empty.
    XCTAssertTrue(liveBeforeReattach.isDisjoint(with: Set(replayed)),
      "detach-window frames must reach the consumer only via replay, not live")

    // Byte-for-byte continuity: every sequence exactly once (no gap, no dupe) and the reassembly equals
    // the uninterrupted control (the seed payload).
    XCTAssertTrue(collector.everySequenceReceivedExactlyOnce(), "replay left a gap or a duplicate")
    XCTAssertEqual(sha(collector.reassembled()), sha(seedPayload(seed: seed, byteCount: bytes)),
      "reattached stream must be byte-for-byte continuous with the control")
  }

  // MARK: - Backpressure honesty: child write-progress continues during detach

  func testChildWriteProgressContinuesWhileDetached() throws {
    let seed: UInt64 = 0xBEEF, bytes = 8 * 1024 * 1024   // paced so the child keeps writing across the window
    var pfd: [Int32] = [0, 0]; XCTAssertEqual(pipe(&pfd), 0)
    let readFD = pfd[0], writeFD = pfd[1]
    _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)
    let progress = ProgressTracker(fd: readFD)          // reads cumulative counts from the side channel
    // Hygiene: register cleanup BEFORE start() so a spawn throw cannot leak the pipe fds. The child
    // inherits its own copy of the write end at start(); the test's copies close here.
    addTeardownBlock { progress.stop(); close(readFD); close(writeFD) }
    let session = makeSession(seed: seed, byteCount: bytes, progressFD: writeFD)
    try session.start()
    track(session.childPID)
    let host = ReattachableFrameHost()
    host.reattach(afterSequence: nil, sink: { _ in })
    DispatchQueue.global().async { _ = try? session.readAll { host.ingest($0) } }

    XCTAssertTrue(waitUntil({ (host.lastLoggedSequence ?? 0) >= 20 }, timeout: 15), "no frames flowed")
    host.detach()
    // The host keeps draining while detached. Sample the child's progress across the detach window: it
    // must KEEP advancing (a stalled host would let the PTY buffer fill and freeze the child).
    usleep(150_000)
    let p1 = progress.latest
    usleep(300_000)
    let p2 = progress.latest
    XCTAssertGreaterThan(p2, p1,
      "child write-progress froze while detached — the host stopped draining (backpressure)")

    _ = try? session.terminate()                        // stop the still-writing child, bounded
  }

  // MARK: - Environmental honesty (Ruling R2): session lock is env-gated OFF

  func testSessionLockHonestyIsEnvGatedAndSkippedByOrderingConstraint() throws {
    // xcodebuild STRIPS the exported `TEST_RUNNER_` prefix before the test sees it, so the test reads
    // the stripped name — the same convention as the 4a volume gate (COMMANDOS_FIDELITY_VOLUME). Reading
    // the un-stripped name would make the gate un-enableable (it would always skip).
    let enabled = ProcessInfo.processInfo.environment["COMMANDOS_ENABLE_LOCK_TEST"] == "1"
    try XCTSkipUnless(enabled,
      "skipped-by-ordering-constraint (R2): the session-lock leg runs ONLY in the single designated "
      + "final invocation with TEST_RUNNER_COMMANDOS_ENABLE_LOCK_TEST=1 exported, because a locked screen "
      + "cannot be recovered unattended (Chase AFK). Display-sleep is not triggerable within the fence "
      + "(no pmset/sudo/TCC), so it is recorded as blocked. This is the terminal scheme's one R2-mandated "
      + "plain-run skip.")
    // Gate ENABLED: this proof revision has NO lock DRIVER wired yet — the enabled path is a fail-fast
    // STUB. Reaching this XCTFail is the PROOF that the gate actually enables (vs silently always
    // skipping). The real lock driver is deferred (4d / Task 9 ledger item); until it is wired the leg's
    // honest status is gated-off-with-stub, and the designated final invocation cannot SUCCEED.
    XCTFail("lock gate ENABLED and reached, but no lock driver is wired in this proof revision "
      + "(fail-fast stub — proves the gate enables; the driver is a 4d/Task 9 item)")
  }

  // MARK: - Helpers / bookkeeping

  private var tracked: [pid_t] = []
  private func track(_ pid: pid_t) { tracked.append(pid) }
  override func tearDown() {
    for pid in tracked where pid > 0 { kill(pid, SIGKILL); var s: Int32 = 0; for _ in 0..<200 { if waitpid(pid, &s, WNOHANG) != 0 { break }; usleep(5_000) } }
    tracked = []
    super.tearDown()
  }

  private func waitUntil(_ condition: () -> Bool, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline { if condition() { return true }; usleep(3_000) }
    return condition()
  }
}

// MARK: - Support

/// Records every frame a consumer receives (live or replayed), so the test can assert each sequence
/// arrives EXACTLY once (no gap AND no duplicate) and reassemble the payload in sequence order.
final class FrameByteCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var counts: [UInt64: Int] = [:]
  private var bytesBySequence: [UInt64: Data] = [:]

  func receive(_ frame: TerminalFrame) {
    lock.lock(); defer { lock.unlock() }
    counts[frame.sequence, default: 0] += 1
    bytesBySequence[frame.sequence] = frame.bytes
  }

  func receivedSequences() -> Set<UInt64> {
    lock.lock(); defer { lock.unlock() }
    return Set(counts.keys)
  }

  func everySequenceReceivedExactlyOnce() -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard let maxSeq = counts.keys.max() else { return false }
    for seq in 0...maxSeq where counts[seq] != 1 { return false }  // gap (0) or duplicate (>1)
    return true
  }

  func reassembled() -> Data {
    lock.lock(); defer { lock.unlock() }
    return bytesBySequence.keys.sorted().reduce(into: Data()) { $0.append(bytesBySequence[$1]!) }
  }
}

/// Reads cumulative `<n>\n` progress counts from the harness side channel on a background thread and
/// tracks the latest. Draining the pipe keeps it from becoming a second backpressure source.
final class ProgressTracker: @unchecked Sendable {
  private let lock = NSLock()
  private var _latest = 0
  private var stopped = false

  init(fd: Int32) {
    DispatchQueue.global().async { [self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      var acc = Data()
      while true {
        let n = read(fd, &buffer, buffer.count)
        if n <= 0 { break }
        acc.append(contentsOf: buffer[0..<n])
        let text = String(decoding: acc, as: UTF8.self)
        if let last = text.split(separator: "\n").last, let value = Int(last) {
          lock.lock(); _latest = max(_latest, value); lock.unlock()
        }
        lock.lock(); let done = stopped; lock.unlock()
        if done { break }
      }
    }
  }
  var latest: Int { lock.lock(); defer { lock.unlock() }; return _latest }
  func stop() { lock.lock(); stopped = true; lock.unlock() }
}

/// Continuously discards a pipe's bytes so it never fills (used for the progress pipe in tests that do
/// not measure progress).
final class PipeDrain: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false
  init(fd: Int32) {
    DispatchQueue.global().async { [self] in
      var buffer = [UInt8](repeating: 0, count: 4096)
      while read(fd, &buffer, buffer.count) > 0 { lock.lock(); let d = stopped; lock.unlock(); if d { break } }
    }
  }
  func stop() { lock.lock(); stopped = true; lock.unlock() }
}
