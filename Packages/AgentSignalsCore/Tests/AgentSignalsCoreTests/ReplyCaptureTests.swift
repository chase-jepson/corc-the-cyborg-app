import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// MUST-2 (review-install, 2026-10-11), R-C1b: a `Stop` line holds 1 KB of its reply, and the transcript's turn
/// never comes in a session that writes no `turn_duration`. The helper keeps the whole reply of a `Stop` that
/// holds a rotation marker in a file the line names (`ReplyCapture`); these pin which replies it keeps, what the
/// line says, and that a file's bytes count only as the reply that line describes.
final class ReplyCaptureTests: XCTestCase {
  private static let nonce = "0123456789abcdef"
  private static let token = "00112233445566778899aabbccddeeff"

  /// A handoff of about 2.4 KB between its marker lines, as the request asks for it.
  private static let handoff = (["CORC-HANDOFF-BEGIN \(nonce)"]
    + Array(repeating: "Next: a line of the handoff that is long enough to matter.", count: 40)
    + ["STATUS: working", "CORC-HANDOFF-END \(nonce)"]).joined(separator: "\n")

  /// What the keeper was asked to keep.
  private final class Kept {
    var replies: [Data] = []
  }

  /// The spool line of a hook run with `fields` as its stdin, the keeper answering `token`.
  private func line(_ fields: [String: Any], keeping kept: Kept?, token: String? = ReplyCaptureTests.token) throws -> Data {
    var stdin = fields
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = "/private/tmp/no-such-transcript.jsonl"
    let data = try JSONSerialization.data(withJSONObject: stdin)
    let keep: ((Data) -> String?)? = kept.map { kept in
      { reply in
        kept.replies.append(reply)
        return token
      }
    }
    return ClaudeHookProjection.line(
      stdin: data, event: fields["hook_event_name"] as? String ?? "", agent: testAgent, generation: 1, at: Clock.at(1),
      keepReply: keep)
  }

  private func stop(_ reply: String) -> [String: Any] {
    ["hook_event_name": "Stop", "prompt_id": "req", "last_assistant_message": reply, "background_tasks": []]
  }

  private func turnEnd(of line: Data) throws -> TurnEnd {
    let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
    guard case .hook(let event) = reader.read(line: Data(line.dropLast()), now: Clock.at(2)), case .stop(let end) = event.kind
    else {
      XCTFail("not a Stop line: \(String(decoding: line, as: UTF8.self))")
      throw CancellationError()
    }
    return end
  }

  private func fields(of line: Data) throws -> [String: Any] {
    try XCTUnwrap(try JSONSerialization.jsonObject(with: line) as? [String: Any])
  }

  // MARK: Which replies are kept

  /// ⟲ The headline: a `Stop` whose reply holds a rotation marker and is longer than the line's 1 KB head hands
  /// the keeper the WHOLE reply, and its line names the file and the SHA-256 of its bytes, beside the head and
  /// length it always had. The line still fits one atomic append.
  func testAStopWithARotationMarkerKeepsItsWholeReplyAndNamesItsFile() throws {
    let kept = Kept()
    XCTAssertGreaterThan(Self.handoff.utf8.count, 2 * SignalSpool.replyHeadBytes)

    let line = try line(stop(Self.handoff), keeping: kept)

    XCTAssertEqual(kept.replies, [Data(Self.handoff.utf8)], "the whole reply, once")
    XCTAssertLessThanOrEqual(line.count, SignalSpool.maxLineBytes + 1)
    let end = try turnEnd(of: line)
    let digest = ReplyCapture.digest(of: Data(Self.handoff.utf8))
    XCTAssertEqual(end.capture, ReplyCapture.Reference(file: Self.token, digest: digest))
    XCTAssertEqual(end.replyLength, Self.handoff.utf8.count)
    XCTAssertEqual(end.replyHead?.utf8.count, SignalSpool.replyHeadBytes, "the line itself still keeps 1 KB")
    XCTAssertEqual(end.promptID, "req")
  }

