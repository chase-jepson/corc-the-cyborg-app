import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// Round D, through a pane's monitor and its write's drain: the folder a cut row stands on comes from the followed rollout's own first line (D3), and the name it
/// stands on is read again at the write, waited for and bounded (D4). Screens: Codex 0.166.0's own (`codex/narrowgoal-0166-screens.txt`); fixture paths under
/// /private/tmp only; the folder value never leaves memory.
final class CodexNarrowGoalMonitorTests: XCTestCase {
  private var folders: [TempFolder] = []
  private static let threadID = "00000000-0000-4000-8000-00000000d4a1"
  private static let note = CodexLimitShapes.goalNote

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func screen(_ name: String) throws -> PaneScreen {
    let shown = try CodexScreenFixture.screen(name, in: CodexNarrowGoalTests.path)
    return shown.viewed(columns: try XCTUnwrap(Int(name.split(separator: "-").last ?? "")))
  }

  /// `shown` with `row` as its status row at its width, and the hint row's warnings ending one column short of it.
  private func framed(_ row: String, on shown: PaneScreen) -> PaneScreen {
    let width = row.count + 2
    var rows = shown.rows
    rows[rows.count - 2] = row
    let warnings = "⚠ 1 warning · f2 to view"
    rows[rows.count - 1] = "  ? for shortcuts" + String(repeating: " ", count: max(width - 1 - 17 - warnings.count, 1)) + warnings
    return shown.with(rows: rows).viewed(columns: width)
  }

  private static func indexLine(_ name: String) -> String {
    #"{"id":"\#(threadID)","thread_name":"\#(name)","updated_at":"2026-11-12T03:00:00.000000Z"}"# + "\n"
  }

  /// A Codex home with the thread's rollout in Codex's own layout, its first line naming `cwd` (or none), stamped `metaAt`, and the session index when given.
  private func codexHome(cwd: String?, metaAt: String = "2026-11-12T03:00:00.000Z", index: String?) throws -> (home: TempFolder, rollout: String) {
    let home = try TempFolder()
    folders.append(home)
    try home.write("signals.jsonl", "")
    let day = home.path("sessions/2026/11/12")
    try FileManager.default.createDirectory(atPath: day, withIntermediateDirectories: true)
    let rollout = day + "/rollout-2026-11-12T03-00-00-\(Self.threadID).jsonl"
    let cwdField = cwd.map { #","cwd":"\#($0)""# } ?? ""
    let meta = #"{"timestamp":"\#(metaAt)","type":"session_meta","payload":{"id":"\#(Self.threadID)"\#(cwdField),"cli_version":"0.166.0"}}"#
    try Data((meta + "\n").utf8).write(to: URL(fileURLWithPath: rollout))
    if let index { try home.write("session_index.jsonl", index) }
    return (home, rollout)
  }

  /// A Codex pane's monitor over `home`, launched at `launchedAt` (by default after the rollout's first line: a resumed conversation's), its reads through `files`.
  private func monitor(home: TempFolder, files: CodexThreadFiles = CodexThreadFiles(), launchedAt: Date = Date(timeIntervalSince1970: 1_794_500_000)) -> AgentPaneMonitor {
    let spool = home.path("signals.jsonl")
    let configuration = AgentPaneSignals.Configuration(
      agent: testAgent, generation: 1, subscription: .codexPersonal, spoolPath: spool, launchedAt: launchedAt, launchVersion: "0.166.0", expectsStatusLine: false)
    return AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: FakeTerminal(spoolPath: spool),
      spool: SharedSpool(path: spool, rolledPath: home.path("signals.1.jsonl"), capBytes: 8 * 1024 * 1024), holds: PaneAutomationHolds(), codexFiles: files)
  }

