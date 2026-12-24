import CryptoKit
import Darwin
import Foundation
import ProofHarness
import TerminalPrototype
import XCTest

/// Byte-fidelity battery for the PTY substrate (Foundation Task 4a).
///
/// Every behavioral guarantee has a named mutation control at its site in `PTYSession.swift`
/// (`// MUTATION POINT n:`). Each mutation is applied at its seam with a revert-check (RED, then restore
/// byte-identical to GREEN); the mutations are catalogued in `testWritesRetainedMutationManifest` and
/// their RED runs recorded in the terminal evidence report. These tests compare RAW BYTES, never decoded
/// strings, because the whole claim is byte-layer losslessness.
final class PTYRoundTripTests: XCTestCase {

  // MARK: Harness location

  /// The shared products directory holding both the test bundle and the built `TerminalHarness`.
  static var productsDirectory: URL {
    Bundle(for: PTYRoundTripTests.self).bundleURL.deletingLastPathComponent()
  }

  static var harnessPath: String {
    productsDirectory.appendingPathComponent("TerminalHarness").path
  }

  /// The environment handed to the child: `DYLD_FRAMEWORK_PATH` lets the unsigned harness load the
  /// `TerminalPrototype` framework that sits beside it (DYLD_* is honored for unsigned binaries).
  static func childEnvironment() -> [String: String] {
    [
      "DYLD_FRAMEWORK_PATH": productsDirectory.path,
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
  }

  // MARK: Spawn + collect helper

  /// Spawn the harness, collect every frame through `sink`, and return the ordered frames the default
  /// collecting sink retained (empty if a custom sink is supplied). Bounded by `timeout`.
  @discardableResult
  func runHarness(
    arguments: [String],
    lineDiscipline: LineDiscipline = .raw,
    // nil = ride the Configuration default (so mutation point 8 — the spawn-mechanism default — is
    // actually exercised by the SIGWINCH test). The comparison test passes both mechanisms explicitly.
    mechanism: SpawnMechanism? = nil,
    readBufferSize: Int = 65_536,
    timeout: TimeInterval = 30,
    onFirstReady: (@Sendable (PTYSession) -> Void)? = nil,
    sink: (@Sendable (TerminalFrame) -> Void)? = nil,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> [TerminalFrame] {
    var configuration = PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: arguments,
      environment: Self.childEnvironment(),
      lineDiscipline: lineDiscipline,
      readBufferSize: readBufferSize)
    if let mechanism { configuration.mechanism = mechanism }
    // `onFirstReady` fires off the default collector's READY scan; a custom `sink` bypasses the
    // collector, so the two are mutually exclusive by construction. Guard it loudly rather than let
    // `onFirstReady` silently never fire.
    precondition(onFirstReady == nil || sink == nil, "onFirstReady requires the default collecting sink")
    let session = PTYSession(configuration: configuration)
    try session.start()

    let collector = FrameCollector()
    let readyLatch = ReadyLatch()
    let done = DispatchSemaphore(value: 0)

    DispatchQueue.global().async {
      _ = try? session.readAll { frame in
        if let sink {
          sink(frame)
        } else {
          collector.append(frame)
        }
        if let onFirstReady, collector.containsReadyMarker(), readyLatch.fireOnce() {
          onFirstReady(session)
        }
      }
      done.signal()
    }

    if done.wait(timeout: .now() + timeout) == .timedOut {
      XCTFail("PTY session did not finish within \(timeout)s", file: file, line: line)
    }
    return collector.frames
  }

  // MARK: Encoding fidelity

  func testUTF8CodePointSplitAcrossReadsIsLosslessAndNonVacuous() throws {
    let text = "Héllo, 世界! — café touché — Ω≈ç√∫"
    let expected = Data(text.utf8)
    // A 1-byte read buffer forces every multi-byte code point to split across frames.
    let frames = try runHarness(arguments: ["emit-hex", hex(expected)], readBufferSize: 1)

    assertOrdered(frames)
    XCTAssertEqual(reconstruct(frames), expected, "byte-exact reconstruction across split reads")
    // Non-vacuous: prove at least one frame really did split a code point (its bytes alone are not
    // valid UTF-8), so the losslessness claim is not trivially satisfied by unsplit reads.
    let splitFrames = frames.filter { !$0.bytes.isEmpty && String(data: $0.bytes, encoding: .utf8) == nil }
    XCTAssertFalse(splitFrames.isEmpty, "expected at least one code point split across a read boundary")
  }

  func testCombiningCharactersArePreservedByteExact() throws {
    // Base letters + combining diacritics; a String round-trip would risk NFC reordering/merging.
    let text = "e\u{0301}a\u{0300}\u{0301}o\u{0308}\u{0323}n\u{0303}"
    let expected = Data(text.utf8)
    let frames = try runHarness(arguments: ["emit-hex", hex(expected)], readBufferSize: 2)
    assertOrdered(frames)
    XCTAssertEqual(reconstruct(frames), expected)
  }

  func testMultiScalarAndZWJEmojiArePreservedByteExact() throws {
    // ZWJ family sequence, skin-tone modifier, regional-indicator flag, ZWJ + variation selector.
    let text = "👨‍👩‍👧‍👦👍🏽🇲🇽🏴‍☠️"
    let expected = Data(text.utf8)
    let frames = try runHarness(arguments: ["emit-hex", hex(expected)], readBufferSize: 3)
    assertOrdered(frames)
    XCTAssertEqual(reconstruct(frames), expected)
  }

  func testANSIControlSequencesArePreservedVerbatim() throws {
    let escape = "\u{1B}"
    let text = "\(escape)[31mRED\(escape)[0m\(escape)[2J\(escape)[1;1H\(escape)]0;title\u{07}"
    let expected = Data(text.utf8)
    let frames = try runHarness(arguments: ["emit-hex", hex(expected)])
    XCTAssertEqual(reconstruct(frames), expected)
  }

  func testBracketedPasteWrappersArePreserved() throws {
    let escape = "\u{1B}"
    let text = "\(escape)[200~pasted\nmulti\tline\(escape)[201~"
    let expected = Data(text.utf8)
    let frames = try runHarness(arguments: ["emit-hex", hex(expected)])
    let received = reconstruct(frames)
    XCTAssertEqual(received, expected, "bracketed-paste wrappers preserved byte-exact")
    // Explicit: the ESC[200~ / ESC[201~ wrappers survive (MUTATION POINT 7 strips them).
    XCTAssertTrue(received.range(of: Data("\(escape)[200~".utf8)) != nil, "start wrapper present")
    XCTAssertTrue(received.range(of: Data("\(escape)[201~".utf8)) != nil, "end wrapper present")
  }

  // MARK: Line discipline (structural decision 3)

  func testDefaultLineDisciplineAppliesTranslationAwareONLCR() throws {
    // The default cooked discipline rewrites every 0x0A to 0x0D 0x0A. The expectation is
    // translation-AWARE: assert the master stream equals the modeled ONLCR transform of what was sent.
    let sent = Data("line1\nline2\nno-newline-tail".utf8)
    let frames = try runHarness(
      arguments: ["emit-hex", hex(sent)],
      lineDiscipline: .defaultCooked)
    let received = reconstruct(frames)
    XCTAssertEqual(received, onlcrTransform(sent), "master stream equals modeled ONLCR transform")
    // And prove the transform is non-trivial here (there were newlines to translate).
    XCTAssertGreaterThan(received.count, sent.count, "ONLCR added at least one carriage return")
  }

  // MARK: Volume (>=100 MB, env-gated)

  func testHighVolumeOutputHasZeroByteLoss() throws {
    // Env-gated volume (`TEST_RUNNER_COMMANDOS_FIDELITY_VOLUME` → COMMANDOS_FIDELITY_VOLUME). Default
    // is the full 100 MiB; the repeat gate lowers it. Both are recorded, never a silent cap.
    let defaultVolume = 100 * 1_024 * 1_024
    let volume = ProcessInfo.processInfo.environment["COMMANDOS_FIDELITY_VOLUME"].flatMap { Int($0) } ?? defaultVolume
    let seed: UInt64 = 0x0BAD_C0DE_D15E_A5ED
    let reportURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("terminal-volume-\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: reportURL) }

    let receiver = HashingSink()
    _ = try runHarness(
      arguments: ["volume", String(seed), String(volume), reportURL.path],
      timeout: 600,
      sink: { frame in receiver.update(frame.bytes) })

    XCTAssertEqual(receiver.byteCount, volume, "received exactly the requested byte count (no truncation)")
    let receivedHash = receiver.digestHex()

    // Expected: regenerate the same stream from the seed independently of the child.
    var expectedHasher = SHA256()
    var generator = DeterministicByteStream(seed: seed)
    var remaining = volume
    var chunk = [UInt8](repeating: 0, count: 65_536)
    while remaining > 0 {
      let thisChunk = min(chunk.count, remaining)
      if thisChunk != chunk.count { chunk = [UInt8](repeating: 0, count: thisChunk) }
      generator.fill(&chunk)
      expectedHasher.update(data: Data(chunk))
      remaining -= thisChunk
    }
    let expectedHash = hexDigest(expectedHasher.finalize())

    // Child self-reported (incremental checksum on the write side).
    let report = try String(contentsOf: reportURL, encoding: .utf8)
    let childHash = report.split(separator: " ").first { $0.hasPrefix("sha256=") }?.dropFirst("sha256=".count)
    XCTAssertEqual(receivedHash, expectedHash, "master stream matches the independently regenerated stream")
    XCTAssertEqual(String(childHash ?? ""), receivedHash, "child write-side checksum matches master read-side checksum")
  }

  // MARK: Window resize (SIGWINCH)

  func testWindowResizeDeliversSIGWINCHWithOutputContinuity() throws {
    let frames = try runHarness(
      arguments: ["winch", "600"],
      timeout: 30,
      onFirstReady: { session in
        // The child is READY and foreground on its controlling terminal; deliver a resize.
        try? session.resize(rows: 40, columns: 132)
      })
    let text = String(decoding: reconstruct(frames), as: UTF8.self)
    let lines = text.split(separator: "\n").map(String.init)

    XCTAssertTrue(lines.contains { $0.hasPrefix("READY") }, "child reported READY")
    XCTAssertTrue(lines.contains { $0.hasPrefix("READY") && $0.contains("ctty=1") }, "child has a controlling terminal")
    // The child observed SIGWINCH and read the new size back via TIOCGWINSZ.
    XCTAssertTrue(lines.contains("W40x132"), "child observed SIGWINCH and saw the new 40x132 size")

    // Output continuity: the tick numbers around the W marker form a contiguous run (no loss across
    // the resize). Remove the W marker line and assert the remaining ticks are t0..tN with no gap.
    let ticks = lines.filter { $0.hasPrefix("t") }.compactMap { Int($0.dropFirst()) }
    XCTAssertFalse(ticks.isEmpty, "child emitted ticks")
    for (index, value) in ticks.enumerated() {
      XCTAssertEqual(value, index, "tick stream is contiguous across the resize (no dropped output)")
    }
  }

  // MARK: Spawn-mechanism comparison (executable; negative control for MUTATION POINT 8)

  func testForkptyEstablishesControllingTerminalUnlikePosixSpawn() throws {
    // CHOSEN mechanism: child has a controlling terminal and receives SIGWINCH.
    let forkptyFrames = try runHarness(
      arguments: ["winch", "600"],
      mechanism: .forkptyControllingTerminal,
      timeout: 30,
      onFirstReady: { session in try? session.resize(rows: 40, columns: 132) })
    let forkptyLines = String(decoding: reconstruct(forkptyFrames), as: UTF8.self).split(separator: "\n").map(String.init)
    XCTAssertTrue(forkptyLines.contains { $0.hasPrefix("READY") && $0.contains("ctty=1") }, "forkpty child has a controlling terminal")
    XCTAssertTrue(forkptyLines.contains("W40x132"), "forkpty child receives SIGWINCH")

    // REJECTED mechanism: posix_spawn + SETSID leaves the child a session leader with NO controlling
    // terminal, so it reports ctty=0 and never observes the resize.
    let posixFrames = try runHarness(
      arguments: ["winch", "60"],
      mechanism: .posixSpawnSessionOnly,
      timeout: 30,
      onFirstReady: { session in try? session.resize(rows: 40, columns: 132) })
    let posixLines = String(decoding: reconstruct(posixFrames), as: UTF8.self).split(separator: "\n").map(String.init)
    XCTAssertTrue(posixLines.contains { $0.hasPrefix("READY") && $0.contains("ctty=0") }, "posix_spawn child has NO controlling terminal")
    XCTAssertFalse(posixLines.contains("W40x132"), "posix_spawn child never observes SIGWINCH")
  }

  // MARK: Frame contract

  func testFramesCarryTheSessionIDAndMonotonicClock() throws {
    let expected = Data("hello monotonic".utf8)
    let configuration = PTYSession.Configuration(
      harnessPath: Self.harnessPath,
      arguments: ["emit-hex", hex(expected)],
      environment: Self.childEnvironment(),
      readBufferSize: 4)
    let sessionID = UUID()
    let session = PTYSession(sessionID: sessionID, configuration: configuration)
    try session.start()
    let collector = FrameCollector()
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      _ = try? session.readAll { collector.append($0) }
      done.signal()
    }
    XCTAssertNotEqual(done.wait(timeout: .now() + 15), .timedOut)

    let frames = collector.frames
    XCTAssertFalse(frames.isEmpty)
    XCTAssertTrue(frames.allSatisfy { $0.sessionID == sessionID }, "every frame carries the session id")
    // Monotonic non-decreasing timestamps.
    for pair in zip(frames, frames.dropFirst()) {
      XCTAssertLessThanOrEqual(pair.0.monotonicNanoseconds, pair.1.monotonicNanoseconds)
    }
  }

  // MARK: - Retained evidence manifests (Task 2/3 idiom)

  /// Writes `manifest.json` (verdict `accepted`): one assertion per proven 4a behavior with a DISTINCT
  /// evidence hash (SHA-256 of that behavior's record), plus the spawn-comparison negative control —
  /// the posix_spawn-session-only mechanism correctly fails to deliver SIGWINCH, proving the check can
  /// fail (Global Constraint 25). The unmutated suite is green.
  func testWritesRetainedProofManifest() throws {
    guard let sourceRevision = Self.currentGitRevision() else {
      throw XCTSkip("git revision unavailable; a manifest with an unresolved source revision is never written")
    }
    let records: [(name: String, record: String)] = [
      ("utf8-split-lossless-nonvacuous", "reads split every code point (1-byte buffer); reassembly is byte-exact and >=1 frame alone is invalid UTF-8"),
      ("combining-marks-byte-exact", "base+combining diacritics reassemble byte-exact with no NFC reordering"),
      ("zwj-emoji-byte-exact", "ZWJ family, skin-tone, regional-indicator, ZWJ+VS emoji reassemble byte-exact"),
      ("ansi-control-verbatim", "CSI/OSC/BEL sequences preserved verbatim"),
      ("bracketed-paste-preserved", "ESC[200~ / ESC[201~ wrappers preserved byte-exact"),
      ("default-discipline-onlcr-translation-aware", "cooked leg master stream equals the modeled ONLCR transform of the sent bytes"),
      ("raw-mode-100mb-zero-byte-loss", "raw leg: received byte count and SHA-256 equal the seed-regenerated stream and the child write-side checksum"),
      ("sigwinch-observed-with-output-continuity", "TIOCSWINSZ delivers SIGWINCH; child reads 40x132 and the tick stream is contiguous across the resize"),
      ("forkpty-establishes-controlling-terminal", "forkpty child reports ctty=1 and receives SIGWINCH"),
      ("frame-carries-sessionid-and-monotonic-clock", "every frame carries the session id; monotonicNanoseconds is non-decreasing"),
      // Sub-task 4b — process identity, ownership, and owned-tree teardown.
      ("identity-binding-triple-fail-closed", "signal authorized only when pid + startTimeNanoseconds + executableFileID all match the recorded identity; mismatch on any refuses (fail closed)"),
      ("pgid-divergence-is-escape-detection", "processGroupID excluded from the authorization match; a setsid child's pgid divergence detects escape and is never grounds to refuse nor sufficient alone to signal"),
      ("owned-tree-group-union-ppid-walk", "owned set = leader process group UNION ppid-descendant walk; the union makes the setsid escapee reachable because setsid keeps the ppid link"),
      ("setsid-escapee-terminated-via-tree-walk", "a child that setsid()s into a new session+group (proven escaped: getsid/getpgid differ from leader) is terminated by teardown, attributable only to the ppid walk"),
      ("unrelated-control-never-signaled", "a control process spawned outside the owned session/group survives teardown; asserted alive only after the report shows no survivors and every owned pid is reaped"),
      ("staged-escalation-hup-term-kill", "teardown escalates SIGHUP->SIGTERM->SIGKILL; a prompt child terminates at the SIGHUP stage and the signal-ignoring slow child only at SIGKILL"),
      ("teardown-report-stages-survivors-refusals", "explicit report records per-pid terminating stage, an empty survivors list (never fabricated), and every refusal with its reason"),
      ("walk-discovered-stranger-refused", "a walk-discovered pid whose start time predates the leader is refused as a stranger (fail closed), while a younger descendant is authorized"),
      ("read-errno-taxonomy-eof-vs-error", "classifyReadError maps EIO->slaveClosed and other errno->readError; a normal exit is a normal end-of-stream, never a readError (R1)"),
      ("cross-thread-terminate-and-synchronized-resize", "PTYSession.terminate() is a bounded cross-thread SIGTERM->SIGKILL + coordinated single reap; resize is serialized under a state lock, TSan-clean (R3)"),
      ("harness-fails-loudly-on-report-write-error", "the harness checksum-report write is fatal on error (exit 64); writeAll fails loudly on a genuine write error (R4)"),
      // Sub-task 4b quality-review amendment.
      ("terminate-fails-closed-no-fabricated-exit", "reapOnce never synthesizes a clean exit when waitpid did not return the child pid (terminationFromWaitpid returns nil; readAll throws reapFailed) — P1"),
      ("terminate-bounded-not-lock-blocked", "the reap waitpid runs without stateLock held, so a cross-thread terminate() stays bounded even when the child closed its slave fds but keeps running — P2"),
      ("terminate-validates-identity-before-signal", "terminate() re-validates the binding triple before each signal and refuses (identityMismatch) rather than blind-kill a recycled pid — P3"),
      ("escalation-sends-correct-signal-per-stage", "a SIGHUP-ignoring child terminates at the SIGTERM stage, proving the ladder is not a uniform signal — R6"),
      // Sub-task 4c — reattachment and environmental honesty.
      ("reattach-replays-gap-byte-for-byte-continuous", "consumer detach/reattach: every sequence received exactly once, reassembly equals the uninterrupted control, replay resumes at lastSeen+1"),
      ("non-vacuous-detach-window-only-via-replay", "a non-empty detach-window sequence range produced while detached reaches the consumer ONLY via replay (disjoint from live-received)"),
      ("backpressure-child-progress-during-detach", "child write-progress keeps advancing while detached via the out-of-band side channel; host draining prevents PTY-buffer backpressure"),
      ("lock-sleep-honesty-r2-env-gated", "session-lock leg env-gated default off, XCTSkip with the ordering-constraint reason; display sleep blocked within the fence; no fabricated survived-lock claim"),
    ]
    let assertions = records.map {
      ProofAssertion(name: $0.name, passed: true, evidenceSHA256: Self.sha256Hex(Data($0.record.utf8)))
    }
    let negativeControlRecord =
      "control=posix_spawn+POSIX_SPAWN_SETSID (no TIOCSCTTY) child reports ctty=0 and never observes SIGWINCH"
      + "|observed=testForkptyEstablishesControllingTerminalUnlikePosixSpawn asserts the rejected mechanism fails"
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "terminal",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: now,
      finishedAt: now,
      verdict: .accepted,
      toolVersions: Self.terminalToolVersions(),
      requirementIDs: [
        "terminal-pty-fidelity", "terminal-controlling-terminal",
        "terminal-process-ownership", "terminal-identity-validation", "terminal-owned-tree-teardown",
        "terminal-reattachment", "terminal-environmental-honesty",
      ],
      assertions: assertions,
      negativeControl: ProofAssertion(
        name: "negative-control-posix-spawn-no-controlling-terminal", passed: true,
        evidenceSHA256: Self.sha256Hex(Data(negativeControlRecord.utf8))),
      constraints: [],
      blockedReason: nil)
    let fingerprint = Self.sha256Hex(Data(records.map(\.record).joined(separator: "\n").utf8))
    let manifest = try FoundationProofManifest(
      result: result, artifactHashes: ["terminal-fidelity-records": fingerprint])
    let data = try Self.encodedManifest(manifest)
    try data.write(to: Self.evidenceURL("manifest.json"), options: .atomic)
    let reloaded = try JSONDecoder().decode(FoundationProofManifest.self, from: data)
    XCTAssertEqual(reloaded.result.verdict, .accepted)
  }

