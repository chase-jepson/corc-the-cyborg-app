import XCTest
@testable import AgentSignalsCore

/// S1 #1 — `JSONLTailer` and `JSONLReverseScanner` on real files in a temp folder (no processes).
final class JSONLTailerTests: XCTestCase {
  private var folder: TempFolder!

  override func setUpWithError() throws {
    folder = try TempFolder()
  }

  override func tearDown() {
    folder.remove()
  }

  private func lines(_ poll: JSONLTailPoll) -> [String] {
    poll.events.compactMap { if case .line(let data) = $0 { String(decoding: data, as: UTF8.self) } else { nil } }
  }

  func testExitDrainStopsWhenTheFileChangesBetweenChunks() throws {
    let path = folder.path("exit.jsonl")
    try folder.write("exit.jsonl", "A\n")
    let live = JSONLTailer(path: path, start: .beginning, maxReadBytes: 2).poll()
    try folder.append("exit.jsonl", "B\nC\n")
    let first = live.tailer.poll(preservingOriginalFile: true)
    XCTAssertEqual(lines(first), ["B"])
    XCTAssertTrue(first.hasMore)
    try folder.append("exit.jsonl", "D\n")
    let changed = first.tailer.poll(preservingOriginalFile: true)
    XCTAssertTrue(changed.tailer.lastPollReadFailed)
    XCTAssertTrue(lines(changed).isEmpty)
    XCTAssertFalse(changed.hasMore)
  }