  /// ⟲ CommandOS does not start storing every reply: a long reply with no rotation marker is not kept, and its
  /// line names no file — hex ids and the bare words alone are no marker.
  func testAStopWithNoRotationMarkerKeepsNothing() throws {
    let kept = Kept()
    let plain = String(repeating: "Fixed the parser at commit 0123456789abcdef. CORC-HANDOFF-BEGIN is a word.\n", count: 40)

    let line = try line(stop(plain), keeping: kept)

    XCTAssertEqual(kept.replies, [])
    XCTAssertNil(try turnEnd(of: line).capture)
    XCTAssertNil(try fields(of: line)["reply_file"])
    XCTAssertNil(try fields(of: line)["reply_sha256"])
  }

  /// ⟲ A reply that fits the line's head is whole there already: no file.
  func testAReplyThatFitsTheLineNeedsNoFile() throws {
    let kept = Kept()
    let ready = "CORC-READY \(Self.nonce)"

    let end = try turnEnd(of: try line(stop(ready), keeping: kept))

    XCTAssertEqual(kept.replies, [])
    XCTAssertNil(end.capture)
    XCTAssertEqual(end.replyHead, ready)
    XCTAssertEqual(end.replyLength, ready.utf8.count)
  }

  /// ⟲ review-rot4 L4, the boundary: a rotation reply of exactly the 1024 bytes its line holds makes no file and
  /// is whole on the line; one byte more is kept in a file.
  func testAReplyOfExactlyTheLinesHeadMakesNoFileAndOneByteMoreDoes() throws {
    let marker = "\nCORC-READY \(Self.nonce)"
    let fits = String(repeating: "x", count: SignalSpool.replyHeadBytes - marker.utf8.count) + marker
    XCTAssertEqual(fits.utf8.count, SignalSpool.replyHeadBytes)
    let kept = Kept()

    let atTheHead = try turnEnd(of: try line(stop(fits), keeping: kept))
    XCTAssertEqual(kept.replies, [], "1024 bytes: whole on the line")
    XCTAssertNil(atTheHead.capture)
    XCTAssertEqual(atTheHead.replyHead, fits)

    let over = try turnEnd(of: try line(stop("x" + fits), keeping: kept))
    XCTAssertEqual(kept.replies.map(\.count), [SignalSpool.replyHeadBytes + 1], "1025 bytes: kept")
    XCTAssertEqual(over.capture?.file, Self.token)
  }

  /// ⟲ Only a `Stop` keeps its reply: a failed turn's text, a tool hook's or an unknown event's never does.
  func testOnlyAStopKeepsItsReply() throws {
    let kept = Kept()
    for event in ["StopFailure", "SubagentStop", "PostToolUse", "UserPromptSubmit"] {
      let line = try line(
        ["hook_event_name": event, "prompt_id": "req", "last_assistant_message": Self.handoff, "error": "overloaded"],
        keeping: kept)
      XCTAssertNil(try fields(of: line)["reply_file"], event)
    }
    XCTAssertEqual(kept.replies, [])
  }

  /// ⟲ A reply the keeper could not keep (over its cap, no folder, an error) names no file: the line is as it was
  /// before files were kept, and its reader waits for the transcript.
  func testAReplyThatCouldNotBeKeptNamesNoFile() throws {
    let kept = Kept()

    let line = try line(stop(Self.handoff), keeping: kept, token: nil)

    XCTAssertEqual(kept.replies.count, 1, "it was offered")
    let end = try turnEnd(of: line)
    XCTAssertNil(end.capture)
    XCTAssertNil(try fields(of: line)["reply_sha256"], "no digest of a file that is not there")
    XCTAssertEqual(end.replyLength, Self.handoff.utf8.count)
  }

  /// ⟲ review-rot4 SHOULD-1: a reply over the cap is not the keeper's to refuse: on the hook's 200 ms path it is
  /// never scanned, copied or hashed. One of exactly the cap is offered.
  func testAReplyOverTheCapIsNeverOfferedToTheKeeper() throws {
    let kept = Kept()
    let largest = String(repeating: "x", count: ReplyCapture.maximumBytes - Self.handoff.utf8.count) + Self.handoff
    XCTAssertEqual(largest.utf8.count, ReplyCapture.maximumBytes)

    let line = try line(stop(largest + "x"), keeping: kept)

    XCTAssertEqual(kept.replies, [], "over the cap: not offered")
    XCTAssertNil(try turnEnd(of: line).capture)
    XCTAssertEqual(try turnEnd(of: line).replyLength, ReplyCapture.maximumBytes + 1)
    _ = try self.line(stop(largest), keeping: kept)
    XCTAssertEqual(kept.replies.count, 1, "exactly the cap: offered")
  }

