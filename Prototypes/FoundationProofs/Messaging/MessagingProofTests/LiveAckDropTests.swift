import Foundation
import XCTest

@testable import MessagingPrototype

/// Sub-task 5c (offline-provable part of the live layer): the O-7 ack-drop parsers and the live
/// boundary observer's hook wiring are PURE and tested here against constructed data — no session,
/// no provider usage. The spawn/inject/RPC drive is live-only (exercised by the canary run).
final class LiveAckDropTests: XCTestCase {
  func testParseReceivedMarker() {
    let mid = UUID(), nonce = UUID()
    let data = Data("{\"messageID\":\"\(mid.uuidString)\",\"nonce\":\"\(nonce.uuidString)\"}".utf8)
    let parsed = LiveAckDropReader.parseReceived(data)
    XCTAssertEqual(parsed?.messageID, mid)
    XCTAssertEqual(parsed?.nonce, nonce)
  }

  func testParseAckRecord() {
    let mid = UUID(), nonce = UUID()
    let data = Data(
      "{\"messageID\":\"\(mid.uuidString)\",\"nonce\":\"\(nonce.uuidString)\",\"recipientGeneration\":7}".utf8)
    let record = LiveAckDropReader.parseAck(data)
    XCTAssertEqual(record?.messageID, mid)
    XCTAssertEqual(record?.nonce, nonce)
    XCTAssertEqual(record?.recipientGeneration, 7)
  }

  func testParseRejectsMalformed() {
    XCTAssertNil(LiveAckDropReader.parseReceived(Data("not json".utf8)))
    XCTAssertNil(LiveAckDropReader.parseAck(Data("{\"messageID\":\"x\"}".utf8)))
  }

  /// The live observer reads a real hook-drop file and runs the pure ladder (bounded, no session).
  func testLiveObserverReadsHookDropAndRunsLadder() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hookdrop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    let drop = dir.appendingPathComponent("signals.tsv")
    // A Stop at t=0 for session "S"; querying well past the quiet window → idle boundary at layer 1.
    try "Stop\tS\t2026-08-21T10:00:00Z\n".write(to: drop, atomically: true, encoding: .utf8)