  /// A `/goal resume` limit continue's drain on `shown` (the one write that reads the name again, round E): what the screen reads as, by the monitor's own thread.
  private func drained(_ monitor: AgentPaneMonitor, on shown: PaneScreen) async -> CodexScreenReading? {
    let pane = MonitorInjectionPane(
      monitor: monitor, writer: FakeTerminal(spoolPath: "/private/tmp/corc-ng-unused"), support: { SignalSupport() }, arbiter: { .granted },
      limitContinue: LimitContinueClearance(due: Date(), resume: .goalResume), screen: { shown })
    return await pane.drain().context.codexScreen
  }

  // MARK: D3: the folder

  /// ⟲ The folder comes from the followed rollout's own first line, read from the file at the follow: a resumed conversation's first line is older than the pane, so
  /// the tail never reads it. A goal's row cut in its folder then reads as main on the write's drain; a first line that names no folder holds. Nothing of the
  /// folder leaves the monitor's memory.
  func testARowCutInItsFolderStandsOnTheFolderTheRolloutNames() async throws {
    for (cwd, isMain) in [(CodexNarrowGoalTests.folder, true), (nil, false), ("/private/tmp/other", false)] as [(String?, Bool)] {
      let (home, rollout) = try codexHome(cwd: cwd, index: Self.indexLine(CodexNarrowGoalTests.title))
      let monitor = monitor(home: home)
      monitor.followCLIFile(rollout)
      monitor.waitForCodexThreadReads()
      _ = monitor.poll()
      monitor.waitForCodexThreadReads()
      XCTAssertEqual(monitor.current.signals.codexThread.folder, cwd, "the first line's folder")
      let reading = await drained(monitor, on: try screen("t-goal-80"))
      XCTAssertEqual(reading == .mainConversation, isMain, "folder \(cwd ?? "none"): \(String(describing: reading))")
    }
  }

  /// ⟲ A new rollout's first line, written after the pane followed the file (empty at the follow, so the file's own read finds none), comes through the tail;
  /// following another rollout forgets the folder until its own first line.
  func testANewRolloutsFolderComesThroughTheTail() throws {
    let (home, rollout) = try codexHome(cwd: CodexNarrowGoalTests.folder, metaAt: "2026-11-12T03:00:00.000Z", index: nil)
    let first = try String(contentsOfFile: rollout, encoding: .utf8)
    try Data().write(to: URL(fileURLWithPath: rollout))
    let monitor = monitor(home: home, launchedAt: Date(timeIntervalSince1970: 1_700_000_000))
    monitor.followCLIFile(rollout)
    monitor.waitForCodexThreadReads()
    _ = monitor.poll()
    XCTAssertNil(monitor.current.signals.codexThread.folder, "no first line yet")
    try Data(first.utf8).write(to: URL(fileURLWithPath: rollout))
    _ = monitor.poll()
    XCTAssertEqual(monitor.current.signals.codexThread.folder, CodexNarrowGoalTests.folder, "the tail read it")
    XCTAssertNil(monitor.current.signals.codexThread.following("/private/tmp/corc-ng-other-rollout.jsonl").folder, "a new follow forgets it")
  }

  // MARK: D4: the name, at the write

  /// ⟲ review-narrowgoal P1c, flipped: the poll read the old name; the owner renames the thread to end in the goal's note, and the row, a PLAIN limit, draws it whole
  /// at its one width. The write's drain reads the session index again: the name it held is no longer the index's, so it counts as unread, and the row holds.
  /// Before this, the stale name's start matched the drawn text and the row read as main.
  func testAStaleNameIsReadAgainAtTheWrite() async throws {
    let (home, rollout) = try codexHome(cwd: CodexNarrowGoalTests.folder, index: Self.indexLine("Wait for the build"))
    let monitor = monitor(home: home)
    monitor.followCLIFile(rollout)
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    XCTAssertEqual(monitor.current.signals.codexThread.threadName, "Wait for the build")
    let forged = framed("  GPT-6-Luna low Fast · \(CodexNarrowGoalTests.folder) · Wait… " + Self.note, on: try screen("w-plain-120"))
    XCTAssertEqual(CodexLimitShapes.read(forged), .goalLimitShown(isBoxIdle: true), "the limit's reader is fooled")
    XCTAssertEqual(
      CodexScreenReader.read(forged, thread: monitor.current.signals.codexThread), .mainConversation, "on the stale name, before the write's read: the old gap")
    try home.append("session_index.jsonl", Self.indexLine("Wait… " + Self.note))
    let reading = await drained(monitor, on: forged)
    XCTAssertNotEqual(reading, .mainConversation, "\(String(describing: reading))")
    XCTAssertNil(monitor.current.signals.codexThread.threadName, "unread until the next poll")
  }