  /// ⟲ With no keeper (every caller but the hook helper) no reply is kept.
  func testWithoutAKeeperNoFileIsNamed() throws {
    XCTAssertNil(try turnEnd(of: try line(stop(Self.handoff), keeping: nil)).capture)
  }

  /// ⟲ A long reply whose markers push the line past its cap loses its head, as before — and still names its
  /// file, so its whole reply can be read.
  func testATrimmedLineStillNamesItsFile() throws {
    let kept = Kept()
    let ids = (0..<40).map { String(format: "%064x", $0 + 1) }.joined(separator: " ")
    let reply = String(repeating: "\u{1}", count: 500) + "\n" + Self.handoff + "\n" + ids

    let line = try line(stop(reply), keeping: kept)

    XCTAssertLessThanOrEqual(line.count, SignalSpool.maxLineBytes + 1)
    XCTAssertEqual(try fields(of: line)["trimmed"] as? Bool, true)
    let end = try turnEnd(of: line)
    XCTAssertEqual(end.capture?.file, Self.token)
    XCTAssertEqual(end.capturedReply(from: Data(reply.utf8)), reply)
  }

  // MARK: The marker

  /// ⟲ A rotation marker is one of the rotation's three words, a space and a marker as `PromptMarkers` reads one —
  /// in either case, alone on a line or not. A word with no nonce, a short, long or non-hex one, or one that runs
  /// on into a letter is none.
  func testARotationMarkerIsAWordAndANonce() {
    for word in [CorcWords.handoffBegin, CorcWords.handoffEnd, CorcWords.ready].flatMap(\.accepted) {  // the new words and the old
      XCTAssertTrue(ReplyCapture.holdsRotationMarker("\(word) \(Self.nonce)"), word)
      XCTAssertTrue(ReplyCapture.holdsRotationMarker("text\n**\(word) \(Self.nonce.uppercased())**\nmore"), word)
      XCTAssertTrue(ReplyCapture.holdsRotationMarker("\(word) is a word; then: \(word) \(Self.nonce)."), "a later one counts")
      XCTAssertTrue(ReplyCapture.holdsRotationMarker("\(word) " + String(repeating: "a", count: PromptMarkers.maximumLength)))
      XCTAssertFalse(ReplyCapture.holdsRotationMarker(word), word)
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word) 0123abc"), "7 digits")
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word) " + String(repeating: "a", count: PromptMarkers.maximumLength + 1)))
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word) \(Self.nonce)g"), "runs on into a letter")
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word) the-nonce-goes-here"), word)
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word)\(Self.nonce)"), "no space")
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word)-\(Self.nonce)"), "a hyphen is no space")
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word)\n\(Self.nonce)"), "nor is a line break")
      XCTAssertTrue(ReplyCapture.holdsRotationMarker("\(word) \(Self.nonce)\n"), "the nonce may end its line")
      XCTAssertTrue(ReplyCapture.holdsRotationMarker("\(word) \(word) \(Self.nonce)"), "the word may come twice")
      XCTAssertFalse(ReplyCapture.holdsRotationMarker("\(word.lowercased()) \(Self.nonce)"), "another word")
    }
    XCTAssertFalse(ReplyCapture.holdsRotationMarker(""))
    XCTAssertFalse(ReplyCapture.holdsRotationMarker("COMMANDOS-MESSAGE \(Self.nonce)"))
  }

  /// The best of five runs of `work`: a slow run on a busy Mac is not the scan's own cost.
  private func seconds(_ work: () -> Void) -> TimeInterval {
    (0..<5).map { _ in
      let started = Date()
      work()
      return Date().timeIntervalSince(started)
    }.min() ?? 0
  }

  /// ⟲ review-rot4 SHOULD-1: the hook has 200 ms, so the scan's work grows with the text's length only. The
  /// largest reply made of the rotation's own words with no nonce after them — the most the scan can be made to
  /// look at, about 10,000 words — scans in a few milliseconds, and a marker before or after them is still found.
  func testTheMarkerScanOfTheLargestReplyStaysWithinItsBudget() {
    let unit = "CORC-HANDOFF-BEGIN CORC-HANDOFF-END CORC-READY not-a-nonce "
    let words = String(repeating: unit, count: ReplyCapture.maximumBytes / unit.utf8.count)
    XCTAssertGreaterThan(words.utf8.count, ReplyCapture.maximumBytes - unit.utf8.count)
    var isFound = true

    let elapsed = seconds { isFound = ReplyCapture.holdsRotationMarker(words) }

    XCTAssertFalse(isFound)
    print("marker scan of the largest reply: \(String(format: "%.5f", elapsed)) s")
    XCTAssertLessThan(elapsed, 0.02, "a 256 KB reply of marker words took \(elapsed) s")
    XCTAssertTrue(ReplyCapture.holdsRotationMarker(words + "CORC-READY \(Self.nonce)"))
    XCTAssertTrue(ReplyCapture.holdsRotationMarker("CORC-HANDOFF-END \(Self.nonce) " + words))
  }

  // MARK: A file's bytes are the reply only when the line says so

  private func keptEnd(_ reply: String = ReplyCaptureTests.handoff) throws -> TurnEnd {
    try turnEnd(of: try line(stop(reply), keeping: Kept()))
  }

  /// ⟲ The bytes the helper kept read as the whole reply.
  func testTheKeptBytesReadAsTheWholeReply() throws {
    let end = try keptEnd()

    XCTAssertEqual(end.capturedReply(from: Data(Self.handoff.utf8)), Self.handoff)
  }

  /// ⟲ A cut file is not the reply: fewer bytes than the line's length, or more.
  func testACutOrGrownFileIsNotTheReply() throws {
    let end = try keptEnd()
    let bytes = Data(Self.handoff.utf8)

    XCTAssertNil(end.capturedReply(from: bytes.prefix(bytes.count - 1)))
    XCTAssertNil(end.capturedReply(from: bytes.prefix(SignalSpool.replyHeadBytes)))
    XCTAssertNil(end.capturedReply(from: bytes + Data("x".utf8)))
    XCTAssertNil(end.capturedReply(from: Data()))
  }

  /// ⟲ The length check stands on its own: bytes whose SHA-256 the line names, but not of the length it names,
  /// are not the reply.
  func testBytesOfAnotherLengthThanTheLinesAreNotTheReply() throws {
    let bytes = Data(Self.handoff.utf8)
    let reference = try XCTUnwrap(ReplyCapture.Reference(file: Self.token, digest: ReplyCapture.digest(of: bytes)))
    let end = TurnEnd(promptID: "req", replyHead: "COMMANDOS", replyLength: bytes.count + 1, capture: reference)

    XCTAssertNil(end.capturedReply(from: bytes))
    XCTAssertNotNil(
      TurnEnd(promptID: "req", replyHead: "COMMANDOS", replyLength: bytes.count, capture: reference).capturedReply(from: bytes))
  }

  /// ⟲ Bytes of the right length that are not the ones the helper kept — another rotation's nonce in the marker
  /// lines, say — are not the reply.
  func testChangedBytesOfTheSameLengthAreNotTheReply() throws {
    let end = try keptEnd()
    let other = Self.handoff.replacingOccurrences(of: Self.nonce, with: "fedcba9876543210")
    XCTAssertEqual(other.utf8.count, Self.handoff.utf8.count)

    XCTAssertNil(end.capturedReply(from: Data(other.utf8)))
  }

  /// ⟲ Bytes that are not UTF-8 never become text, whatever the line says of them.
  func testBytesThatAreNotTextAreNotTheReply() throws {
    let bytes = Data([0x43, 0x4F, 0xFF, 0xFE, 0x80]) + Data(Self.handoff.utf8)
    let reference = try XCTUnwrap(ReplyCapture.Reference(file: Self.token, digest: ReplyCapture.digest(of: bytes)))
    let end = TurnEnd(promptID: "req", replyHead: "CO", replyLength: bytes.count, capture: reference)

    XCTAssertNil(end.capturedReply(from: bytes))
  }

  /// ⟲ An end whose line names no file has no whole reply to take from any bytes.
  func testAnEndThatNamesNoFileTakesNoBytes() {
    let end = TurnEnd(promptID: "req", replyHead: "COMMANDOS", replyLength: Self.handoff.utf8.count)

    XCTAssertNil(end.capturedReply(from: Data(Self.handoff.utf8)))
  }

  /// ⟲ A spool line is read, never trusted: a `reply_file` that is not exactly 32 lowercase hex digits — a path
  /// most of all — or a digest of another shape names no file.
  func testAFileNameOfAnotherShapeIsNotRead() throws {
    let good = try line(stop(Self.handoff), keeping: Kept())
    let digest = ReplyCapture.digest(of: Data(Self.handoff.utf8))
    XCTAssertNotNil(try turnEnd(of: good).capture)
    let badFiles = ["../../../outside/notes.txt", "../" + String(Self.token.dropFirst(3)), Self.token.uppercased(), Self.token + "0", ""]
    for file in badFiles {
      var changed = try fields(of: good)
      changed["reply_file"] = file
      let line = try JSONSerialization.data(withJSONObject: changed) + Data("\n".utf8)
      XCTAssertNil(try turnEnd(of: line).capture, file)
    }
    for bad in [String(digest.dropLast()), digest.uppercased(), digest + "0"] {
      var changed = try fields(of: good)
      changed["reply_sha256"] = bad
      let line = try JSONSerialization.data(withJSONObject: changed) + Data("\n".utf8)
      XCTAssertNil(try turnEnd(of: line).capture, bad)
    }
    XCTAssertNil(ReplyCapture.Reference(file: Self.token, digest: nil))
    XCTAssertNil(ReplyCapture.Reference(file: nil, digest: digest))
  }
}

