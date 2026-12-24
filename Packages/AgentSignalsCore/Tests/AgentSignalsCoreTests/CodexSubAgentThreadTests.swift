import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// review-cx9 MUST-1: the main conversation's rollout says when the session got a second thread, and from
/// then on the screen check reads the main conversation only from its label. The records are the live
/// ones of lane-cx9's zero-spend captures (`codex/cx9-subagent-rollout.jsonl`, redacted): multi-agent V2
/// (gpt-6-luna: `collaboration.spawn_agent`, `SubAgentActivity`) and V1 (gpt-5.5: `multi_agent_v1.spawn_agent`,
/// `CollabAgentToolCall`), with the records around them that say nothing of a second thread.
final class CodexSubAgentThreadTests: XCTestCase {
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private struct Record {
    let run: String
    let marks: Bool
    let line: Data
  }

  private func records() throws -> [Record] {
    try Fixture.lines("codex/cx9-subagent-rollout.jsonl").map { raw in
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
      let line = try JSONSerialization.data(withJSONObject: try XCTUnwrap(object["line"]), options: [.sortedKeys])
      return Record(run: try XCTUnwrap(object["cx9"] as? String), marks: try XCTUnwrap(object["marks"] as? Bool), line: line)
    }
  }

  private static let sessionMeta =
    #"{"timestamp":"2026-10-10T15:25:08.000Z","type":"session_meta","payload":{"id":"00000000-0000-4000-8000-00000000c9a0","cli_version":"0.161.0"}}"#

  /// A rollout file holding the session's first line and `lines`.
  private func rollout(_ lines: [Data]) throws -> String {
    let folder = try TempFolder()
    folders.append(folder)
    try folder.write("signals.jsonl", "")
    try folder.write("rollout.jsonl", ([Self.sessionMeta] + lines.map { String(decoding: $0, as: UTF8.self) }).joined(separator: "\n") + "\n")
    return folder.path("rollout.jsonl")
  }

  private func configuration(spool: String) -> AgentPaneSignals.Configuration {
    .init(
      agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: spool, launchedAt: Clock.at(0),
      launchVersion: "0.161.0", expectsStatusLine: false)
  }

  /// ⟲ Each version's spawn call and its completed sub-agent items are `subAgentThread`; nothing else in
  /// the main rollout is — the tool search, the call's output, the messages' items.
  func testTheSpawnRecordsOfBothVersionsMarkASecondThread() throws {
    let all = try records()
    XCTAssertEqual(Set(all.filter(\.marks).map(\.run)), ["v1", "v2"])
    for record in all {
      let parsed = CodexRolloutRecordParser.parse(line: record.line).record
      XCTAssertEqual(parsed == .subAgentThread, record.marks, "\(record.run): \(String(decoding: record.line, as: UTF8.self).prefix(160))")
    }
  }

  /// ⟲ A pane that read a spawn record in the rollout's tail remembers it for its generation; one that read
  /// only the other records does not (the earlier records' scan, reported here as finding none, is apart).
  func testAPaneThatReadsASpawnRemembersIt() throws {
    let all = try records()
    for (lines, expected) in [(all.filter { $0.run == "v1" }.map(\.line), true), (all.filter { !$0.marks }.map(\.line), false)] {
      let path = try rollout(lines)
      let spool = (path as NSString).deletingLastPathComponent + "/signals.jsonl"
      let following = AgentPaneSignals(configuration(spool: spool)).followingCLIFile(path)
      XCTAssertTrue(following.hasCodexSubAgent, "until the scan reports (fail closed)")
      let scanned = following.withCodexThread(following.codexThread.withHistory(ofFollow: 1, hasSubAgent: false))
      XCTAssertEqual(scanned.draining(now: Clock.at(10)).signals.hasCodexSubAgent, expected)
    }
  }