  /// ⟲ The name the write's read finds the same stands: a goal's row cut in its name reads as main on the drain, as before.
  func testTheSameNameStandsAtTheWrite() async throws {
    let (home, rollout) = try codexHome(cwd: CodexNarrowGoalTests.folder, index: Self.indexLine(CodexNarrowGoalTests.title))
    let monitor = monitor(home: home)
    monitor.followCLIFile(rollout)
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    let reading = await drained(monitor, on: try screen("t-goal-100"))
    XCTAssertEqual(reading, .mainConversation)
    XCTAssertEqual(monitor.current.signals.codexThread.threadName, CodexNarrowGoalTests.title)
  }

  /// ⟲ A write's read only adds holds: a name new since the poll isn't trusted at once, even a good one. The row draws the new name's start, and holds on this
  /// drain; the next poll reads the name, and the next drain stands on it.
  func testANewNameAtTheWriteWaitsForThePoll() async throws {
    let (home, rollout) = try codexHome(cwd: CodexNarrowGoalTests.folder, index: Self.indexLine("Old title"))
    let monitor = monitor(home: home)
    monitor.followCLIFile(rollout)
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    try home.append("session_index.jsonl", Self.indexLine(CodexNarrowGoalTests.title))
    let shown = try screen("t-goal-100")
    let first = await drained(monitor, on: shown)
    XCTAssertNotEqual(first, .mainConversation, "on the write's own read: \(String(describing: first))")
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    XCTAssertEqual(monitor.current.signals.codexThread.threadName, CodexNarrowGoalTests.title)
    let second = await drained(monitor, on: shown)
    XCTAssertEqual(second, .mainConversation, "after the poll")
  }

  /// ⟲ A read that runs past `nameReadSeconds` (a stuck disk) leaves the name unread: the drain doesn't wait on, and a row cut in the name holds. Bounded.
  func testASlowNameReadLeavesTheNameUnread() async throws {
    let (home, rollout) = try codexHome(cwd: CodexNarrowGoalTests.folder, index: Self.indexLine(CodexNarrowGoalTests.title))
    let slow = Flag()
    let files = CodexThreadFiles(open: { path in
      if slow.isOn, path.hasSuffix("session_index.jsonl") { Thread.sleep(forTimeInterval: 1.5) }
      return CodexThreadFiles.openOnDisk(path)
    })
    let monitor = monitor(home: home, files: files)
    monitor.followCLIFile(rollout)
    _ = monitor.poll()
    monitor.waitForCodexThreadReads()
    XCTAssertEqual(monitor.current.signals.codexThread.threadName, CodexNarrowGoalTests.title)
    slow.isOn = true
    let started = Date()
    let reading = await drained(monitor, on: try screen("t-goal-100"))
    XCTAssertLessThan(Date().timeIntervalSince(started), 1.4, "the drain waits no longer than its bound")
    XCTAssertNotEqual(reading, .mainConversation, "\(String(describing: reading))")
    XCTAssertNil(monitor.current.signals.codexThread.threadName)
    monitor.waitForCodexThreadReads()
  }

  private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
      get { lock.withLock { value } }
      set { lock.withLock { value = newValue } }
    }
  }
}