/// The pane hands a rotation reply's `Stop` line on as it reads it (`PaneSignalEvent.stopReply`): before the 10 s
/// in which that `Stop` waits for word of its turn's end, and whether or not it is ever passed on. Live (V1n,
/// Claude 2.1.296): a teammate's idle notice makes Claude run one more model turn under the same prompt id, so a
/// second `Stop` of the prompt comes 2.8 s after the first and takes its place.
final class StopReplyEventTests: XCTestCase {
  private static let nonce = "0123456789abcdef"
  private static let token = "00112233445566778899aabbccddeeff"
  private static let handoff = (["CORC-HANDOFF-BEGIN \(nonce)"]
    + Array(repeating: "Next: a line of the handoff that is long enough to matter.", count: 40)
    + ["STATUS: working", "CORC-HANDOFF-END \(nonce)"]).joined(separator: "\n")

  private var folder: TempFolder!
  private var signals: AgentPaneSignals!

  override func setUpWithError() throws {
    folder = try TempFolder()
    // The hooks name a transcript that is there and gets no `turn_duration`: a `Stop` waits its 10 s.
    try folder.write("transcript.jsonl", "{\"type\":\"summary\"}\n")
    try folder.write("signals.jsonl", "")
    signals = AgentPaneSignals(
      AgentPaneSignals.Configuration(
        agent: testAgent, generation: 1, subscription: testAccount, spoolPath: folder.path("signals.jsonl"),
        launchedAt: Clock.at(-1), launchVersion: "2.1.296", expectsStatusLine: false))
  }