  /// ⟲ The injector's drain reads the screen with the pane's fact: the live V1 main screen from before the
  /// spawn reads as main until the monitor read the spawn, then can't tell.
  func testTheDrainReadsTheScreenWithThePanesFact() async throws {
    let path = try rollout(try records().filter { $0.run == "v1" }.map(\.line))
    let spool = (path as NSString).deletingLastPathComponent + "/signals.jsonl"
    let terminal = FakeTerminal(spoolPath: spool)
    terminal.print("\u{1B}[?2004h› Ask Codex to do anything", at: Date().addingTimeInterval(-5))
    let monitors = AgentPaneMonitors()
    let monitor = monitors.watch(
      paneID: UUID(), configuration: configuration(spool: spool), source: terminal,
      rolledSpoolPath: (path as NSString).deletingLastPathComponent + "/signals.1.jsonl", spoolCapBytes: 8 * 1024 * 1024)
    let unlabeled = try CodexScreenFixture.screen("v1-main-one-conversation-idle")
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted }, screen: { unlabeled })
    let before = await pane.drain()
    XCTAssertEqual(before.context.codexScreen, .mainConversation)
    monitor.followCLIFile(path)
    monitor.waitForCodexThreadReads()
    let after = await pane.drain()
    XCTAssertTrue(after.signals.hasCodexSubAgent)
    XCTAssertEqual(after.context.codexScreen, .cannotTell(.labelMissing))
    withExtendedLifetime(monitors) {}
  }

  // MARK: review-cx9 MUST-A — the whole rollout, and the thread's own name

  /// A Codex home with the thread's rollout at `sessions/2026/10/10/` (Codex's own layout) and, when
  /// given, its session index.
  private func codexHome(rollout lines: [Data], index: String?) throws -> (home: TempFolder, rollout: String) {
    let home = try TempFolder()
    folders.append(home)
    try home.write("signals.jsonl", "")
    let day = home.path("sessions/2026/10/10")
    try FileManager.default.createDirectory(atPath: day, withIntermediateDirectories: true)
    let rollout = day + "/rollout-2026-10-10T12-04-29-\(Self.threadID).jsonl"
    let text = ([Self.sessionMeta] + lines.map { String(decoding: $0, as: UTF8.self) }).joined(separator: "\n") + "\n"
    try Data(text.utf8).write(to: URL(fileURLWithPath: rollout))
    if let index { try home.write("session_index.jsonl", index) }
    return (home, rollout)
  }

  private static let threadID = "00000000-0000-4000-8000-00000000c9a0"

  private static func indexLine(_ id: String, _ name: String) -> String {
    #"{"id":"\#(id)","thread_name":"\#(name)","updated_at":"2026-10-10T18:04:37.934207Z"}"# + "\n"
  }

  /// A Codex pane's monitor over `home`, launched at `launchedAt`, whose thread reads go through `files`.
  private func monitor(
    home: TempFolder, files: CodexThreadFiles = CodexThreadFiles(), launchedAt: Date = Clock.at(0)
  ) -> AgentPaneMonitor {
    let spool = home.path("signals.jsonl")
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: spool, launchedAt: launchedAt,
      launchVersion: "0.161.0", expectsStatusLine: false)
    return AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: FakeTerminal(spoolPath: spool),
      spool: SharedSpool(path: spool, rolledPath: home.path("signals.1.jsonl"), capBytes: 8 * 1024 * 1024),
      holds: PaneAutomationHolds(), codexFiles: files)
  }

  /// ⟲ (MUST-A (1)) A resumed session's spawn, written before this pane launched, is read too: the pane
  /// tails the rollout only from its launch, and scans what came before once. A rollout with none, or none
  /// there yet, has none; one it can't open, size or read to its end counts as having one (fail closed).
  func testAnEarlierSpawnInTheWholeRolloutCounts() throws {
    let all = try records()
    for (lines, expected) in [(all.filter { $0.run == "v2" }.map(\.line), true), (all.filter { !$0.marks }.map(\.line), false)] {
      let (home, rollout) = try codexHome(rollout: lines, index: nil)
      let monitor = monitor(home: home, launchedAt: Date(timeIntervalSince1970: 1_791_700_000))
      monitor.followCLIFile(rollout)
      monitor.waitForCodexThreadReads()
      XCTAssertEqual(monitor.poll().signals.hasCodexSubAgent, expected)
    }
    XCTAssertFalse(CodexThreadFiles.historyHasSubAgent(.missing))
    XCTAssertFalse(CodexThreadFiles.historyHasSubAgent(CodexThreadFiles.openOnDisk("/private/tmp/commandos-cx9-none-\(UUID().uuidString).jsonl")))
    XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(.failed))
    let folder = try TempFolder()
    folders.append(folder)
    XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(CodexThreadFiles.openOnDisk(folder.url.path)), "a folder where the file goes")
    // Larger than it scans: a sparse file one byte past the limit, never read.
    try folder.write("huge.jsonl", "")
    let huge = try FileHandle(forWritingTo: URL(fileURLWithPath: folder.path("huge.jsonl")))
    try huge.truncate(atOffset: CodexThreadFiles.maximumHistoryBytes + 1)
    try huge.close()
    XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(CodexThreadFiles.openOnDisk(folder.path("huge.jsonl"))), "too large to scan")
  }

  /// ⟲ (MUST-A (2), LOW-B) The thread's name is Codex's session index's newest line for the rollout's own
  /// thread id, trimmed as Codex shows it: another thread's lines never count — even one whose name holds this
  /// thread's id — a rename is read as the index grows, a rewritten (shorter) index is read again, and no index
  /// leaves it unknown.
  func testTheThreadNameComesFromCodexsSessionIndex() throws {
    let other = "00000000-0000-4000-8000-00000000c9ff"
    let index = Self.indexLine(other, "Someone else") + Self.indexLine(Self.threadID, "First name")
      + Self.indexLine(Self.threadID, "  Fix the login bug ") + Self.indexLine(other, "Later, about \(Self.threadID)")
    let (home, rollout) = try codexHome(rollout: [], index: index)
    let monitor = monitor(home: home)
    monitor.followCLIFile(rollout)
    let name = { () -> String? in
      _ = monitor.poll()
      monitor.waitForCodexThreadReads()
      return monitor.current.signals.codexThread.threadName
    }
    XCTAssertEqual(name(), "Fix the login bug")
    try home.append("session_index.jsonl", Self.indexLine(Self.threadID, "Renamed"))
    XCTAssertEqual(name(), "Renamed")
    try home.write("session_index.jsonl", Self.indexLine(Self.threadID, "Short"))
    XCTAssertEqual(name(), "Short")
    try home.append("session_index.jsonl", Self.indexLine(Self.threadID, "   "))
    XCTAssertNil(name(), "a name that trims to nothing")
    try FileManager.default.removeItem(atPath: home.path("session_index.jsonl"))
    XCTAssertNil(name())
  }

  /// ⟲ CX2: with Corc's file in place, a Codex pane with the tools gets a title again (with only `-c` keys it had none:
  /// CX1), so its status line ends with the name and this path decides the reading. A title Codex wrote after the launch is
  /// read at the next poll: the hold while the name is unread ends by itself. The row is measured (`r-profile-stub-recap`).
  func testATitledRowHoldsUntilThePollReadsTheName() throws {
    let screen = try CodexScreenFixture.screen("r-profile-stub-recap", in: "codex/cx1-0164-screens.txt")
    XCTAssertTrue(screen.rows.contains { $0.hasSuffix(" · Recap test") }, "the fixture's row ends with its title")
    let (home, rollout) = try codexHome(rollout: [], index: nil)
    let monitor = monitor(home: home)
    monitor.followCLIFile(rollout)
    let reading = { () -> CodexScreenReading in
      _ = monitor.poll()
      monitor.waitForCodexThreadReads()
      let thread = monitor.current.signals.codexThread
      return CodexScreenReader.read(screen, hasHadSubAgent: thread.hasSubAgent, threadName: thread.threadName)
    }
    XCTAssertEqual(reading(), .cannotTell(.labelUnclear), "the name isn't in the index yet: Codex writes hold")
    try home.write("session_index.jsonl", Self.indexLine(Self.threadID, "Recap test"))
    XCTAssertEqual(reading(), .mainConversation)
  }

  /// ⟲ The session index and the thread id come only from Codex's own rollout layout,
  /// `<CODEX_HOME>/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`.
  func testTheNameIndexComesFromCodexsRolloutLayout() {
    let id = "00000000-0000-4000-8000-00000000c9a1"
    let good = CodexThreadFiles.nameIndex(forRolloutAt: "/private/tmp/h/sessions/2026/10/10/rollout-2026-10-10T12-04-29-\(id).jsonl")
    XCTAssertEqual(good?.path, "/private/tmp/h/session_index.jsonl")
    XCTAssertEqual(good?.threadID, id)
    for bad in [
      "/private/tmp/h/archived/2026/10/10/rollout-2026-10-10T12-04-29-\(id).jsonl",
      "/private/tmp/h/sessions/2026/10/rollout-2026-10-10T12-04-29-\(id).jsonl",
      "/private/tmp/h/sessions/2026/10/10/rollout-2026-10-10T12-04-29-not-an-id.jsonl",
      "/private/tmp/h/sessions/2026/10/10/other-\(id).jsonl",
    ] {
      XCTAssertNil(CodexThreadFiles.nameIndex(forRolloutAt: bad), bad)
    }
  }

  /// ⟲ The injector's drain reads the screen with the thread's own name: the live titled one-conversation
  /// screen reads as main once the pane read Codex's session index, and holds with no index.
  func testTheDrainReadsATitledScreenWithTheThreadsName() async throws {
    let titled = try CodexScreenFixture.screen("titled-main-one-conversation")
    for (index, expected) in [
      (Self.indexLine(Self.threadID, "Fix the login bug"), CodexScreenReading.mainConversation),
      (nil, .cannotTell(.labelUnclear)),
    ] {
      let (home, rollout) = try codexHome(rollout: [], index: index)
      let terminal = FakeTerminal(spoolPath: home.path("signals.jsonl"))
      let monitors = AgentPaneMonitors()
      let monitor = monitors.watch(
        paneID: UUID(), configuration: configuration(spool: home.path("signals.jsonl")), source: terminal,
        rolledSpoolPath: home.path("signals.1.jsonl"), spoolCapBytes: 8 * 1024 * 1024)
      monitor.followCLIFile(rollout)
      monitor.waitForCodexThreadReads()
      let pane = MonitorInjectionPane(
        monitor: monitor, writer: terminal, support: { SignalSupport() }, arbiter: { .granted }, screen: { titled })
      let drained = await pane.drain()
      XCTAssertEqual(drained.context.codexScreen, expected, String(describing: index))
      withExtendedLifetime(monitors) {}
    }
  }

  /// ⟲ A read answers only for the follow that asked: one for an earlier follow — even of the same rollout,
  /// followed again — changes nothing.
  func testAReadForAnEarlierFollowChangesNothing() {
    let watch = CodexThreadWatch().following("/a").following("/b").following("/a")
    XCTAssertEqual(watch.follow, 3)
    XCTAssertTrue(watch.withHistory(ofFollow: 1, hasSubAgent: false).hasSubAgent)
    XCTAssertFalse(watch.withHistory(ofFollow: 3, hasSubAgent: false).hasSubAgent)
    XCTAssertNil(watch.withName(ofFollow: 1, "Old").threadName)
    XCTAssertEqual(watch.withName(ofFollow: 3, "New").threadName, "New")
  }

  /// ⟲ Only a regular file is opened: a FIFO where the rollout goes fails at once, instead of blocking the
  /// pane's queue until something writes to it.
  func testOnlyARegularFileIsOpened() throws {
    let folder = try TempFolder()
    folders.append(folder)
    let fifo = folder.path("rollout.jsonl")
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    let answered = DispatchSemaphore(value: 0)
    let opening = LockedBox<CodexFileOpening?>(nil)
    DispatchQueue.global().async {
      opening.value = CodexThreadFiles.openOnDisk(fifo)
      answered.signal()
    }
    let waited = answered.wait(timeout: .now() + 2)
    if waited != .success {
      // A writer arrives, so the blocked open returns.
      let writer = open(fifo, O_WRONLY | O_NONBLOCK)
      if writer >= 0 { close(writer) }
      _ = answered.wait(timeout: .now() + 5)
    }
    XCTAssertEqual(waited, .success, "opening a FIFO blocked")
    guard case .failed = opening.value else { return XCTFail("a FIFO opened as \(String(describing: opening.value))") }
  }

  // MARK: review-cx9 MUST-B — the reads stay off the monitor's lock, and the scan is linear

  /// A file whose reads wait until the test releases them: a disk that hangs.
  private final class GatedReader: CodexFileReading, @unchecked Sendable {
    let data: Data
    let started = DispatchSemaphore(value: 0)
    private let gate = DispatchGroup()

    init(_ data: Data) {
      self.data = data
      gate.enter()
    }

    func release() { gate.leave() }

    func size() throws -> UInt64 { UInt64(data.count) }

    func read(at offset: UInt64, count: Int) throws -> Data {
      started.signal()
      _ = gate.wait(timeout: .now() + 10)
      let start = Int(offset)
      return data.subdata(in: start..<min(start + count, data.count))
    }
  }

  /// ⟲ (MUST-B (a)) A key and a verdict never wait on the Codex thread's reads: while the rollout's scan
  /// hangs, and while the session index's read hangs, the keystroke tap, `current` and a poll answer at once
  /// (bounded at 2 s). Until the scan is done the pane counts as having had a sub-agent and has no name.
  func testTheThreadReadsNeverHoldTheMonitorsLock() throws {
    let (home, rollout) = try codexHome(
      rollout: try records().filter { !$0.marks }.map(\.line), index: Self.indexLine(Self.threadID, "Fix the login bug"))
    let indexPath = home.path("session_index.jsonl")
    for gated in [rollout, indexPath] {
      let reader = GatedReader(try Data(contentsOf: URL(fileURLWithPath: gated)))
      let files = CodexThreadFiles(open: { $0 == gated ? .opened(reader) : CodexThreadFiles.openOnDisk($0) })
      let monitor = monitor(home: home, files: files)
      DispatchQueue.global().async { monitor.followCLIFile(rollout) }
      XCTAssertEqual(reader.started.wait(timeout: .now() + 5), .success, "\(gated): the read began")
      let answered = DispatchSemaphore(value: 0)
      let pending = LockedBox<AgentPaneSignals?>(nil)
      DispatchQueue.global().async {
        monitor.recordUserInput(isSubmitKey: false)
        pending.value = monitor.current.signals
        _ = monitor.poll()
        answered.signal()
      }
      let waited = answered.wait(timeout: .now() + 2)
      if gated == rollout {
        XCTAssertEqual(pending.value?.hasCodexSubAgent, true, "pending scan: fail closed")
        XCTAssertNil(pending.value?.codexThread.threadName, "pending scan: no name")
      }
      reader.release()
      XCTAssertEqual(waited, .success, "\(gated): a key and a verdict waited on a hanging read")
      if waited != .success { _ = answered.wait(timeout: .now() + 10) }
      monitor.waitForCodexThreadReads()
      XCTAssertFalse(monitor.current.signals.hasCodexSubAgent, gated)
      XCTAssertEqual(monitor.current.signals.codexThread.threadName, "Fix the login bug", gated)
    }
  }

  /// A file in memory that counts the bytes it serves, and can fail its `failingRead`-th read or serve one
  /// byte short from its `shortRead`-th on. Past `maximumReads` it fails every read, so a scan that never
  /// stops still ends.
  private final class CountingReader: CodexFileReading, @unchecked Sendable {
    let data: Data
    private let failingRead: Int?
    private let shortRead: Int?
    private(set) var reads = 0
    private(set) var bytesServed = 0
    static let maximumReads = 10_000

    init(_ data: Data, failingRead: Int? = nil, shortRead: Int? = nil) {
      self.data = data
      self.failingRead = failingRead
      self.shortRead = shortRead
    }

    func size() throws -> UInt64 { UInt64(data.count) }

    func read(at offset: UInt64, count: Int) throws -> Data {
      reads += 1
      if reads == failingRead || reads > Self.maximumReads { throw CocoaError(.fileReadUnknown) }
      let start = Int(offset)
      let short = shortRead.map { reads >= $0 } == true ? 1 : 0
      let bytes = data.subdata(in: start..<max(start, min(start + count, data.count) - short))
      bytesServed += bytes.count
      return bytes
    }
  }

  private static let overlap = CodexThreadFiles.markerNeedles.map(\.count).max()! - 1

  /// A record that names a marker and is no spawn: a shell call in a namespace called `spawn_agent`.
  private static let namesAMarker = Data(
    #"{"timestamp":"2026-10-10T15:25:09.000Z","type":"response_item","payload":{"type":"function_call","namespace":"spawn_agent","name":"exec_command","arguments":"{}","call_id":"call_00000000"}}"#
      .utf8)

  /// ⟲ (MUST-B (b)) The scan is linear, by count, not by clock: a 4 MB line with no newline is searched in
  /// spans of at most one read and the overlap, each byte served once; a marker in its middle is decided (too
  /// long: a sub-agent) with at most one line cap more; and many short lines that each name a marker cost at
  /// most twice the file.
  func testTheScanIsLinearInTheFileSize() throws {
    let chunk = 64 * 1024
    let long = Data(repeating: UInt8(ascii: "x"), count: 4 * 1024 * 1024)
    var spans: [Int] = []
    let plain = CountingReader(long)
    XCTAssertFalse(CodexThreadFiles.historyHasSubAgent(.opened(plain), chunkBytes: chunk, searched: { spans.append($0) }))
    XCTAssertEqual(plain.bytesServed, long.count)
    XCTAssertLessThanOrEqual(spans.max() ?? .max, chunk + Self.overlap)
    XCTAssertLessThanOrEqual(spans.reduce(0, +), long.count + spans.count * Self.overlap)

    var marked = long
    marked.replaceSubrange((long.count / 2)..<(long.count / 2 + 13), with: Data(#""spawn_agent""#.utf8))
    let cap = 256 * 1024
    let middle = CountingReader(marked)
    XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(.opened(middle), chunkBytes: chunk, maximumLineBytes: cap))
    XCTAssertLessThanOrEqual(middle.bytesServed, long.count / 2 + chunk + cap)

    let lines = Data(Array(repeating: Self.namesAMarker + Data("\n".utf8), count: 2000).joined())
    let short = CountingReader(lines)
    XCTAssertFalse(CodexThreadFiles.historyHasSubAgent(.opened(short), chunkBytes: 4096))
    XCTAssertLessThanOrEqual(short.bytesServed, 2 * lines.count)

    // One record that names a marker a thousand times, across reads, is decoded once.
    let names = Array(repeating: #""spawn_agent""#, count: 1000).joined(separator: ",")
    let crowded = Data(
      (#"{"timestamp":"2026-10-10T15:25:09.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[],"names":["#
        + names + "]}}\n").utf8)
    let once = CountingReader(crowded)
    XCTAssertFalse(CodexThreadFiles.historyHasSubAgent(.opened(once), chunkBytes: 4096))
    XCTAssertLessThanOrEqual(once.bytesServed, 3 * crowded.count)
  }

  /// ⟲ A marker split across two reads is found, at any read size, in either version's records; records
  /// that name none are not.
  func testTheScanFindsAMarkerAcrossReads() throws {
    let all = try records()
    let text = { (lines: [Data]) in Data((lines.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n").utf8) }
    for chunk in [7, 64, 4096] {
      for run in ["v1", "v2"] {
        let file = text(all.filter { $0.run == run }.map(\.line))
        XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(.opened(CountingReader(file)), chunkBytes: chunk), "\(run) at \(chunk)")
      }
      let none = text(all.filter { !$0.marks }.map(\.line) + [Self.namesAMarker])
      XCTAssertFalse(CodexThreadFiles.historyHasSubAgent(.opened(CountingReader(none)), chunkBytes: chunk), "none at \(chunk)")
    }
  }

  /// ⟲ (review-cx9 LOW-D) The overlap covers the longest marker: a V1 record that names only
  /// `"CollabAgentToolCall"` (21 bytes) is found wherever a read boundary splits it.
  func testTheLongestMarkerIsFoundAcrossEveryReadBoundary() throws {
    let collab = try XCTUnwrap(try records().first { String(decoding: $0.line, as: UTF8.self).contains("CollabAgentToolCall") })
    let line = String(decoding: collab.line, as: UTF8.self).replacingOccurrences(of: #""tool":"spawn_agent""#, with: #""tool":"wait""#)
    XCTAssertFalse(line.contains(#""spawn_agent""#) || line.contains(#""SubAgentActivity""#), "only the longest marker")
    XCTAssertEqual(CodexRolloutRecordParser.parse(line: Data(line.utf8)).record, .subAgentThread)
    let chunk = 64
    for filler in 0..<chunk {
      let file = Data((String(repeating: "x", count: filler) + "\n" + line + "\n").utf8)
      XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(.opened(CountingReader(file)), chunkBytes: chunk), "filler \(filler)")
    }
  }

  /// ⟲ (G7c) A scan that can't read to the end counts as having a sub-agent: a read that fails part way, or
  /// comes back short (the file changed under it), in a file with no marker at all.
  func testAScanThatCannotFinishCountsAsASubAgent() throws {
    let none = Data(try records().filter { !$0.marks }.flatMap { $0.line + Data("\n".utf8) })
    for failing in [1, 2, 3] {
      XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(.opened(CountingReader(none, failingRead: failing)), chunkBytes: 512), "read \(failing)")
      let short = CountingReader(none, shortRead: failing)
      XCTAssertTrue(CodexThreadFiles.historyHasSubAgent(.opened(short), chunkBytes: 512), "short \(failing)")
      XCTAssertEqual(short.reads, failing, "short \(failing): the scan stops at the short read")
    }
    XCTAssertFalse(CodexThreadFiles.historyHasSubAgent(.opened(CountingReader(none)), chunkBytes: 512))
  }
}

/// A value shared with a closure on another thread.
private final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: Value

  init(_ value: Value) {
    stored = value
  }

  var value: Value {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }
}