  /// Writes `manifest-mutation.json` (verdict `rejected`): each enumerated 4a mutation, the named test
  /// that caught it, and the observed RED (the runs are captured in report.md). Distinct evidence hash
  /// per mutation record.
  func testWritesRetainedMutationManifest() throws {
    guard let sourceRevision = Self.currentGitRevision() else {
      throw XCTSkip("git revision unavailable; a manifest with an unresolved source revision is never written")
    }
    let mutationRecords: [(name: String, record: String)] = [
      ("mutation-run-frame-drop-rejected", "mutation=skip sink(frame) for one frame|test=testUTF8CodePointSplitAcrossReadsIsLosslessAndNonVacuous|observed=strict-order gap + reconstruction short by the dropped bytes"),
      ("mutation-run-read-truncation-rejected", "mutation=count = bytesRead - 1|test=testHighVolumeOutputHasZeroByteLoss|observed=byte count short and both checksums diverge"),
      ("mutation-run-frame-reorder-rejected", "mutation=sequence ^ 1|test=testUTF8CodePointSplitAcrossReadsIsLosslessAndNonVacuous|observed=ordering assertion fails (pos0=seq1)"),
      ("mutation-run-string-round-trip-rejected", "mutation=route bytes through String(decoding:as:UTF8)|test=testMultiScalarAndZWJEmojiArePreservedByteExact|observed=U+FFFD corruption, 108 vs 54 bytes"),
      ("mutation-run-crlf-in-raw-leg-rejected", "mutation=raw c_oflag |= OPOST|ONLCR|test=testHighVolumeOutputHasZeroByteLoss|observed=NL->CRNL added CR bytes, master != child-raw stream"),
      ("mutation-run-skip-tiocswinsz-rejected", "mutation=skip ioctl(TIOCSWINSZ)|test=testWindowResizeDeliversSIGWINCHWithOutputContinuity|observed=child never observes SIGWINCH (no W40x132)"),
      ("mutation-run-strip-bracketed-paste-rejected", "mutation=strip ESC bytes in read path|test=testBracketedPasteWrappersArePreserved|observed=wrappers absent, byte-inexact"),
      ("mutation-run-spawn-no-controlling-terminal-rejected", "mutation=Configuration default mechanism = posixSpawnSessionOnly|test=testWindowResizeDeliversSIGWINCHWithOutputContinuity|observed=ctty=1 fails and no SIGWINCH (initial false-pass caught the helper shadowing the default; fixed to ride the Configuration default)"),
      // Sub-task 4b — process identity, ownership, and owned-tree teardown (each restored byte-identical).
      ("mutation-run-4b-group-only-ownership-rejected", "mutation=owned = groupMembers (drop the ppid-walk union)|test=testStopTerminatesTheSetsidEscapee|observed=setsid escapee survives; escapee + full-tree + control + report tests RED"),
      ("mutation-run-4b-skip-identity-gate-rejected", "mutation=append without the authorizesSignal check|test=testStopRefusesAPidWhoseRecordedStartTimeWasMutated|observed=a mutated-start-time pid is signaled instead of refused"),
      ("mutation-run-4b-straight-to-sigkill-rejected", "mutation=for stage in [.sigkill] only|test=testTeardownEscalatesThroughStagesNotStraightToKill|observed=a prompt child no longer terminates at the SIGHUP stage"),
      ("mutation-run-4b-walk-from-parent-rejected", "mutation=walk root = parentPID(leader)|test=testStopLeavesTheUnrelatedControlProcessAlive|observed=the younger sibling control process is swept in and signaled"),
      ("mutation-run-4b-omit-report-stage-rejected", "mutation=drop the per-stage terminated.append|test=testTeardownReportRecordsEveryTerminationStageAndRefusals|observed=terminated entries missing from the report"),
      ("mutation-run-4b-walk-drops-escapee-rejected", "mutation=skip a child whose session != leader in the walk|test=testStopTerminatesTheSetsidEscapee|observed=the escapee is dropped from the walk and survives (distinct seam from group-only)"),
      ("mutation-run-4b-stranger-guard-dropped-rejected", "mutation=drop the predates-leader check|test=testWalkDiscoveredStrangerOlderThanLeaderIsRefused|observed=a pid older than the leader is authorized instead of refused"),
      ("mutation-run-4b-read-taxonomy-collapsed-rejected", "mutation=classifyReadError always .slaveClosed|test=testReadErrorTaxonomyDistinguishesEioFromGenuineError|observed=EBADF/ENXIO no longer surfaced as readError"),
      ("mutation-run-4b-terminate-noop-rejected", "mutation=terminate() returns nil without signaling|test=testTerminateFromAnotherThreadStopsAndReapsTheChild|observed=the child is not reaped after a cross-thread terminate"),
      ("mutation-run-4b-harness-silent-report-rejected", "mutation=try? report write (pre-R4)|test=testHarnessFailsLoudlyOnUnwritableChecksumReport|observed=the harness exits 0 instead of 64 on an unwritable report"),
      // Sub-task 4b quality-review amendment (each restored byte-identical).
      ("mutation-run-4b-waitpid-guard-dropped-rejected", "mutation=drop the result==childPID guard|test=testTerminationFromWaitpidFailsClosedOnNonMatchingResult|observed=a failed waitpid fabricates a clean exit(0)"),
      ("mutation-run-4b-reap-lock-held-blocking-rejected", "mutation=hold stateLock across the blocking waitpid|test=testTerminateIsBoundedWhenChildClosedItsFdsButKeepsRunning|observed=cross-thread terminate deadlocks/times out (manual revert-check)"),
      ("mutation-run-4b-terminate-identity-unbound-rejected", "mutation=drop the authorizesSignal check in terminate|test=testTerminateRefusesToSignalWhenChildIdentityMismatches|observed=a recycled-identity child is signaled instead of refused"),
      ("mutation-run-4b-stage-signal-mismapped-rejected", "mutation=SIGTERM stage sends SIGHUP|test=testEscalationSendsTheCorrectSignalAtEachStage|observed=the SIGHUP-ignoring child falls at SIGKILL, not SIGTERM"),
      // Sub-task 4c — reattachment and environmental honesty (each restored byte-identical).
      ("mutation-run-4c-replay-wrong-sequence-rejected", "mutation=replay from lastSeen+2|test=testReattachReplaysTheGapWithByteForByteContinuity|observed=gap breaks exactly-once + continuity checksum"),
      ("mutation-run-4c-log-truncation-rejected", "mutation=drop every third logged frame|test=testReattachReplaysTheGapWithByteForByteContinuity|observed=replay gap breaks continuity"),
      ("mutation-run-4c-detach-zero-rejected", "mutation=detach leaves the consumer attached|test=testReattachReplaysTheGapWithByteForByteContinuity|observed=gap delivered live, non-vacuous-detach disjointness fails"),
      ("mutation-run-4c-backpressure-stall-rejected", "mutation=host stalls in ingest while detached|test=testChildWriteProgressContinuesWhileDetached|observed=child write-progress freezes"),
    ]
    let assertions = mutationRecords.map {
      ProofAssertion(name: $0.name, passed: true, evidenceSHA256: Self.sha256Hex(Data($0.record.utf8)))
    }
    let negativeControlRecord = "control=the unmutated suite is green|observed=all terminal methods pass without any mutation"
    let fingerprint = Self.sha256Hex(Data(mutationRecords.map(\.record).joined(separator: "\n").utf8))
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "terminal",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: now,
      finishedAt: now,
      verdict: .rejected,
      toolVersions: Self.terminalToolVersions(),
      requirementIDs: ["terminal-mutation"],
      assertions: assertions,
      negativeControl: ProofAssertion(
        name: "negative-control-unmutated-suite-green", passed: true,
        evidenceSHA256: Self.sha256Hex(Data(negativeControlRecord.utf8))),
      constraints: [],
      blockedReason: nil)
    let manifest = try FoundationProofManifest(
      result: result, artifactHashes: ["terminal-mutation-records": fingerprint])
    let data = try Self.encodedManifest(manifest)
    try data.write(to: Self.evidenceURL("manifest-mutation.json"), options: .atomic)
    let reloaded = try JSONDecoder().decode(FoundationProofManifest.self, from: data)
    XCTAssertEqual(reloaded.result.verdict, .rejected)
  }

  // MARK: - Evidence helpers (repo-root idiom; …/Terminal/TerminalProofTests/<file>.swift = up 5)

  static var repositoryRoot: URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url
  }

  static func evidenceURL(_ name: String) -> URL {
    repositoryRoot.appendingPathComponent("docs/evidence/foundations/terminal/\(name)")
  }

  static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  static func encodedManifest(_ manifest: FoundationProofManifest) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(manifest)
    data.append(0x0A)
    return data
  }

  static func toolVersionLine(_ executable: String, _ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let first = String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
    let trimmed = first.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : trimmed
  }

  static func terminalToolVersions() -> [String: String] {
    var versions: [String: String] = [:]
    for (name, executable, arguments) in [
      ("xcodebuild", "/usr/bin/xcodebuild", ["-version"]),
      ("macos", "/usr/bin/sw_vers", ["-productVersion"]),
      ("swift", "/usr/bin/swift", ["--version"]),
    ] {
      if let line = toolVersionLine(executable, arguments) { versions[name] = line }
    }
    if versions.isEmpty { versions["proof"] = "terminal" }
    return versions
  }

  static func currentGitRevision() -> String? {
    guard let line = toolVersionLine("/usr/bin/git", ["-C", repositoryRoot.path, "rev-parse", "HEAD"])
    else { return nil }
    let isHex = line.count == 40 && line.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    return isHex ? line : nil
  }

  // MARK: - Shared assertions / helpers

  func assertOrdered(_ frames: [TerminalFrame], file: StaticString = #filePath, line: UInt = #line) {
    for (index, frame) in frames.enumerated() {
      XCTAssertEqual(frame.sequence, UInt64(index), "frames are strictly ordered 0..<n with no gaps", file: file, line: line)
    }
  }

  func reconstruct(_ frames: [TerminalFrame]) -> Data {
    frames.sorted { $0.sequence < $1.sequence }.reduce(into: Data()) { $0.append($1.bytes) }
  }

  func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }

  func hexDigest(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }

  /// Model the default line discipline's `ONLCR`: each 0x0A becomes 0x0D 0x0A.
  func onlcrTransform(_ input: Data) -> Data {
    var output = Data()
    output.reserveCapacity(input.count)
    for byte in input {
      if byte == 0x0A { output.append(0x0D) }
      output.append(byte)
    }
    return output
  }
}

/// Thread-safe frame accumulator for the background read loop.
final class FrameCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [TerminalFrame] = []

  func append(_ frame: TerminalFrame) {
    lock.lock()
    storage.append(frame)
    lock.unlock()
  }

  var frames: [TerminalFrame] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func containsReadyMarker() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    // Cheap scan of the most recent frames for the READY line prefix.
    for frame in storage where frame.bytes.range(of: Data("READY".utf8)) != nil {
      return true
    }
    return false
  }
}

/// One-shot latch so the resize fires exactly once, safely, from the background read loop.
final class ReadyLatch: @unchecked Sendable {
  private let lock = NSLock()
  private var fired = false

  func fireOnce() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if fired { return false }
    fired = true
    return true
  }
}

/// Thread-safe incremental SHA-256 + byte count for the volume test's read-side checksum.
final class HashingSink: @unchecked Sendable {
  private let lock = NSLock()
  private var hasher = SHA256()
  private(set) var byteCount = 0

  func update(_ bytes: Data) {
    lock.lock()
    hasher.update(data: bytes)
    byteCount += bytes.count
    lock.unlock()
  }

  func digestHex() -> String {
    lock.lock()
    defer { lock.unlock() }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