  override func tearDown() {
    folder.remove()
  }

  private func hook(_ fields: [String: Any], at seconds: TimeInterval) throws {
    var stdin = fields
    stdin["session_id"] = "s1"
    stdin["transcript_path"] = folder.path("transcript.jsonl")
    let line = ClaudeHookProjection.line(
      stdin: try JSONSerialization.data(withJSONObject: stdin), event: fields["hook_event_name"] as? String ?? "",
      agent: testAgent, generation: 1, at: Clock.at(seconds), keepReply: { _ in Self.token })
    try folder.append("signals.jsonl", String(decoding: line, as: UTF8.self))
  }

  private func stop(_ reply: String, promptID: String = "req", isHookContinuation: Bool = false) -> [String: Any] {
    ["hook_event_name": "Stop", "prompt_id": promptID, "last_assistant_message": reply, "stop_hook_active": isHookContinuation,
     "background_tasks": [["id": "t1", "type": "in_process_teammate"]]]
  }

  private func drain(at seconds: TimeInterval) -> (replies: [TurnEnd], ends: [TurnEnd]) {
    let step = signals.draining(now: Clock.at(seconds))
    signals = step.signals
    var replies: [TurnEnd] = []
    var ends: [TurnEnd] = []
    for event in step.events {
      switch event {
      case .stopReply(let end, _): replies.append(end)
      case .signal(let signal):
        if case .turnEnded(let end) = signal.kind { ends.append(end) }
      default: break
      }
    }
    return (replies, ends)
  }

