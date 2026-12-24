import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// CX5, D5, Chase's CT-259: the recorder saves only the pane's visible rows and the limit lines of Codex's log, per hit, 0600, in Corc's data folder, for 30 days, and nothing in a
/// Codex folder. It never blocks a caller, and a failed save is logged and ignored. Fixtures under /private/tmp; waits bounded.
final class CodexLimitRecorderTests: XCTestCase {
  private var folders: [URL] = []
  private static let at = Date(timeIntervalSince1970: 1_793_638_800)

  override func tearDown() {
    for folder in folders { try? FileManager.default.removeItem(at: folder) }
    folders = []
    super.tearDown()
  }

  private func temp(_ name: String) throws -> URL {
    let url = URL(fileURLWithPath: "/private/tmp/corc-cx5-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    folders.append(url)
    return url
  }

  private let shown = PaneScreen(
    rows: ["", "■ You’ve hit your usage limit. Try again at 11:01 AM.", "", "› Ask Codex to do anything", "", "  GPT-6-Luna low · /private/tmp/x", "  ? for shortcuts"],
    cursorRow: 3, cursorColumn: 2, isCursorVisible: true, isAlternateScreen: true)

  private func capture(rollout: URL? = nil, screen: PaneScreen? = nil, kind: CodexLimitCapture.Kind = .usageLimit) -> CodexLimitCapture {
    CodexLimitCapture(
      kind: kind, at: Self.at, cliVersion: "0.164.0", looks: [.init(name: "at-the-limit", at: Self.at, screen: screen ?? shown)], rolloutPath: rollout?.path)
  }

  /// Historical captures and retention use the same clock, regardless of the date the suite runs.
  private func fixedRecorder(dataFolder: URL, codexHomes: [URL]) -> CodexLimitRecorder {
    let folder = dataFolder.appendingPathComponent(CodexLimitRecorder.folderName, isDirectory: true)
    return CodexLimitRecorder(folder: folder, codexHomes: codexHomes,
      files: LiveCodexLimitFiles(folder: folder), now: { Self.at })
  }

  /// Runs the recorder's `record`, up to 10 s.
  private func recorded(_ recorder: CodexLimitRecorder, _ capture: CodexLimitCapture) -> CodexLimitRecorder.Outcome? {
    let done = expectation(description: "saved")
    let box = OutcomeBox()
    recorder.record(capture) {
      box.value = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 10)
    return box.value
  }

  private func swept(_ recorder: CodexLimitRecorder) {
    let done = expectation(description: "swept")
    recorder.sweep { done.fulfill() }
    wait(for: [done], timeout: 10)
  }

  private func files(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
  }

  private func saved(_ data: URL) throws -> String {
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let name = try XCTUnwrap(files(in: folder).first { $0.hasSuffix(".txt") })
    return try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
  }

  private let rolloutLines = [
    #"{"timestamp":"t0","type":"session_meta","payload":{"id":"thread"}}"#,
    #"{"timestamp":"t1","type":"event_msg","payload":{"type":"task_started","turn_id":"t"}}"#,
    #"{"timestamp":"t2","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"A SECRET PROMPT about my usage limit"}]}}"#,
    #"{"timestamp":"t3","type":"event_msg","payload":{"type":"user_message","message":"A SECRET PROMPT about my usage limit"}}"#,
    #"{"timestamp":"t4","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","text":"A SECRET PROMPT about my usage limit"}}}"#,
    #"{"timestamp":"t5","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"A REPLY about the limit"}]}}"#,
    #"{"timestamp":"t6","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":100.0,"window_minutes":10080,"resets_at":1793898000},"secondary":null,"rate_limit_reached_type":null}}}"#,
    #"{"timestamp":"t7","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":null,"secondary":null,"rate_limit_reached_type":null}}}"#,
    #"{"timestamp":"t8","type":"event_msg","payload":{"type":"warning","message":"Heads up, you have less than 5% of your weekly limit left. PRIVATE-WARNING-SENTINEL"}}"#,
    #"{"timestamp":"t9","type":"event_msg","payload":{"type":"warning","message":"something else"}}"#,
    #"{"timestamp":"t10","type":"event_msg","payload":{"type":"task_complete","turn_id":"a","last_agent_message":"A CLEAN REPLY"}}"#,
    #"{"timestamp":"t11","type":"event_msg","payload":{"type":"task_complete","turn_id":"b","last_agent_message":"A PARTIAL REPLY","error":{"message":"You’ve hit your usage limit. PRIVATE-ERROR-SENTINEL","codex_error_info":"usage_limit_exceeded"}}}"#,
    #"{"timestamp":"t12","type":"event_msg","payload":{"type":"rate_limit_recovery_pending","prompt":"A SECRET PROMPT","response":{"last_agent_message":"A NESTED REPLY","output":"A TOOL OUTPUT"}}}"#,
    #"{"timestamp":"t13","type":"event_msg","payload":{"type":"background_event","message":"ran ulimit -n 1024"}}"#,
    #"{"timestamp":"t14","type":"event_msg","payload":{"type":"task_complete","turn_id":"c","error":{"message":"The stream broke.","codex_error_info":"other"}}}"#,
    #"{"timestamp":"t15","type":"event_msg","payload":{"type":"unlimited_thing","message":"A SECRET WORD"}}"#,
  ]

  private func rollout() throws -> URL {
    let url = try temp("rollout").appendingPathComponent("rollout.jsonl")
    try (rolloutLines.joined(separator: "\n") + "\n").write(to: url, atomically: false, encoding: .utf8)
    return url
  }

  func testCallerSuppliedSourceTextCanOnlyEnterThroughTheRawAllowlist() throws {
    let data = try temp("opaque-source")
    let log = data.appendingPathComponent("rollout.jsonl")
    try Data().write(to: log)
    let raw = #"{"type":"event_msg","payload":{"type":"warning","message":"usage limit PRIVATE-SOURCE-SENTINEL","extra":"PRIVATE-EXTRA-SENTINEL"}}"#
    let diagnostic = try XCTUnwrap(CodexLimitDiagnostic.parsing(Data(raw.utf8)))
    XCTAssertNil(CodexLimitDiagnostic.parsing(Data(#"{"type":"event_msg","payload":{"type":"warning","extra":"usage limit PRIVATE-EXTRA-SENTINEL"}}"#.utf8)))
    let source = JSONLSourceBoundary(path: log.path, device: 1, inode: 1, endOffset: 0,
      limitLines: [diagnostic])
    let captured = CodexLimitCapture(kind: .usageLimit, at: Self.at, cliVersion: nil,
      looks: [.init(name: "at-the-limit", at: Self.at, screen: nil)],
      rolloutPath: log.path, rolloutSource: source)
    guard case .saved = recorded(fixedRecorder(dataFolder: data, codexHomes: []), captured) else {
      return XCTFail("source diagnostic was not saved")
    }
    let text = try saved(data)
    XCTAssertTrue(text.contains(#""type":"warning""#))
    XCTAssertFalse(text.contains("PRIVATE-SOURCE-SENTINEL"))
    XCTAssertFalse(text.contains("PRIVATE-EXTRA-SENTINEL"))
  }

  /// Review 3: A's typed event carries its own source boundary out of the
  /// background poll. Appending B before main-actor delivery cannot extend A's
  /// capture, and neither an in-place rewrite nor a replaced path can lend A
  /// another file's bytes.
  func testTypedFailureCarriesItsOriginatingFileAndByteBoundThroughLaterAppend() throws {
    let sourceFolder = try temp("typed-boundary")
    let log = sourceFolder.appendingPathComponent("rollout.jsonl")
    let spool = sourceFolder.appendingPathComponent("signals.jsonl")
    try Data().write(to: spool)
    let aID = "11111111-1111-4111-8111-111111111111"
    let bID = "22222222-2222-4222-8222-222222222222"
    func line(_ id: String, _ second: Int) -> String {
      #"{"timestamp":"2026-11-21T00:00:0\#(second)Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(id)","error":{"message":"usage limit PRIVATE-MESSAGE"}}}"# + "\n"
    }
    let aLine = line(aID, 1)
    let bLine = line(bID, 2)
    XCTAssertEqual(aLine.utf8.count, bLine.utf8.count, "the rewrite can reach A's original byte bound")
    let messageKinds = ["warning", "error", "stream_error", "background_event"]
    let messages = messageKinds.map { kind in
      #"{"timestamp":"2026-11-21T00:00:00Z","type":"event_msg","payload":{"type":"\#(kind)","message":"Weekly limit nearly reached PRIVATE-\#(kind)-SENTINEL","nested":{"prompt":"PRIVATE-NESTED-SENTINEL"}}}"# + "\n"
    }.joined()
    try (messages + aLine).write(to: log, atomically: false, encoding: .utf8)
    let signals = AgentPaneSignals(.init(agent: "source-boundary", generation: 1,
      subscription: .codexPersonal, spoolPath: spool.path, launchedAt: .distantPast,
      launchVersion: nil, expectsStatusLine: false)).followingCLIFile(log.path)
    let events = signals.drainingCLIFile(now: Self.at).events
    let aSignal = try XCTUnwrap(events.compactMap { event -> AgentSignal? in
      guard case .signal(let signal) = event, case .turnFailed = signal.kind else { return nil }
      return signal
    }.first)
    let source = try XCTUnwrap(aSignal.rolloutSource)
    XCTAssertEqual(source.path, log.path)
    XCTAssertEqual(source.endOffset, UInt64((messages + aLine).utf8.count))
    XCTAssertEqual(source.limitLines?.count, messageKinds.count + 1)

    let writer = try FileHandle(forWritingTo: log)
    try writer.seekToEnd()
    try writer.write(contentsOf: Data(bLine.utf8))
    try writer.close()
    XCTAssertGreaterThan(CodexLimitRecording.rolloutLength(at: log.path), source.endOffset,
      "B was appended before the service would gather A's capture")
    let capture = CodexLimitCapture(kind: .usageLimit, at: Self.at, cliVersion: nil,
      looks: [.init(name: "at-the-limit", at: Self.at, screen: nil)],
      rolloutPath: source.path, rolloutByteLimit: source.endOffset, rolloutSource: source)
    let aData = try temp("typed-boundary-a")
    guard case .saved = recorded(fixedRecorder(dataFolder: aData, codexHomes: []), capture) else {
      return XCTFail("A was not saved")
    }
    let aText = try saved(aData)
    XCTAssertTrue(aText.contains(aID), "A's failed turn metadata is present")
    for kind in messageKinds {
      XCTAssertTrue(aText.contains(#""type":"\#(kind)""#), "\(kind) selected only by its message survives reader and save")
      XCTAssertFalse(aText.contains("PRIVATE-\(kind)-SENTINEL"))
    }
    XCTAssertFalse(aText.contains(bID), "the late stat would include B")
    XCTAssertFalse(aText.contains("PRIVATE-MESSAGE"), "the frozen diagnostic keeps only typed facts")
    XCTAssertFalse(aText.contains("PRIVATE-NESTED-SENTINEL"))

    let inPlace = try FileHandle(forUpdating: log)
    try inPlace.truncate(atOffset: 0)
    try inPlace.seek(toOffset: 0)
    try inPlace.write(contentsOf: Data(bLine.utf8))
    try inPlace.close()
    XCTAssertEqual(CodexLimitRecording.rolloutLength(at: log.path), UInt64(bLine.utf8.count))
    var rewrittenInfo = stat()
    XCTAssertEqual(stat(log.path, &rewrittenInfo), 0)
    XCTAssertEqual(UInt64(rewrittenInfo.st_ino), source.inode, "truncation kept the same file identity")
    let rewrittenData = try temp("typed-boundary-rewritten")
    guard case .saved = recorded(fixedRecorder(dataFolder: rewrittenData, codexHomes: []), capture) else {
      return XCTFail("frozen diagnostic was not saved")
    }
    let rewritten = try saved(rewrittenData)
    XCTAssertTrue(rewritten.contains(aID), "the consumed typed diagnostic survives an in-place rewrite")
    XCTAssertFalse(rewritten.contains(bID), "the new record cannot replace A's diagnostic")

    try FileManager.default.moveItem(at: log, to: sourceFolder.appendingPathComponent("original.jsonl"))
    try bLine.write(to: log, atomically: false, encoding: .utf8)
    let replacedData = try temp("typed-boundary-replaced")
    guard case .saved = recorded(fixedRecorder(dataFolder: replacedData, codexHomes: []), capture) else {
      return XCTFail("the rows and an unreadable-log note should still save")
    }
    let replaced = try saved(replacedData)
    XCTAssertTrue(replaced.contains(aID), "no late path read is needed")
    XCTAssertFalse(replaced.contains(bID))
  }

  // MARK: What it keeps

  /// ⟲ D5: the visible rows as the fixtures write them, and the limit lines: nothing else of the log. No prompt, no reply.
  func testItSavesTheRowsAndTheLimitLinesOnly() throws {
    let data = try temp("data")
    let log = try rollout()
    let outcome = recorded(fixedRecorder(dataFolder: data, codexHomes: []), capture(rollout: log))
    guard case .saved = outcome else { return XCTFail("\(String(describing: outcome))") }
    let text = try saved(data)
    XCTAssertTrue(text.contains("02|■ You’ve hit your usage limit. Try again at 11:01 AM."), text)
    let widest = shown.rows.map(\.count).max() ?? 0
    XCTAssertTrue(text.contains("cursor: row=4 col=3 hidden=False size=\(widest)x7 alt=True redrawing=False"), text)
    XCTAssertTrue(text.contains("It stays on this Mac."), text)
    XCTAssertTrue(text.contains(#""used_percent":100"#), "the token count")
    XCTAssertTrue(text.contains("usage_limit_exceeded"), "the failed turn's end")
    XCTAssertTrue(text.contains(#""type":"warning""#), "a warning selected by its words keeps its kind")
    XCTAssertTrue(text.contains("rate_limit_recovery_pending"), "a kind that names one")
    for word in ["SECRET", "PRIVATE-WARNING-SENTINEL", "PRIVATE-ERROR-SENTINEL", "REPLY", "TOOL OUTPUT", "something else", "session_meta", "task_started", "ulimit", "The stream broke", "unlimited_thing", "removed by Corc"] {
      XCTAssertFalse(text.contains(word), word)
    }
    XCTAssertEqual(text.components(separatedBy: "token_count").count - 1, 1, "the count with no window stays out")
  }

  /// ⟲ The fixture parser's own form: `===== name:`, `NN|text`, `cursor:` (D4): a real hit's file goes in as a fixture.
  func testItsRowsAreInTheFixturesForm() throws {
    let text = CodexLimitRecording.text(capture(), limitLines: [])
    XCTAssertTrue(text.contains("\n===== at-the-limit: "), text)
    XCTAssertTrue(text.contains("\n04|› Ask Codex to do anything\n"), text)
  }

  /// A pane with no view, a log Corc can't read: the file says so, and the rest is saved.
  func testNoScreenAndNoLogStillSave() throws {
    let data = try temp("data")
    let noView = CodexLimitCapture(
      kind: .usageLimit, at: Self.at, cliVersion: nil, looks: [.init(name: "at-the-limit", at: Self.at, screen: nil)], rolloutPath: "/private/tmp/corc-cx5-no-such-log")
    guard case .saved = recorded(fixedRecorder(dataFolder: data, codexHomes: []), noView) else { return XCTFail("not saved") }
    let text = try saved(data)
    XCTAssertTrue(text.contains("no view in Corc"), text)
    XCTAssertTrue(text.contains("Corc couldn't read Codex's log"), text)
  }

  func testTwoAbsentViewsKeepLimitLinesAndOneLaterVisibleLookAddsEvidence() throws {
    let data = try temp("data")
    let log = try rollout()
    let recorder = fixedRecorder(dataFolder: data, codexHomes: [])
    let absent = CodexLimitCapture(kind: .usageLimit, at: Self.at, cliVersion: "0.164.0", looks: [
      .init(name: "at-the-limit", at: Self.at, screen: nil),
      .init(name: "a-moment-later", at: Self.at.addingTimeInterval(2), screen: nil),
    ], rolloutPath: log.path)
    guard case .saved(let rowless)? = recorded(recorder, absent) else { return XCTFail("lines-only save failed") }
    let first = try saved(data)
    XCTAssertTrue(first.contains(#""used_percent":100"#), first)
    XCTAssertFalse(first.contains("01|"), first)
    guard case .saved = recorded(recorder, capture(rollout: log)) else { return XCTFail("visible save failed") }
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    XCTAssertEqual(files(in: folder).filter { $0.hasSuffix(".txt") }.count, 2)
    XCTAssertTrue(files(in: folder).contains(rowless))
    XCTAssertTrue(try files(in: folder).map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
      .contains { $0.contains("02|■ You’ve hit your usage limit") })
  }

  /// ⟲ Bounded: a huge screen and a huge log make a small file, and a line longer than its bound is left out.
  func testAFileIsBounded() throws {
    let wide = String(repeating: "x", count: 50_000)
    let huge = PaneScreen(
      rows: Array(repeating: wide, count: 5_000), cursorRow: 0, cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    let text = CodexLimitRecording.text(capture(screen: huge), limitLines: [])
    let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("x") || $0.contains("|x") }
    XCTAssertEqual(rows.count, CodexLimitRecording.maxRows)
    XCTAssertLessThanOrEqual(rows.map(\.count).max() ?? 0, CodexLimitRecording.maxRowCharacters + 4)
    // Wide characters: within its rows and columns a screen can still be large. The file stops at its size.
    let emoji = PaneScreen(
      rows: Array(repeating: String(repeating: "🙂", count: 50_000), count: 5_000), cursorRow: 0, cursorColumn: 0, isCursorVisible: true, isAlternateScreen: true)
    let wideText = CodexLimitRecording.text(capture(screen: emoji), limitLines: [])
    XCTAssertLessThanOrEqual(wideText.utf8.count, CodexLimitRecording.maxFileBytes + 100)
    XCTAssertTrue(wideText.hasSuffix("# Corc cut this file at \(CodexLimitRecording.maxFileBytes) bytes.\n"))
    let line = #"{"timestamp":"t","type":"event_msg","payload":{"type":"warning","message":"limit "# + String(repeating: "y", count: 40_000) + #""}}"#
    XCTAssertEqual(CodexLimitRecording.limitLines(in: Data((line + "\n").utf8), isWhole: true), [])
    let count = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":1}}}}"#
    let many = Data(Array(repeating: count, count: 100).joined(separator: "\n").utf8)
    XCTAssertEqual(CodexLimitRecording.limitLines(in: many, isWhole: true).count, CodexLimitRecording.maxLimitLines)
  }

  /// ⟲ The newest limit lines, oldest first: past the bound the old ones go, so a real hit keeps its own failed turn's line.
  func testTheNewestLimitLinesAreKept() throws {
    func count(_ index: Int) -> String {
      #"{"timestamp":"t\#(index)","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":\#(index)}}}}"#
    }
    let failed = #"{"timestamp":"last","type":"event_msg","payload":{"type":"task_complete","error":{"message":"m","codex_error_info":"usage_limit_exceeded"}}}"#
    let lines = (0..<30).map(count) + [failed]
    let kept = CodexLimitRecording.limitLines(in: Data(lines.joined(separator: "\n").utf8), isWhole: true)
    XCTAssertEqual(kept.count, CodexLimitRecording.maxLimitLines)
    XCTAssertTrue(try XCTUnwrap(kept.last).contains("usage_limit_exceeded"), "the failed turn's own line")
    XCTAssertTrue(kept[0].contains(#""used_percent":19"#), kept[0])
  }

  /// ⟲ Only the log's end is read: a line further back than its 512 KB isn't in the file, and its bytes aren't what the recorder took.
  func testOnlyTheLogsEndIsRead() throws {
    let data = try temp("data")
    let url = try temp("rollout").appendingPathComponent("rollout.jsonl")
    let start = #"{"timestamp":"2026-11-02T17:00:51Z","type":"event_msg","payload":{"type":"warning","message":"AT THE START: your limit"}}"#
    let end = #"{"timestamp":"2026-11-02T17:00:52Z","type":"event_msg","payload":{"type":"warning","message":"AT THE END: your limit"}}"#
    let filler = #"{"type":"response_item","payload":{"type":"other","text":"\#(String(repeating: "f", count: 1_000))"}}"#
    let padding = Array(repeating: filler, count: Int(CodexLimitRecording.logTailBytes) / 1_000 + 10)
    try (([start] + padding + [end]).joined(separator: "\n") + "\n").write(to: url, atomically: false, encoding: .utf8)
    guard case .saved = recorded(fixedRecorder(dataFolder: data, codexHomes: []), capture(rollout: url)) else { return XCTFail("not saved") }
    let text = try saved(data)
    XCTAssertTrue(text.contains(#""timestamp":"2026-11-02T17:00:52Z""#), text)
    XCTAssertFalse(text.contains(#""timestamp":"2026-11-02T17:00:51Z""#), text)
    XCTAssertFalse(text.contains("AT THE END"), text)
  }

  /// A tail cut mid-line loses that line: a part of a line is no record.
  func testACutTailDropsItsFirstLine() {
    let whole = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":1}}}}"#
    let tail = Data((whole + "\n" + whole + "\n").utf8)
    XCTAssertEqual(CodexLimitRecording.limitLines(in: tail, isWhole: true).count, 2)
    XCTAssertEqual(CodexLimitRecording.limitLines(in: tail, isWhole: false).count, 1)
  }

  // MARK: Where it goes

  /// ⟲ D5: in Corc's data folder, the folder 0700 and the file 0600, and nothing left beside it. A file per hit.
  func testItsFilesLiveInTheDataFolderAtMode600() throws {
    let data = try temp("data")
    let recorder = fixedRecorder(dataFolder: data, codexHomes: [])
    _ = recorded(recorder, capture())
    _ = recorded(recorder, capture())
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let names = files(in: folder)
    XCTAssertEqual(names.count, 2, "\(names)")
    XCTAssertTrue(names.allSatisfy { $0.contains("-usage-") }, "\(names)")
    let manager = FileManager.default
    XCTAssertEqual(try manager.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
    for name in names {
      XCTAssertEqual(CodexLimitRecording.file(named: name)?.kind, .usageLimit, name)
      XCTAssertEqual(try manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.posixPermissions] as? Int, 0o600, name)
    }
  }

  /// ⟲ A13, mutant: nothing lands in a Codex folder. The log beside the saved file's rows is read and not touched: a fake CODEX_HOME lists the same after.
  func testItWritesNothingUnderACodexFolder() throws {
    let home = try temp("codex-home")
    let log = home.appendingPathComponent("rollout.jsonl")
    try rolloutLines.joined(separator: "\n").write(to: log, atomically: false, encoding: .utf8)
    let before = try FileManager.default.contentsOfDirectory(atPath: home.path).sorted()
    let bytes = try Data(contentsOf: log)
    let data = try temp("data")
    let outcome = recorded(fixedRecorder(dataFolder: data, codexHomes: [home]), capture(rollout: log))
    guard case .saved = outcome else { return XCTFail("\(String(describing: outcome))") }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).sorted(), before)
    XCTAssertEqual(try Data(contentsOf: log), bytes)
    XCTAssertFalse(try saved(data).isEmpty)
  }

  /// ⟲ A13, mutant: a data folder in a Codex folder is refused, by its real path, a link's too: nothing is written.
  func testAFolderInACodexFolderIsRefused() throws {
    let home = try temp("codex-home")
    let inside = home.appendingPathComponent("corc-data")
    let outcome = recorded(CodexLimitRecorder(dataFolder: inside, codexHomes: [home]), capture())
    XCTAssertEqual(outcome, .refused)
    XCTAssertFalse(FileManager.default.fileExists(atPath: inside.path))
    let link = try temp("links").appendingPathComponent("home-link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)
    let through = recorded(CodexLimitRecorder(dataFolder: link.appendingPathComponent("corc-data"), codexHomes: [home]), capture())
    XCTAssertEqual(through, .refused)
    XCTAssertEqual(files(in: home), [])
  }

  /// ⟲ A file's kind is in its name, and its first line says what it is about.
  func testAFailedTurnsFileSaysItsKind() throws {
    let data = try temp("data")
    guard case .saved(let name)? = recorded(fixedRecorder(dataFolder: data, codexHomes: []), capture(kind: .otherFailure)) else { return XCTFail("not saved") }
    XCTAssertEqual(CodexLimitRecording.file(named: name)?.kind, .otherFailure, name)
    XCTAssertTrue(name.contains("-other-"), name)
    XCTAssertTrue(try saved(data).hasPrefix("# Corc saved this when a Codex turn failed with an error that names a limit. It stays on this Mac."))
    XCTAssertTrue(CodexLimitRecording.text(capture(), limitLines: []).hasPrefix("# Corc saved this when a Codex session reported a usage limit. It stays on this Mac."))
  }

  /// ⟲ The save replaces nothing: a file with that name stays as it is, and the failed save leaves no temporary file.
  func testASaveReplacesNoFile() throws {
    let folder = try temp("data").appendingPathComponent(CodexLimitRecorder.folderName)
    let live = LiveCodexLimitFiles(folder: folder)
    let name = name(daysOld: 1)
    try live.save(Data("first".utf8), as: name)
    XCTAssertThrowsError(try live.save(Data("second".utf8), as: name))
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), Data("first".utf8))
    XCTAssertEqual(files(in: folder), [name])
  }

  /// ⟲ A link in the folder's place isn't followed to list it, so a sweep deletes nothing through it, however old a file there looks.
  func testASweepNeverFollowsALinkForTheFolder() throws {
    let data = try temp("data")
    let elsewhere = try temp("elsewhere")
    let old = name(daysOld: 40)
    try Data("keep".utf8).write(to: elsewhere.appendingPathComponent(old))
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere)
    XCTAssertEqual(try LiveCodexLimitFiles(folder: folder).names(), [])
    swept(recorder(folder, data: data))
    XCTAssertEqual(files(in: elsewhere), [old])
  }

  /// A link in the folder's place stops the save: its file would land elsewhere.
  func testALinkForTheFolderStopsTheSave() throws {
    let data = try temp("data")
    let elsewhere = try temp("elsewhere")
    try FileManager.default.createSymbolicLink(at: data.appendingPathComponent(CodexLimitRecorder.folderName), withDestinationURL: elsewhere)
    guard case .failed = recorded(CodexLimitRecorder(dataFolder: data, codexHomes: []), capture()) else { return XCTFail("saved through a link") }
    XCTAssertEqual(files(in: elsewhere), [])
  }

  // MARK: The sweep

  private func name(daysOld days: Double, kind: CodexLimitCapture.Kind = .usageLimit, tag: String = "1a2b3c4d") -> String {
    CodexLimitRecording.fileName(at: Self.at.addingTimeInterval(-days * 86_400), kind: kind, tag: tag)
  }

  private func recorder(_ folder: URL, data: URL) -> CodexLimitRecorder {
    CodexLimitRecorder(folder: folder, codexHomes: [], files: LiveCodexLimitFiles(folder: folder), now: { Self.at })
  }

  /// ⟲ A13, mutant: past 30 days its own files go, of every kind, and nothing else: a neighbor with another name stays, however old; a young file stays; a link or a folder with its name stays.
  func testTheSweepDeletesOnlyItsOwnOldFiles() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let own = name(daysOld: 31)
    let exact = name(daysOld: 30, tag: "aaaaaaaa")
    let young = name(daysOld: 29)
    let otherOld = name(daysOld: 31, kind: .otherFailure, tag: "dddddddd")
    let otherYoung = name(daysOld: 29, kind: .otherFailure, tag: "eeeeeeee")
    let exitOld = name(daysOld: 31, kind: .unresolvedExit, tag: "ffffffff")
    let exitYoung = name(daysOld: 29, kind: .unresolvedExit, tag: "abababab")
    let neighbors = [
      "notes.txt", "codex-limit-notes.txt", "codex-limit-20200101T000000Z-usage-1A2B3C4D.txt", "codex-limit-20200101T000000Z-usage-zzzzzzzz.txt", "codex-limit-20200101T000000Z-usage-1a2b3c4d.txt.bak",
      "a-codex-limit-20200101T000000Z-usage-1a2b3c4d.txt", "codex-limit-20200101T000000Z-1a2b3c4d.txt", "codex-limit-20200101T000000Z-weird-1a2b3c4d.txt",
    ]
    for file in [own, exact, young, otherOld, otherYoung, exitOld, exitYoung] + neighbors {
      try Data("x".utf8).write(to: folder.appendingPathComponent(file))
    }
    let old = Date(timeIntervalSince1970: 1_000_000)
    for neighbor in neighbors {
      try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.appendingPathComponent(neighbor).path)
    }
    let linkName = name(daysOld: 40, tag: "bbbbbbbb")
    let target = data.appendingPathComponent("target.txt")
    try Data("keep".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent(linkName), withDestinationURL: target)
    let folderName = name(daysOld: 40, tag: "cccccccc")
    try FileManager.default.createDirectory(at: folder.appendingPathComponent(folderName), withIntermediateDirectories: false)
    swept(recorder(folder, data: data))
    XCTAssertEqual(Set(files(in: folder)), Set([young, otherYoung, exitYoung, linkName, folderName] + neighbors))
    XCTAssertEqual(try Data(contentsOf: target), Data("keep".utf8))
  }

  /// ⟲ The next hit sweeps too.
  func testTheNextHitSweeps() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let old = name(daysOld: 31)
    try Data("x".utf8).write(to: folder.appendingPathComponent(old))
    _ = recorded(recorder(folder, data: data), capture())
    XCTAssertFalse(files(in: folder).contains(old))
    XCTAssertEqual(files(in: folder).count, 1)
  }

  /// ⟲ Bounded count: past 40 of its own files the oldest go, and a neighbor stays.
  func testTheCountIsBounded() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for index in 0..<(CodexLimitRecorder.maxFiles + 5) {
      try Data("x".utf8).write(to: folder.appendingPathComponent(name(daysOld: Double(index) / 10)))
    }
    try Data("x".utf8).write(to: folder.appendingPathComponent("notes.txt"))
    swept(recorder(folder, data: data))
    let left = files(in: folder)
    XCTAssertEqual(left.count, CodexLimitRecorder.maxFiles + 1)
    XCTAssertTrue(left.contains("notes.txt"))
    XCTAssertTrue(left.contains(name(daysOld: 0)), "the newest stays")
    XCTAssertFalse(left.contains(name(daysOld: Double(CodexLimitRecorder.maxFiles + 4) / 10)), "the oldest goes")
  }

  private func writeFiles(_ names: [String], in folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for name in names { try Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
  }

  /// `count` names of a kind, one a tenth of a day apart, the first `start` tenths of a day old, each with its own tag.
  private func names(_ count: Int, _ kind: CodexLimitCapture.Kind, from start: Int = 0) -> [String] {
    (0..<count).map { name(daysOld: Double(start + $0) / 10, kind: kind, tag: String(format: "%08x", start + $0)) }
  }

  /// ⟲ F4: past the bound a failed turn's file goes first, oldest first, however old the usage limits' are: an hourly file can't evict the real hit's.
  func testPastTheBoundAFailedTurnsFilesGoFirst() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let others = names(5, .otherFailure)
    let usage = names(CodexLimitRecorder.maxFiles - 2, .usageLimit, from: 100)
    try writeFiles(others + usage, in: folder)
    swept(recorder(folder, data: data))
    let left = Set(files(in: folder))
    XCTAssertEqual(left.count, CodexLimitRecorder.maxFiles)
    XCTAssertTrue(left.isSuperset(of: usage), "every usage limit's file stays, though all are older")
    XCTAssertEqual(left.intersection(others), Set(others.prefix(2)), "the newest of the others stay")
  }

  /// An unresolved exit is diagnostic-only evidence. It shares the 40-file cap and cannot evict a
  /// usage-limit screen, even when those screens are older.
  func testUnresolvedExitFilesObeyTheSharedCap() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let exits = names(5, .unresolvedExit)
    let usage = names(CodexLimitRecorder.maxFiles - 2, .usageLimit, from: 100)
    try writeFiles(exits + usage, in: folder)
    swept(recorder(folder, data: data))
    let left = Set(files(in: folder))
    XCTAssertEqual(left.count, CodexLimitRecorder.maxFiles)
    XCTAssertTrue(left.isSuperset(of: usage))
    XCTAssertEqual(left.intersection(exits).count, 2)
  }

  /// Even an accidental raw caller line is projected again at the recorder boundary; an exit file
  /// cannot acquire a pane row or reread a rollout after cleanup.
  func testUnresolvedExitRecorderReprojectsAndNeverReadsScreenOrRollout() throws {
    let data = try temp("data")
    let raw = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":100},"rate_limit_reached_type":"rate_limit_reached","credits":{"balance":"PRIVATE-SENTINEL"}},"message":"PRIVATE-SENTINEL"}}"#
    let capture = CodexLimitCapture(
      kind: .unresolvedExit, at: Self.at, cliVersion: "fixture",
      looks: [.init(name: "must-not-appear", at: Self.at, screen: shown)],
      rolloutPath: "/private/tmp/must-not-be-read", frozenLimitLines: [raw])
    guard case .saved = recorded(fixedRecorder(dataFolder: data, codexHomes: []), capture) else {
      return XCTFail("filtered exit was not saved")
    }
    let text = try saved(data)
    XCTAssertTrue(text.contains("lines only, not an end-screen look"))
    XCTAssertTrue(text.contains(#""rate_limit_reached_type":"rate_limit_reached""#))
    XCTAssertFalse(text.contains("PRIVATE-SENTINEL"))
    XCTAssertFalse(text.contains("must-not-appear"))
    XCTAssertFalse(text.contains("must-not-be-read"))
    XCTAssertFalse(text.contains("01|"))
  }

  /// ⟲ F4: a new failed turn's file never evicts a usage limit's, with the folder full of them: it goes itself.
  func testAFailedTurnsFileNeverEvictsAUsageLimits() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let usage = names(CodexLimitRecorder.maxFiles, .usageLimit, from: 100)
    try writeFiles(usage, in: folder)
    guard case .saved? = recorded(recorder(folder, data: data), capture(kind: .otherFailure)) else { return XCTFail("not saved") }
    XCTAssertEqual(Set(files(in: folder)), Set(usage))
  }

  /// ⟲ F4: with only usage limits' files, past the bound the oldest goes: the next real hit still gets its file.
  func testPastTheBoundTheOldestUsageLimitsFileGoes() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let usage = names(CodexLimitRecorder.maxFiles, .usageLimit, from: 100)
    try writeFiles(usage, in: folder)
    guard case .saved(let new)? = recorded(recorder(folder, data: data), capture(kind: .usageLimit)) else { return XCTFail("not saved") }
    let left = Set(files(in: folder))
    XCTAssertEqual(left.count, CodexLimitRecorder.maxFiles)
    XCTAssertTrue(left.contains(new))
    XCTAssertFalse(left.contains(try XCTUnwrap(usage.last)), "the oldest")
    XCTAssertTrue(left.contains(try XCTUnwrap(usage.first)))
  }

  /// ⟲ F4: the bound leaves a usage limit's file alone while a failed turn's stands, new or old: a new usage limit takes the room of a failed turn's.
  func testANewUsageLimitsFileTakesAFailedTurnsRoom() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let other = names(1, .otherFailure)
    let usage = names(CodexLimitRecorder.maxFiles - 1, .usageLimit, from: 100)
    try writeFiles(other + usage, in: folder)
    guard case .saved? = recorded(recorder(folder, data: data), capture(kind: .usageLimit)) else { return XCTFail("not saved") }
    let left = Set(files(in: folder))
    XCTAssertEqual(left.count, CodexLimitRecorder.maxFiles)
    XCTAssertTrue(left.isSuperset(of: usage))
    XCTAssertTrue(left.isDisjoint(with: other))
  }

  /// ⟲ I6: a running app keeps sweeping: a file that ages past its 30 days goes with no hit and no restart. Bounded by its own wait.
  func testARunningRecorderKeepsSweeping() throws {
    let data = try temp("data")
    let folder = data.appendingPathComponent(CodexLimitRecorder.folderName)
    let keeper = recorder(folder, data: data)
    keeper.sweepDaily(every: 0.05)
    swept(keeper)
    let old = name(daysOld: 31)
    try writeFiles([old], in: folder)
    let deadline = Date().addingTimeInterval(5)
    while files(in: folder).contains(old), Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    XCTAssertFalse(files(in: folder).contains(old), "no later sweep came")
  }

  /// ⟲ I6: its default is one sweep a day.
  func testARunningRecorderSweepsOnceADay() {
    XCTAssertEqual(CodexLimitRecorder.sweepInterval, 86_400)
  }

  /// ⟲ D7: no hit, no folder: a sweep in an ordinary install, or a Claude-only one, makes nothing.
  func testASweepMakesNoFolder() throws {
    let data = try temp("data")
    let recorder = CodexLimitRecorder(dataFolder: data, codexHomes: [])
    swept(recorder)
    XCTAssertEqual(files(in: data), [])
  }

  // MARK: It never blocks

  /// Files that fail or wait, as a test says.
  private final class StubFiles: CodexLimitFiles, @unchecked Sendable {
    struct Failed: Error {}
    private let lock = NSLock()
    private var isFailing: Bool
    private var saved: [String] = []
    /// Set: a save waits on it, at most 5 s, and notes if it ran out.
    let gate: DispatchSemaphore?
    private var ranOut = false

    init(isFailing: Bool = false, gate: DispatchSemaphore? = nil) {
      self.isFailing = isFailing
      self.gate = gate
    }

    var names_: [String] { lock.withLock { saved } }
    var didRunOut: Bool { lock.withLock { ranOut } }
    func stopFailing() { lock.withLock { isFailing = false } }

    func save(_ data: Data, as name: String) throws {
      if let gate, gate.wait(timeout: .now() + 5) == .timedOut { lock.withLock { ranOut = true } }
      if lock.withLock({ isFailing }) { throw Failed() }
      lock.withLock { saved.append(name) }
    }

    func names() throws -> [String] { lock.withLock { saved } }
    func remove(_ name: String) throws { lock.withLock { saved.removeAll { $0 == name } } }
  }

  /// ⟲ A13, mutant: a failed save says so and throws nothing, and the next hit saves.
  func testAFailedSaveIsIgnored() throws {
    let files = StubFiles(isFailing: true)
    let recorder = CodexLimitRecorder(folder: try temp("data"), codexHomes: [], files: files, now: { Self.at })
    guard case .failed = recorded(recorder, capture()) else { return XCTFail("not failed") }
    files.stopFailing()
    guard case .saved = recorded(recorder, capture()) else { return XCTFail("the next hit") }
    XCTAssertEqual(files.names_.count, 1)
  }

  /// ⟲ A13, mutant: `record` returns while the disk is stuck: the caller is a pane's banner on the main thread.
  func testRecordReturnsWhileASaveIsStuck() throws {
    let gate = DispatchSemaphore(value: 0)
    let files = StubFiles(gate: gate)
    let recorder = CodexLimitRecorder(folder: try temp("data"), codexHomes: [], files: files, now: { Self.at })
    let done = expectation(description: "saved")
    recorder.record(capture()) { _ in done.fulfill() }
    gate.signal()
    wait(for: [done], timeout: 10)
    XCTAssertFalse(files.didRunOut, "record held its caller until the save gave up")
    XCTAssertEqual(files.names_.count, 1)
  }

  func testFullDiskQueueRejectsVisibleAndExitCapturesAcrossRecorderLifetimes() throws {
    let disk = DispatchSemaphore(value: 0)
    let files = StubFiles(gate: disk)
    let folder = try temp("backpressure")
    let recorder = CodexLimitRecorder(folder: folder, codexHomes: [], files: files, now: { Self.at })
    let replacement = CodexLimitRecorder(folder: folder, codexHomes: [], files: files, now: { Self.at })
    let accepted = expectation(description: "every reserved capture finished")
    accepted.expectedFulfillmentCount = CodexLimitRecorder.maxFiles
    for _ in 0..<CodexLimitRecorder.maxFiles {
      recorder.record(capture()) { outcome in
        guard case .saved = outcome else {
          XCTFail("a reserved capture was lost")
          accepted.fulfill()
          return
        }
        accepted.fulfill()
      }
    }

    let overflow = expectation(description: "overflow callbacks ran before disk release")
    overflow.expectedFulfillmentCount = 2
    let visible = OutcomeBox()
    let exit = OutcomeBox()
    let terminal = CodexLimitCapture(kind: .unresolvedExit, at: Self.at, cliVersion: nil,
      looks: [], rolloutPath: nil, frozenLimitLines: [#"{"timestamp":"2026-11-21T12:00:00Z","type":"event_msg","payload":{"type":"error","codex_error_info":"usage_limit_exceeded"}}"#])
    recorder.record(capture()) { visible.value = $0; overflow.fulfill() }
    replacement.record(terminal) { exit.value = $0; overflow.fulfill() }
    let early = XCTWaiter.wait(for: [overflow], timeout: 1)
    for _ in 0..<(CodexLimitRecorder.maxFiles + 3) { disk.signal() }
    wait(for: [accepted], timeout: 10)
    XCTAssertEqual(early, .completed, "full recorders must refuse before a slow disk returns")
    for outcome in [visible.value, exit.value] {
      guard case .failed(let reason) = outcome, reason.contains("queue is full") else {
        return XCTFail("both visible and exit reports need a bounded pending slot")
      }
    }
    // A drained recorder can accept the next natural hit.
    guard case .saved = recorded(replacement, capture()) else { return XCTFail("a capture slot leaked") }
    XCTAssertFalse(files.didRunOut)
  }

  /// Names: only what `fileName` makes reads as a date.
  func testOnlyItsOwnNamesCarryADate() {
    for kind in [CodexLimitCapture.Kind.usageLimit, .otherFailure, .unresolvedExit] {
      let name = CodexLimitRecording.fileName(at: Self.at, kind: kind, tag: "1a2b3c4d")
      XCTAssertEqual(CodexLimitRecording.file(named: name)?.date, Self.at)
      XCTAssertEqual(CodexLimitRecording.file(named: name)?.kind, kind)
      XCTAssertEqual(CodexLimitRecording.file(named: ".\(name).tmp")?.kind, kind, "a save a crash cut short")
      for other in [
        name + ".bak", "x" + name, name.replacingOccurrences(of: "1a2b3c4d", with: "1A2B3C4D"), name.replacingOccurrences(of: "1a2b3c4d", with: "1a2b3c4"),
        name.replacingOccurrences(of: "-\(kind.rawValue)-", with: "-"), name.replacingOccurrences(of: "-\(kind.rawValue)-", with: "-weird-"),
        name.replacingOccurrences(of: "-\(kind.rawValue)-", with: "-\(kind.rawValue)-x-"),
      ] {
        XCTAssertNil(CodexLimitRecording.file(named: other), other)
      }
    }
    XCTAssertNil(CodexLimitRecording.file(named: ""))
    XCTAssertNil(CodexLimitRecording.file(named: "notes.txt"))
  }

  private final class OutcomeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CodexLimitRecorder.Outcome?
    var value: CodexLimitRecorder.Outcome? {
      get { lock.withLock { stored } }
      set { lock.withLock { stored = newValue } }
    }
  }
}