  /// ⟲ A partial last line is held until its newline comes, then read whole once.
  func testPartialLineIsHeldUntilItsNewline() throws {
    try folder.write("t.jsonl", "{\"a\":1}\n{\"b\":")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .beginning).poll()
    XCTAssertEqual(lines(first), ["{\"a\":1}"])
    try folder.append("t.jsonl", "2}\n")
    let second = first.tailer.poll()
    XCTAssertEqual(lines(second), ["{\"b\":2}"])
    XCTAssertEqual(lines(second.tailer.poll()), [])
  }

  /// A bound belongs to each whole record, including one that began in an
  /// earlier poll. A later append cannot turn A's bound into the file length.
  func testEachLineSourceEndsAtItsOwnNewlineAcrossPolls() throws {
    let path = folder.path("bound.jsonl")
    try folder.write("bound.jsonl", "A\nB")
    let first = JSONLTailer(path: path, start: .beginning).poll()
    XCTAssertEqual(first.events, [.line(Data("A".utf8))])
    let a = try XCTUnwrap(first.sources[0])
    XCTAssertEqual(a.path, path)
    XCTAssertEqual(a.endOffset, 2)
    try folder.append("bound.jsonl", "-complete\nC\n")
    let second = first.tailer.poll()
    XCTAssertEqual(second.events, [.line(Data("B-complete".utf8)), .line(Data("C".utf8))])
    XCTAssertEqual(second.sources.compactMap { $0?.endOffset }, [13, 15])
    let b = try XCTUnwrap(second.sources[0])
    XCTAssertEqual(b.device, a.device)
    XCTAssertEqual(b.inode, a.inode)
  }

  /// ⟲ Truncation → reset to the start, reported.
  func testTruncationResets() throws {
    try folder.write("t.jsonl", "{\"a\":1}\n{\"b\":2}\n")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .beginning).poll()
    try folder.write("t.jsonl", "{\"c\":3}\n")
    let second = first.tailer.poll()
    XCTAssertEqual(second.events.first, .reset(.truncated))
    XCTAssertEqual(lines(second), ["{\"c\":3}"])
  }

  /// ⟲ A replaced file (new inode, even a longer one) → reset to its start, reported.
  func testReplacedFileResets() throws {
    try folder.write("t.jsonl", "{\"a\":1}\n")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .beginning).poll()
    try folder.write("new.jsonl", "{\"x\":1}\n{\"y\":2}\n{\"z\":3}\n")
    _ = try FileManager.default.replaceItemAt(
      URL(fileURLWithPath: folder.path("t.jsonl")), withItemAt: URL(fileURLWithPath: folder.path("new.jsonl")))
    let second = first.tailer.poll()
    XCTAssertEqual(second.events.first, .reset(.replaced))
    XCTAssertEqual(lines(second), ["{\"x\":1}", "{\"y\":2}", "{\"z\":3}"])
  }

  /// ⟲ A line over the cap is skipped whole with one gap mark; the lines around it survive.
  func testOversizedLineIsSkippedWithAGap() throws {
    let huge = String(repeating: "x", count: 100)
    try folder.write("t.jsonl", "{\"a\":1}\n\(huge)")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .beginning, maxLineBytes: 64).poll()
    XCTAssertEqual(lines(first), ["{\"a\":1}"])
    try folder.append("t.jsonl", "\(huge)\n{\"b\":2}\n")
    let second = first.tailer.poll()
    XCTAssertEqual(second.events, [.gap(skippedBytes: 200), .line(Data("{\"b\":2}".utf8))])
    XCTAssertEqual(JSONLLineSplitter.defaultMaxLineBytes, 4 * 1024 * 1024)
  }

  /// ⟲ An oversized line that arrives whole in one read is skipped the same way.
  func testOversizedLineInOneReadIsSkipped() throws {
    try folder.write("t.jsonl", "{\"a\":1}\n\(String(repeating: "y", count: 100))\n{\"b\":2}\n")
    let poll = JSONLTailer(path: folder.path("t.jsonl"), start: .beginning, maxLineBytes: 64).poll()
    XCTAssertEqual(poll.events, [.line(Data("{\"a\":1}".utf8)), .gap(skippedBytes: 100), .line(Data("{\"b\":2}".utf8))])
  }

  /// ⟲ `.end` skips what the file held when first found — but starts after the last newline, so a
  /// line being written is read whole. `.beginning` reads everything.
  func testStartAtEndVersusStartAtZero() throws {
    try folder.write("t.jsonl", "{\"old\":1}\n{\"writing\":")
    let atEnd = JSONLTailer(path: folder.path("t.jsonl"), start: .end).poll()
    XCTAssertEqual(lines(atEnd), [])
    try folder.append("t.jsonl", "2}\n")
    XCTAssertEqual(lines(atEnd.tailer.poll()), ["{\"writing\":2}"])
    XCTAssertEqual(lines(JSONLTailer(path: folder.path("t.jsonl"), start: .beginning).poll()), ["{\"old\":1}", "{\"writing\":2}"])
  }

  /// ⟲ A file that does not exist yet (Claude's transcript before the first prompt, a Codex rollout
  /// before the first turn — up to 611 s in C0), or exists but is still empty, is waited for: no
  /// event, not lost. Once it has lines it is read from its start even with `.end`.
  func testFileThatAppearsLaterIsWaitedForThenReadFromItsStart() throws {
    let direct = JSONLTailer(path: folder.path("direct.jsonl"), start: .end).poll()
    try folder.write("direct.jsonl", "{\"first\":1}\n")
    XCTAssertEqual(lines(direct.tailer.poll()), ["{\"first\":1}"], "a file that appears with lines is read from its start")
    let waiting = JSONLTailer(path: folder.path("later.jsonl"), start: .end).poll()
    XCTAssertEqual(waiting.events, [])
    XCTAssertFalse(waiting.tailer.isFileLost)
    XCTAssertTrue(waiting.tailer.isWaitingForFile)
    try folder.write("later.jsonl", "")
    let empty = waiting.tailer.poll()
    XCTAssertEqual(empty.events, [])
    XCTAssertFalse(empty.tailer.isFileLost)
    try folder.append("later.jsonl", "{\"first\":1}\n")
    let found = empty.tailer.poll()
    XCTAssertEqual(lines(found), ["{\"first\":1}"])
    XCTAssertFalse(found.tailer.isWaitingForFile)
  }

  /// ⟲ The spool roll: lines a hook appended after the last poll are read from the renamed old file
  /// (its torn last line becomes a gap), then the new file is followed from its start — nothing lost.
  func testRollReadsTheOldTailThenFollowsTheNewFile() throws {
    try folder.write("signals.jsonl", "{\"a\":1}\n")
    let first = JSONLTailer(path: folder.path("signals.jsonl"), start: .beginning).poll()
    try folder.append("signals.jsonl", "{\"b\":2}\n{\"c\":")
    try FileManager.default.moveItem(atPath: folder.path("signals.jsonl"), toPath: folder.path("signals.1.jsonl"))
    try folder.write("signals.jsonl", "{\"d\":4}\n")
    let rolled = first.tailer.finishingRoll(rolledTo: folder.path("signals.1.jsonl"))
    XCTAssertEqual(rolled.events, [.line(Data("{\"b\":2}".utf8)), .gap(skippedBytes: 5)])
    XCTAssertEqual(rolled.tailer.poll().events, [.line(Data("{\"d\":4}".utf8))])
  }

  /// A rolled path that is not the file the tailer read says so and reads nothing from it.
  func testRollOfAnotherFileIsReported() throws {
    try folder.write("signals.jsonl", "{\"a\":1}\n")
    let first = JSONLTailer(path: folder.path("signals.jsonl"), start: .beginning).poll()
    try folder.write("other.jsonl", "{\"x\":1}\n")
    XCTAssertEqual(first.tailer.finishingRoll(rolledTo: folder.path("other.jsonl")).events, [.reset(.replaced)])
  }

  /// ⟲ A file the tailer had open and then lost is reported once.
  func testLostFileIsReportedOnce() throws {
    try folder.write("t.jsonl", "{\"a\":1}\n")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .beginning).poll()
    try FileManager.default.removeItem(atPath: folder.path("t.jsonl"))
    let lost = first.tailer.poll()
    XCTAssertEqual(lost.events, [.fileMissing])
    XCTAssertTrue(lost.tailer.isFileLost)
    XCTAssertEqual(lost.tailer.poll().events, [], "the loss is reported once")
  }

  func testLargeBacklogIsReadInBoundedSteps() throws {
    try folder.write("t.jsonl", (0..<100).map { "{\"n\":\($0)}\n" }.joined())
    var tailer = JSONLTailer(path: folder.path("t.jsonl"), start: .beginning, maxReadBytes: 64)
    var all: [String] = []
    for _ in 0..<200 {
      let poll = tailer.poll()
      all += lines(poll)
      tailer = poll.tailer
      if !poll.hasMore { break }
    }
    XCTAssertEqual(all.count, 100)
    XCTAssertEqual(all.last, "{\"n\":99}")
  }

  // MARK: Reverse scan (resume)

  private func usageLine(_ input: Int) -> String {
    #"{"type":"assistant","isSidechain":false,"message":{"id":"m\#(input)","content":[],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":1}}}"#
  }

  /// ⟲ Advisory 2: the last main-chain usage sample is found from the file end, across chunk
  /// boundaries, past sidechain records, API errors and a last line with no newline yet (it may
  /// still be being written, so it is not offered even when it parses).
  func testLastUsageSampleFromTheFileEnd() throws {
    let filler = (0..<300).map { #"{"type":"last-prompt","n":\#($0)}"# }
    let sidechain = #"{"type":"assistant","isSidechain":true,"message":{"id":"s","usage":{"input_tokens":999,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":1}}}"#
    let apiError = try XCTUnwrap(String(data: try Fixture.lines("claude/rate-limit-hit.synthetic.jsonl")[0], encoding: .utf8))
    let text = ([usageLine(1), usageLine(2), usageLine(3)] + filler + [sidechain, apiError]).joined(separator: "\n")
      + "\n" + usageLine(4)
    try folder.write("t.jsonl", text)
    let outcome = ClaudeTranscriptParser.lastUsage(inFileAt: folder.path("t.jsonl"), chunkBytes: 97)
    guard case .found(let record) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertEqual(record.usage?.inputTokens, 3)
  }

  /// ⟲ The scan stops at its byte cap and says so — "unknown", not "none".
  func testReverseScanStopsAtItsCap() throws {
    let filler = (0..<300).map { #"{"type":"last-prompt","n":\#($0)}"# }
    try folder.write("t.jsonl", ([usageLine(1)] + filler).joined(separator: "\n") + "\n")
    guard case .scanLimitReached = ClaudeTranscriptParser.lastUsage(inFileAt: folder.path("t.jsonl"), chunkBytes: 256, maxScanBytes: 1024)
    else { return XCTFail("expected the cap") }
    guard case .found = ClaudeTranscriptParser.lastUsage(inFileAt: folder.path("t.jsonl"), chunkBytes: 256) else {
      return XCTFail("expected a match without the cap")
    }
    guard case .unreadable = ClaudeTranscriptParser.lastUsage(inFileAt: folder.path("none.jsonl")) else {
      return XCTFail("expected unreadable")
    }
  }

  func testReverseScanWithNoMatchSaysNotFound() throws {
    try folder.write("t.jsonl", (0..<300).map { #"{"type":"last-prompt","n":\#($0)}"# }.joined(separator: "\n") + "\n")
    guard case .notFound = ClaudeTranscriptParser.lastUsage(inFileAt: folder.path("t.jsonl"), chunkBytes: 256) else {
      return XCTFail("expected no match")
    }
  }

  // MARK: Records from a time (C0b3 delta 2)

  /// A rollout line stamped `seconds` after `Clock.origin`, `timestamp` first as Codex writes it.
  private func stamped(_ seconds: TimeInterval, _ name: String) -> String {
    let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(Clock.at(seconds))
    return #"{"timestamp":"\#(stamp)","type":"\#(name)"}"#
  }

  private func names(_ poll: JSONLTailPoll) -> [String] {
    lines(poll).compactMap { line in
      ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any])?["type"] as? String
    }
  }

  /// ⟲ The lines stamped before the time are skipped when the file is first found — a partial last line
  /// is read whole once it ends — and the ones at or after it are read, then everything appended.
  func testRecordsFromATimeSkipTheEarlierLines() throws {
    try folder.write("t.jsonl", [stamped(1, "a"), stamped(2, "b"), stamped(5, "c"), stamped(6, "d")].joined(separator: "\n") + "\n")
    try folder.append("t.jsonl", String(stamped(7, "e").prefix(20)))
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .recordsFrom(Clock.at(5))).poll()
    XCTAssertEqual(names(first), ["c", "d"])
    try folder.append("t.jsonl", String(stamped(7, "e").dropFirst(20)) + "\n" + stamped(3, "f") + "\n")
    XCTAssertEqual(names(first.tailer.poll()), ["e", "f"], "after the start, every line counts")
  }

  /// ⟲ Over chunk edges, in a file whose lines are all later (read from its start) or all earlier (from
  /// its end); a line with no stamp, or with its keys in another order, is read the slow way.
  func testRecordsFromATimeOverChunksAndShapes() throws {
    let rows = (0..<200).map { stamped(Double($0), "r\($0)") }
    try folder.write("t.jsonl", rows.joined(separator: "\n") + "\n")
    let handle = try XCTUnwrap(FileHandle(forReadingAtPath: folder.path("t.jsonl")))
    defer { try? handle.close() }
    let size = try handle.seekToEnd()
    let stamp = JSONLTailer.timestamp(of:)
    let cut = JSONLReverseScanner.offsetAfterLastLine(handle, size: size, stampedBefore: Clock.at(150), stamp: stamp, chunkBytes: 97)
    XCTAssertEqual(cut, UInt64(rows.prefix(150).map { $0.utf8.count + 1 }.reduce(0, +)))
    XCTAssertEqual(JSONLReverseScanner.offsetAfterLastLine(handle, size: size, stampedBefore: Clock.at(-1), stamp: stamp, chunkBytes: 97), 0)
    XCTAssertEqual(JSONLReverseScanner.offsetAfterLastLine(handle, size: size, stampedBefore: Clock.at(999), stamp: stamp, chunkBytes: 97), size)
    XCTAssertEqual(JSONLReverseScanner.offsetAfterLastLine(handle, size: size, stampedBefore: Clock.at(1), stamp: stamp, chunkBytes: 97),
      UInt64(rows[0].utf8.count + 1), "the first line decides too")
    let sortedKeys = try JSONSerialization.data(
      withJSONObject: ["type": "x", "timestamp": "2026-10-07T22:43:30.000Z", "ordinal": 3], options: [.sortedKeys])
    XCTAssertEqual(JSONLTailer.timestamp(of: sortedKeys), Clock.at(10))
    XCTAssertNil(JSONLTailer.timestamp(of: Data(#"{"type":"x"}"#.utf8)))
    try folder.write("u.jsonl", [stamped(1, "a"), #"{"type":"unstamped"}"#, stamped(9, "b")].joined(separator: "\n") + "\n")
    XCTAssertEqual(names(JSONLTailer(path: folder.path("u.jsonl"), start: .recordsFrom(Clock.at(5))).poll()), ["unstamped", "b"])
  }

  /// ⟲ A file that is not there yet is waited for, then read by the same rule.
  func testRecordsFromATimeWaitForTheFile() throws {
    let tailer = JSONLTailer(path: folder.path("late.jsonl"), start: .recordsFrom(Clock.at(5))).poll()
    XCTAssertTrue(tailer.tailer.isWaitingForFile)
    try folder.write("late.jsonl", [stamped(4, "old"), stamped(5, "new")].joined(separator: "\n") + "\n")
    XCTAssertEqual(names(tailer.tailer.poll()), ["new"])
  }

  private func replace(_ name: String, with lines: [String]) throws {
    try folder.write("replacement.jsonl", lines.joined(separator: "\n") + "\n")
    _ = try FileManager.default.replaceItemAt(
      URL(fileURLWithPath: folder.path(name)), withItemAt: URL(fileURLWithPath: folder.path("replacement.jsonl")))
  }

  /// ⟲ (review-cx4 LOW-1) A replaced file starts over by the same rule: what it holds from before the
  /// time is skipped, as when the tailer first found the file. Before, it was read whole from its start.
  func testRecordsFromATimeStartOverOnAReplacedFile() throws {
    try folder.write("t.jsonl", stamped(1, "a") + "\n")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .recordsFrom(Clock.at(5))).poll()
    XCTAssertEqual(names(first), [])
    try replace("t.jsonl", with: [stamped(1, "a"), stamped(6, "new")])
    let second = first.tailer.poll()
    XCTAssertEqual(second.events.first, .reset(.replaced))
    XCTAssertEqual(names(second), ["new"])
    XCTAssertGreaterThan(second.tailer.readStart ?? 0, 0)
  }

  /// ⟲ (review-cx4 LOW-1) The same on a file that got shorter than what was read.
  func testRecordsFromATimeStartOverOnATruncatedFile() throws {
    try folder.write("t.jsonl", [stamped(1, "a"), stamped(6, "b"), stamped(7, "c")].joined(separator: "\n") + "\n")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .recordsFrom(Clock.at(5))).poll()
    XCTAssertEqual(names(first), ["b", "c"])
    try folder.write("t.jsonl", [stamped(2, "old"), stamped(8, "d")].joined(separator: "\n") + "\n")
    let second = first.tailer.poll()
    XCTAssertEqual(second.events.first, .reset(.truncated))
    XCTAssertEqual(names(second), ["d"])
  }

  /// ⟲ (review-cx4 LOW-2) A read that fails, or comes up short because the file changed, gives no start —
  /// never the size it was given, which can fall inside a line still being written, nor the file's
  /// start. The tailer looks again at its next poll.
  func testRecordsFromATimeHaveNoStartWhileAReadFails() throws {
    let text = stamped(1, "a") + "\n" + String(stamped(9, "b").prefix(20))
    try folder.write("t.jsonl", text)
    let size = UInt64(text.utf8.count)
    let stamp = JSONLTailer.timestamp(of:)
    let writeOnly = try XCTUnwrap(FileHandle(forWritingAtPath: folder.path("t.jsonl")))
    defer { try? writeOnly.close() }
    XCTAssertNil(JSONLReverseScanner.offsetAfterLastLine(writeOnly, size: size, stampedBefore: Clock.at(5), stamp: stamp))
    let reading = try XCTUnwrap(FileHandle(forReadingAtPath: folder.path("t.jsonl")))
    defer { try? reading.close() }
    XCTAssertNil(JSONLReverseScanner.offsetAfterLastLine(reading, size: size + 64, stampedBefore: Clock.at(5), stamp: stamp))
    XCTAssertEqual(
      JSONLReverseScanner.offsetAfterLastLine(reading, size: size, stampedBefore: Clock.at(5), stamp: stamp),
      UInt64(stamped(1, "a").utf8.count + 1))
  }

  /// A replaced rollout ending in a very long unfinished line must not make the timestamp search
  /// scan backward without a byte limit to find some earlier newline.
  func testRecordsFromATimeStopsAtItsBoundWhenLastLineHasNoNewline() throws {
    let old = stamped(1, "old") + "\n"
    try folder.write("t.jsonl", old + String(repeating: "x", count: 4_096))
    let handle = try XCTUnwrap(FileHandle(forReadingAtPath: folder.path("t.jsonl")))
    defer { try? handle.close() }
    let size = try handle.seekToEnd()
    XCTAssertNil(JSONLReverseScanner.offsetAfterLastLine(
      handle, size: size, stampedBefore: Clock.at(5), stamp: JSONLTailer.timestamp(of:),
      chunkBytes: 64, maxScanBytes: 256))
  }

  /// ⟲ (review-cx4 S1) A tailer resumed after a pause reads on from where it stopped, whatever the new
  /// time: nothing twice, nothing the file got meanwhile missed. If the path names another file by then,
  /// that one starts over from the new time.
  func testAResumedTailerReadsOnFromWhereItStopped() throws {
    try folder.write("t.jsonl", [stamped(1, "a"), stamped(6, "b")].joined(separator: "\n") + "\n")
    let first = JSONLTailer(path: folder.path("t.jsonl"), start: .recordsFrom(Clock.at(5))).poll()
    XCTAssertEqual(names(first), ["b"])
    try folder.append("t.jsonl", [stamped(7, "c"), stamped(20, "d")].joined(separator: "\n") + "\n")
    XCTAssertEqual(names(first.tailer.resuming(start: .recordsFrom(Clock.at(10))).poll()), ["c", "d"])
    try replace("t.jsonl", with: [stamped(8, "old"), stamped(21, "e")])
    let replaced = first.tailer.resuming(start: .recordsFrom(Clock.at(10))).poll()
    XCTAssertEqual(replaced.events.first, .reset(.replaced))
    XCTAssertEqual(names(replaced), ["e"])
  }

  /// (review-cx4) `offsetAfterLastLine` against a line-by-line reading of seeded random files: blank,
  /// unstamped, out-of-order-key and garbage lines, CRLF ends, a partial last line, chunks from 1 byte.
  func testRecordsFromATimeMatchALineByLineReading() throws {
    var random = SeededRandom(seed: 0xC0B5)
    var mismatches: [String] = []
    for round in 0..<400 {
      var text = ""
      var seconds = 0.0
      let count = Int.random(in: 0...14, using: &random)
      for _ in 0..<count {
        seconds += Double(Int.random(in: 0...3, using: &random)) * 0.5
        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(Clock.at(seconds))
        let pad = String(repeating: "x", count: Int.random(in: 0...90, using: &random))
        let end = Bool.random(using: &random) ? "\r\n" : "\n"
        switch Int.random(in: 0...9, using: &random) {
        case 0: text += end
        case 1: text += #"{"type":"x","pad":"\#(pad)"}"# + end
        case 2: text += #"{"type":"x", "timestamp":"\#(stamp)","pad":"\#(pad)"}"# + end
        case 3: text += "garbage \(pad)" + end
        default: text += #"{"timestamp":"\#(stamp)","type":"x","pad":"\#(pad)"}"# + end
        }
      }
      if Bool.random(using: &random) { text += #"{"timestamp":"2026-10-07T22:43:30.000Z","partial":tr"# }
      let bytes = Array(text.utf8)
      try folder.write("f.jsonl", text)
      let handle = try XCTUnwrap(FileHandle(forReadingAtPath: folder.path("f.jsonl")))
      defer { try? handle.close() }
      let time = Clock.at(Double(Int.random(in: -1...((count + 1) * 3), using: &random)) * 0.5)
      let chunk = Int.random(in: 1...40, using: &random)
      let found = JSONLReverseScanner.offsetAfterLastLine(
        handle, size: UInt64(bytes.count), stampedBefore: time, stamp: JSONLTailer.timestamp(of:), chunkBytes: chunk)
      let expected = Self.offsetAfterLastLine(bytes, stampedBefore: time)
      if found != expected { mismatches.append("round \(round), chunk \(chunk): \(String(describing: found)) ≠ \(expected)") }
    }
    XCTAssertEqual(mismatches, [])
  }

  /// After the last newline-ended line stamped before `time`, reading the lines in order.
  private static func offsetAfterLastLine(_ bytes: [UInt8], stampedBefore time: Date) -> UInt64 {
    var answer: UInt64 = 0
    var start = 0
    for (index, byte) in bytes.enumerated() where byte == UInt8(ascii: "\n") {
      var line = Data(bytes[start..<index])
      if line.last == UInt8(ascii: "\r") { line.removeLast() }
      if !line.isEmpty, let date = JSONLTailer.timestamp(of: line), date < time { answer = UInt64(index + 1) }
      start = index + 1
    }
    return answer
  }
}

/// SplitMix64: the same random files on every run.
private struct SeededRandom: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