  private func startRequest() throws {
    try hook(["hook_event_name": "SessionStart", "source": "startup"], at: 0)
    try hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "req", "prompt": "Corc rotation \(Self.nonce): hand off"], at: 1)
  }

  /// ⟲ A `Stop` whose reply is in a kept file is handed on in the drain that reads its line, while the pane still
  /// reads the turn as running; its turn end follows 10 s later, once, and the line is not handed on twice.
  func testARotationRepliesStopLineIsHandedOnBeforeItsTurnEndIsConfirmed() throws {
    try startRequest()
    try hook(stop(Self.handoff), at: 20)

    let atTheLine = drain(at: 20.3)

    XCTAssertEqual(atTheLine.replies.map(\.capture?.file), [Self.token])
    XCTAssertEqual(atTheLine.replies.first?.promptID, "req")
    XCTAssertEqual(atTheLine.ends.count, 0, "the Stop still waits for word of its turn's end")
    XCTAssertEqual(signals.machine.state, .working)
    let afterTheWait = drain(at: 31)
    XCTAssertEqual(afterTheWait.ends.map(\.capture?.file), [Self.token])
    XCTAssertEqual(afterTheWait.replies.count, 0, "handed on once")
  }

  /// ⟲ A short rotation reply — whole on its line — is handed on too; a plain reply never is, short or long.
  func testOnlyARotationRepliesStopLineIsHandedOn() throws {
    try startRequest()
    let ready = "CORC-READY \(Self.nonce)"
    try hook(stop(ready), at: 20)
    XCTAssertEqual(drain(at: 20.3).replies.map(\.replyHead), [ready])
    XCTAssertEqual(drain(at: 31).ends.count, 1)

    try hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p2", "prompt": "fix the parser"], at: 40)
    try hook(stop("Done.", promptID: "p2"), at: 50)
    try hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p3", "prompt": "and the tests"], at: 60)
    try hook(stop(String(repeating: "Fixed at commit 0123456789abcdef. CORC-READY is a word.\n", count: 40), promptID: "p3"), at: 70)
    let plain = drain(at: 81)
    XCTAssertEqual(plain.replies.count, 0, "plain replies are not the rotation's")
    XCTAssertEqual(plain.ends.count, 2)
  }

  /// ⟲ V1n live: a second `Stop` of the same prompt, 2.8 s after the first, takes the waiting one's place — the
  /// first is never passed on as a turn end. Its reply was handed on at its line all the same, and the plain
  /// second reply is not.
  func testASecondStopOfThePromptLeavesTheFirstReplyHandedOn() throws {
    try startRequest()
    try hook(stop(Self.handoff), at: 20)
    let first = drain(at: 20.3)
    try hook(stop("peer-ok"), at: 22.83)
    let second = drain(at: 23)
    let afterTheWait = drain(at: 33)

    XCTAssertEqual(first.replies.count, 1)
    XCTAssertEqual(second.replies.count + afterTheWait.replies.count, 0)
    XCTAssertEqual(first.ends.count + second.ends.count, 0)
    XCTAssertEqual(afterTheWait.ends.map(\.replyHead), ["peer-ok"], "one turn end: the prompt's last Stop")
  }
}