    let observer = LiveSafeBoundaryObserver(
      hookDropPath: drop.path, sessionID: "S",
      activeTurnStartedAt: { nil }, ptyQuiescentSince: { nil }, processAlive: { true })
    let iso = ISO8601DateFormatter()
    let now = iso.date(from: "2026-08-21T10:00:05Z")!  // 5s past the Stop, > 1.5s quiet window
    let detection = observer.currentBoundary(now: now)
    XCTAssertEqual(detection.layer, .hookPrimary)
    XCTAssertTrue(detection.atIdleBoundary, "the live observer detects the post-Stop idle boundary")
  }

  func testCommandOSMessagePayloadCarriesMarkerAndFields() {
    let envelope = MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "o", recipientRole: "e",
      recipientGeneration: 2, createdAt: Date(timeIntervalSince1970: 1), expiresAt: nil,
      idempotencyKey: UUID(), body: "hello")
    let nonce = UUID()
    let text = CommandOSMessage.payloadText(DeliveryPayload(envelope: envelope, nonce: nonce))
    XCTAssertTrue(text.hasPrefix("COMMANDOS-MSG\n"))
    XCTAssertTrue(text.contains(envelope.messageID.uuidString))
    XCTAssertTrue(text.contains(nonce.uuidString))
    XCTAssertTrue(text.contains("\"recipientGeneration\":2"))
  }

  // MARK: - Fix A (carry-forward #5): the envelope body must be JSON-ESCAPED, not raw-interpolated.

  /// Parse the JSON out of a `COMMANDOS-MSG\n<json>\n` payload line (the wire form the recipient reads).
  private func parsePayloadJSON(_ text: String) throws -> [String: Any] {
    let prefix = "COMMANDOS-MSG\n"
    let rest = try XCTUnwrap(
      text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : nil,
      "payload must begin with the COMMANDOS-MSG marker line")
    let data = try XCTUnwrap(rest.trimmingCharacters(in: .newlines).data(using: .utf8))
    return try XCTUnwrap(
      JSONSerialization.jsonObject(with: data) as? [String: Any],
      "the envelope line must be valid JSON — a raw-interpolated body would break this")
  }

  private func envelope(body: String) -> MessageEnvelope {
    MessageEnvelope(
      messageID: UUID(), projectID: UUID(), senderRole: "o", recipientRole: "e",
      recipientGeneration: 7, createdAt: Date(timeIntervalSince1970: 1), expiresAt: nil,
      idempotencyKey: UUID(), body: body)
  }

  /// A body with quotes, a backslash, a newline, a tab, a slash and a non-ASCII run must round-trip verbatim
  /// through a real JSON parser. The prior raw interpolation produced invalid JSON (a false delivery FAIL).
  func testPayloadBodyWithHostileCharactersRoundTrips() throws {
    let hostile = "He said \"hi\"\nsecond \\ line\ttab / slash — 世界 café"
    let env = envelope(body: hostile)
    let nonce = UUID()
    let object = try parsePayloadJSON(
      CommandOSMessage.payloadText(DeliveryPayload(envelope: env, nonce: nonce)))
    XCTAssertEqual(object["body"] as? String, hostile, "the body must round-trip byte-for-byte")
    XCTAssertEqual(object["messageID"] as? String, env.messageID.uuidString)
    XCTAssertEqual(object["nonce"] as? String, nonce.uuidString)
    XCTAssertEqual((object["recipientGeneration"] as? NSNumber)?.uint64Value, 7)
  }

  /// A control character (U+0001) in the body must be escaped, not emitted raw — raw control bytes are
  /// invalid inside a JSON string (the exact class of body that produced a false FAIL before the fix).
  func testPayloadBodyWithControlCharacterProducesValidJSON() throws {
    let withControl = "before\u{01}after"
    let object = try parsePayloadJSON(
      CommandOSMessage.payloadText(DeliveryPayload(envelope: envelope(body: withControl), nonce: UUID())))
    XCTAssertEqual(object["body"] as? String, withControl)
  }

  // MARK: - PTY backpressure: draining the recipient's PTY lets a backpressured child progress.

  func testDrainInBackgroundLetsABackpressuredChildComplete() throws {
    let sentinel = NSTemporaryDirectory() + "commandos-drain-\(UUID().uuidString)"
    try? FileManager.default.removeItem(atPath: sentinel)
    // The child writes ~512 KB to its PTY stdout, THEN touches the sentinel. With the master fd
    // UNDRAINED the kernel PTY buffer fills and the child blocks on write before the touch — so the
    // sentinel appears ONLY if something drains the PTY. This is the exact backpressure the live
    // recipient hit (executable-probed: undrained → never signals; drained → signals in ~1.8 s).
    let script = "dd if=/dev/zero bs=1024 count=512 2>/dev/null | tr '\\0' 'A'; : > \"\(sentinel)\""
    let session = PTYSession(configuration: PTYSession.Configuration(
      harnessPath: "/bin/sh", arguments: ["-c", script]))
    try session.start()
    ClaudeCrossSessionLiveTransport.drainInBackground(session)
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline && !FileManager.default.fileExists(atPath: sentinel) {
      Thread.sleep(forTimeInterval: 0.05)
    }
    let completed = FileManager.default.fileExists(atPath: sentinel)
    _ = try? session.terminate()
    try? FileManager.default.removeItem(atPath: sentinel)
    XCTAssertTrue(
      completed,
      "draining the PTY in the background must let the backpressured child finish; without the drain it stalls")
  }

  // MARK: - B2 gate ii: duplicate / rogue-receipt fail-loud audit (over a real temp ack drop)

  private func makeAckDrop() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ackdrop-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }

  /// Writes a well-formed O-7 ack file `<messageID>.ack.json` and returns its filename.
  @discardableResult
  private func writeAck(
    _ messageID: UUID, in dir: URL, nonce: UUID = UUID(), generation: UInt64 = 1
  ) throws -> String {
    let name = "\(messageID.uuidString).ack.json"
    let json =
      "{\"messageID\":\"\(messageID.uuidString)\",\"nonce\":\"\(nonce.uuidString)\","
      + "\"recipientGeneration\":\(generation)}"
    try json.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    return name
  }

  /// A clean run — only the acks the harness routed — has NO violation.
  func testAuditCleanWhenOnlyExpectedThisRunAcks() throws {
    let dir = try makeAckDrop()
    let m1 = UUID(), m2 = UUID()
    try writeAck(m1, in: dir)
    try writeAck(m2, in: dir)
    let violations = AckDropAudit.audit(
      ackDropDirectory: dir.path, expectedMessageIDs: [m1, m2], priorAckFiles: [])
    XCTAssertTrue(violations.isEmpty)
  }

  /// A this-run ack for a messageID the harness did NOT route here is a rogue receipt → fail loud.
  func testAuditFlagsRogueAckWithUnexpectedMessageID() throws {
    let dir = try makeAckDrop()
    let m1 = UUID(), rogue = UUID()
    try writeAck(m1, in: dir)
    try writeAck(rogue, in: dir)
    let violations = AckDropAudit.audit(
      ackDropDirectory: dir.path, expectedMessageIDs: [m1], priorAckFiles: [])
    XCTAssertTrue(violations.contains(.unexpectedAck(messageID: rogue)))
  }

  /// MORE this-run acks than routed is the ack-count>1 signal (asserted alongside the unexpected ack).
  func testAuditFlagsAckCountExceedsExpected() throws {
    let dir = try makeAckDrop()
    let m1 = UUID(), rogue = UUID()
    try writeAck(m1, in: dir)
    try writeAck(rogue, in: dir)
    let violations = AckDropAudit.audit(
      ackDropDirectory: dir.path, expectedMessageIDs: [m1], priorAckFiles: [])
    XCTAssertTrue(violations.contains(.ackCountExceedsExpected(observed: 2, expected: 1)))
  }

  /// STALE-ACK SCOPING (the required case): a prior-run ack (in the baseline snapshot) must NOT be flagged,
  /// even though its messageID is not in this run's expected set — the ack drop is not cleared between runs.
  func testAuditIgnoresStalePriorRunAck() throws {
    let dir = try makeAckDrop()
    let stale = UUID()
    let staleName = try writeAck(stale, in: dir)  // prior run's ack, still on disk
    let m1 = UUID()
    try writeAck(m1, in: dir)  // this run's legit ack
    let violations = AckDropAudit.audit(
      ackDropDirectory: dir.path, expectedMessageIDs: [m1], priorAckFiles: [staleName])
    XCTAssertTrue(violations.isEmpty, "a stale prior-run ack (in the snapshot) must NOT be flagged")
  }

  /// A genuine NEW rogue ack MUST be flagged even while a stale prior-run ack is present and ignored.
  func testAuditFlagsNewRogueEvenWhenStalePresent() throws {
    let dir = try makeAckDrop()
    let stale = UUID()
    let staleName = try writeAck(stale, in: dir)
    let m1 = UUID(), rogue = UUID()
    try writeAck(m1, in: dir)
    try writeAck(rogue, in: dir)  // NEW this-run rogue (not in the snapshot)
    let violations = AckDropAudit.audit(
      ackDropDirectory: dir.path, expectedMessageIDs: [m1], priorAckFiles: [staleName])
    XCTAssertTrue(violations.contains(.unexpectedAck(messageID: rogue)), "the new rogue ack is flagged")
    XCTAssertFalse(
      violations.contains(.unexpectedAck(messageID: stale)), "the stale ack stays ignored")
  }

  /// A SAME-messageID redelivery folds to ONE ack file (O-7 idempotency, spec fault 5) — NOT a violation.
  func testAuditSameMessageIDRedeliveryIsNotAViolation() throws {
    let dir = try makeAckDrop()
    let m1 = UUID()
    try writeAck(m1, in: dir)  // a redelivery re-writes the SAME messageID-keyed file — still one file
    let violations = AckDropAudit.audit(
      ackDropDirectory: dir.path, expectedMessageIDs: [m1], priorAckFiles: [])
    XCTAssertTrue(violations.isEmpty, "same-messageID idempotent fold is a FEATURE, not a duplicate")
  }

  /// The fail-loud downgrade: a would-be `accepted` cell becomes `blocked` on ANY violation.
  func testReceiptGuardDowngradesAcceptedToBlockedOnViolation() {
    let (verdict, note) = ReceiptGuard.apply(
      verdict: .accepted, note: "acknowledged", violations: [.unexpectedAck(messageID: UUID())])
    XCTAssertEqual(verdict, .blocked)
    XCTAssertTrue(note.contains("duplicate/rogue receipt"))
  }

  /// No violation → the verdict and note pass through unchanged (a clean run still accepts).
  func testReceiptGuardLeavesCleanVerdictUnchanged() {
    let (verdict, note) = ReceiptGuard.apply(verdict: .accepted, note: "acknowledged", violations: [])
    XCTAssertEqual(verdict, .accepted)
    XCTAssertEqual(note, "acknowledged")
  }

  // MARK: - B2 day-2: busy DONE freshness (DONE > received, not > ack)

  /// Write a file with an EXPLICIT modification date, so freshness ordering is deterministic (no sleeps).
  private func writeFile(_ url: URL, modified: Date) throws {
    try Data("x".utf8).write(to: url)
    try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
  }

  /// A DONE that POST-DATES this cell's task start is fresh — the task ran to completion after we started it.
  func testBusyDoneFreshWhenDonePostDatesTaskStart() throws {
    let dir = try makeAckDrop()
    let done = dir.appendingPathComponent("DONE")
    let taskStarted = Date(timeIntervalSince1970: 1000)
    try writeFile(done, modified: Date(timeIntervalSince1970: 1010))  // task finished 10s after it started
    XCTAssertTrue(BusyDoneFreshness.isFresh(doneMarkerPath: done.path, taskStartedAt: taskStarted))
  }

  /// A STALE DONE (predating THIS cell's task start — a prior run's / cell's marker) is NOT fresh.
  func testBusyDoneStaleWhenDonePredatesTaskStart() throws {
    let dir = try makeAckDrop()
    let done = dir.appendingPathComponent("DONE")
    try writeFile(done, modified: Date(timeIntervalSince1970: 900))  // stale — before this cell's task began
    XCTAssertFalse(
      BusyDoneFreshness.isFresh(doneMarkerPath: done.path, taskStartedAt: Date(timeIntervalSince1970: 1000)),
      "a DONE older than this cell's task-start is a stale marker, never its proof")
  }

  /// CRITICAL (claude hold-then-deliver): the message is delivered AFTER the task finishes, so DONE
  /// PRE-dates the `received` marker — yet the cell is still FRESH (anchored on task-start, not received).
  /// A `received`-anchored check would falsely block this legitimately-passing claude-busy cell.
  func testBusyDoneFreshEvenWhenDonePredatesReceived() throws {
    let dir = try makeAckDrop()
    let done = dir.appendingPathComponent("DONE")
    let received = dir.appendingPathComponent("m.received")
    let taskStarted = Date(timeIntervalSince1970: 1000)
    try writeFile(done, modified: Date(timeIntervalSince1970: 1005))      // task done at 1005
    try writeFile(received, modified: Date(timeIntervalSince1970: 1010))  // message delivered LATER at 1010
    XCTAssertTrue(
      BusyDoneFreshness.isFresh(doneMarkerPath: done.path, taskStartedAt: taskStarted),
      "hold-then-deliver: DONE < received is the NORMAL order — task-start anchor must still pass it")
    // Sanity: the received marker really is after DONE (the order that would break a received-anchor check).
    let doneMtime = try XCTUnwrap(
      (try FileManager.default.attributesOfItem(atPath: done.path))[.modificationDate] as? Date)
    let recvMtime = try XCTUnwrap(
      (try FileManager.default.attributesOfItem(atPath: received.path))[.modificationDate] as? Date)
    XCTAssertLessThan(doneMtime, recvMtime)
  }

  /// A missing DONE (task not finished) is NOT fresh — fail-closed.
  func testBusyDoneNotFreshWhenDoneMissing() throws {
    let dir = try makeAckDrop()
    XCTAssertFalse(
      BusyDoneFreshness.isFresh(
        doneMarkerPath: dir.appendingPathComponent("DONE").path,
        taskStartedAt: Date(timeIntervalSince1970: 1000)))
  }

  // MARK: - B2 day-2: recipient-level gate-(ii) application

  private func record(_ sender: MessagingAccount, _ recipient: MessagingAccount, _ verdict: CellVerdict)
    -> CellRecord
  {
    CellRecord(
      key: CellKey(sender: sender, recipient: recipient, scenario: .idle), verdict: verdict, note: "ok")
  }

  /// A recipient with an audit violation has ALL its cells downgraded to blocked; a DIFFERENT recipient's
  /// cells (no violation) are untouched. This is the recipient-level backstop.
  func testRecipientAuditDowngradesAllCellsOfViolatingRecipient() {
    let records = [
      record(.codexPersonal, .claudeWork, .accepted),  // CP -> CW (compromised recipient)
      record(.codexWork, .claudeWork, .accepted),       // CX -> CW (same recipient — also downgraded)
      record(.claudeWork, .codexPersonal, .accepted),   // a codex recipient — untouched
    ]
    let violations: [MessagingAccount: [AckDropAudit.Violation]] = [
      .claudeWork: [.unexpectedAck(messageID: UUID())]
    ]
    let out = RecipientAuditWiring.apply(records: records, violationsByRecipient: violations)
    XCTAssertEqual(out.filter { $0.key.recipient == .claudeWork }.map(\.verdict), [.blocked, .blocked])
    XCTAssertEqual(out.first { $0.key.recipient == .codexPersonal }?.verdict, .accepted)
  }

  /// No violations anywhere → every record passes through unchanged.
  func testRecipientAuditLeavesCleanRecordsUnchanged() {
    let records = [record(.codexPersonal, .claudeWork, .accepted)]
    let out = RecipientAuditWiring.apply(records: records, violationsByRecipient: [:])
    XCTAssertEqual(out.map(\.verdict), [.accepted])
  }

  /// The claude busy task carries the pinned steps + per-cell DONE, and — unlike the codex variant — NO
  /// mid-turn ack clause (claude receives the COMMANDOS-MSG separately, at the post-task boundary).
  func testClaudeBusyTaskCarriesStepsAndDoneMarkerWithoutMidTurnAck() {
    let task = CommandOSMessage.claudeBusyTask(
      stepDirectory: "/d/busy", doneMarkerPath: "/d/busy/DONE", steps: 3, holdSeconds: 2)
    XCTAssertTrue(task.contains("/d/busy/step-1"))
    XCTAssertTrue(task.contains("/d/busy/step-3"))
    XCTAssertTrue(task.contains("/d/busy/DONE"))
    XCTAssertTrue(task.contains("sleep 2"))
    XCTAssertFalse(task.contains("COMMANDOS-MSG"), "the message is delivered separately, not in this task")
    XCTAssertFalse(task.lowercased().contains("added to this turn"), "no codex mid-turn-steer clause")
  }

  // MARK: - B2 day-2 fix: anchored session correlation (a stale prior-run SessionStart must not qualify)

  private func sessionStart(_ id: String, _ t: TimeInterval) -> HookSignal {
    HookSignal(event: .sessionStart, sessionID: id, timestamp: Date(timeIntervalSince1970: t))
  }

  /// The RED-first case: a drop holding ONLY stale prior-run SessionStarts (all before this cell's launch)
  /// does NOT satisfy readiness and yields no fresh session id. (The un-anchored code would ride a stale
  /// record — the exact day-2 live bug.)
  func testStaleOnlyDropDoesNotSatisfyReadiness() {
    let stale = [sessionStart("old-a", 1000), sessionStart("old-b", 1050)]  // both before the anchor
    let launch = Date(timeIntervalSince1970: 2000)
    XCTAssertFalse(HookDropSignals.hasFreshSessionStart(stale, notBefore: launch))
    XCTAssertNil(HookDropSignals.freshSessionID(stale, notBefore: launch))
  }

  /// A fresh SessionStart at/after the launch anchor qualifies and is selected over stale records.
  func testFreshSessionIDPicksThisCellsSessionOverStale() {
    let signals = [
      sessionStart("stale", 1000),  // prior run
      sessionStart("mine", 2001),   // this cell's recipient, just after launch
    ]
    let launch = Date(timeIntervalSince1970: 2000)
    XCTAssertTrue(HookDropSignals.hasFreshSessionStart(signals, notBefore: launch))
    XCTAssertEqual(HookDropSignals.freshSessionID(signals, notBefore: launch), "mine")
  }

  /// A SessionStart in the SAME second as the (floored) launch anchor still qualifies — the live caller
  /// floors the launch instant because hook timestamps are whole-second.
  func testFreshSessionIDAcceptsSameSecondAsAnchor() {
    let signals = [sessionStart("mine", 2000)]
    XCTAssertEqual(
      HookDropSignals.freshSessionID(signals, notBefore: Date(timeIntervalSince1970: 2000)), "mine")
  }

  // MARK: - Cross-session self-pair readiness reads the drop FILE, anchored to the launch instant

  private func writeDrop(_ lines: [(String, String, TimeInterval)]) throws -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("xsession-ready-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.appendingPathComponent("signals.tsv").path
    let text = lines
      .map { "\($0.0)\t\($0.1)\t\(formatter.string(from: Date(timeIntervalSince1970: $0.2)))" }
      .joined(separator: "\n") + "\n"
    try text.write(toFile: path, atomically: true, encoding: .utf8)
    return path
  }

  /// RED-first for the cross-session `:839` migration: a per-account drop holding ONLY a stale prior-run
  /// SessionStart (before this recipient's launch) must NOT satisfy cross-session readiness. The retired
  /// un-anchored `hookDropHasSessionStart` reported ready here — the exact latent day-2 bug on this path.
  func testCrossSessionRecipientReadinessRejectsStaleOnlyDropFile() throws {
    let launch = Date(timeIntervalSince1970: 2000)
    let path = try writeDrop([("SessionStart", "old-run", 1000)])  // before the anchor
    XCTAssertFalse(HookDropSignals.recipientHasStarted(hookDropPath: path, notBefore: launch))
  }

  /// A fresh SessionStart at/after the launch anchor, read from the drop file, satisfies readiness.
  func testCrossSessionRecipientReadinessAcceptsFreshDropFile() throws {
    let launch = Date(timeIntervalSince1970: 2000)
    let path = try writeDrop([("SessionStart", "old-run", 1000), ("SessionStart", "mine", 2001)])
    XCTAssertTrue(HookDropSignals.recipientHasStarted(hookDropPath: path, notBefore: launch))
  }

  /// A missing/unreadable drop is not-ready, never a crash (fail-open readiness keeps waiting to deadline).
  func testCrossSessionRecipientReadinessTreatsMissingDropAsNotReady() {
    let missing = FileManager.default.temporaryDirectory
      .appendingPathComponent("no-such-\(UUID().uuidString).tsv").path
    XCTAssertFalse(
      HookDropSignals.recipientHasStarted(hookDropPath: missing, notBefore: Date(timeIntervalSince1970: 2000)))
  }
}
