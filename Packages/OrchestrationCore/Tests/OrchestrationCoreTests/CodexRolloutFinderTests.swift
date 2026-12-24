import AgentSignalsCore
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// review-pol2 LOW-3: Codex 0.161.0 switches threads — and rollout files — inside one process (`/new`,
/// `/clear`, `/resume`, `/fork`), keeps the old thread's file open for writing a minute or more after,
/// and writes sub-agents' files from the same process. A pane that found its rollout once went blind.
/// `CodexRolloutFinder` keeps looking: real `AgentPaneMonitor`s and rollout files in a temp folder, a
/// fake process-tree listing and a fake clock.
final class CodexRolloutFinderTests: XCTestCase {
  private var folder: URL!
  private let launch = Date(timeIntervalSince1970: 1_791_600_000)
  private let listing = FakeListing()
  private let clock = FakeClock()
  private let created = FakeCreation()
  private var homes: [String] = []

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("rollout-finder-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent("signals.jsonl"))
    clock.now = launch
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
    for home in homes { try? FileManager.default.removeItem(atPath: home) }
  }

  /// `unloadDelay`: the `thread_unload_delay_secs` every pane's CLI runs with (Codex's default unless a test
  /// says).
  private func finder(
    unloadDelay: @escaping @Sendable (Subscription, pid_t) -> UInt64? = { _, _ in CodexThreadUnloadDelay.defaultSeconds },
    openRollouts: (@Sendable (pid_t) -> [String])? = nil
  ) -> CodexRolloutFinder {
    CodexRolloutFinder(
      openRollouts: openRollouts ?? { [listing] _ in listing.open() }, sessionMeta: CodexConversationLocator.sessionMeta(atPath:),
      creationDate: { [created] in created.date(of: $0) }, clock: { [clock] in clock.now }, unloadDelaySeconds: unloadDelay)
  }

  private func monitor(
    provider: Provider = .codex, workspace: Workspace = .personal, source: any PaneOutputSource = NoOutput()
  ) -> AgentPaneMonitor {
    let subscription = Subscription(provider: provider, workspace: workspace)
    let configuration = AgentPaneSignals.Configuration(
      agent: "agent-finder", generation: 1, subscription: subscription,
      spoolPath: folder.appendingPathComponent("signals.jsonl").path, launchedAt: launch, launchVersion: "0.161.0",
      expectsStatusLine: false)
    return AgentPaneMonitor(
      paneID: UUID(), configuration: configuration, source: source,
      spool: SharedSpool(
        path: configuration.spoolPath, rolledPath: folder.appendingPathComponent("signals.1.jsonl").path, capBytes: 1 << 20),
      holds: PaneAutomationHolds())
  }

  /// A rollout file: its `session_meta` (stamped at `born`), then `records`.
  @discardableResult
  private func rollout(
    _ name: String, born: TimeInterval, threadSource: String = "user", forkedFrom: String? = nil, records: [Data] = []
  ) throws -> String {
    let path = folder.appendingPathComponent("rollout-\(name).jsonl").path
    var payload: [String: Any] = [
      "id": "thread-\(name)", "timestamp": stamp(born), "cwd": "/private/tmp/finder",
      "source": "cli", "thread_source": threadSource, "cli_version": "0.161.0",
    ]
    if let forkedFrom { payload["forked_from_id"] = forkedFrom }
    let meta = try line(born, "session_meta", payload)
    try Data(([meta] + records).map { String(decoding: $0, as: UTF8.self) + "\n" }.joined().utf8).write(to: URL(fileURLWithPath: path))
    created.set(launch.addingTimeInterval(born), for: path)
    return path
  }

  private func append(_ path: String, _ records: [Data]) throws {
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(records.map { String(decoding: $0, as: UTF8.self) + "\n" }.joined().utf8))
  }

  private func stamp(_ seconds: TimeInterval) -> String {
    Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(launch.addingTimeInterval(seconds))
  }

  private func line(_ seconds: TimeInterval, _ type: String, _ payload: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["timestamp": stamp(seconds), "type": type, "payload": payload])
  }

  private func started(_ seconds: TimeInterval, _ turn: String) throws -> Data {
    try line(seconds, "event_msg", ["type": "task_started", "turn_id": turn])
  }

  private func ended(_ seconds: TimeInterval, _ turn: String) throws -> Data {
    try line(seconds, "event_msg", ["type": "task_complete", "turn_id": turn, "last_agent_message": "done"])
  }

  private func prompt(_ seconds: TimeInterval, _ text: String) throws -> Data {
    try line(seconds, "response_item", [
      "type": "message", "role": "user", "content": [["type": "input_text", "text": text]],
      "internal_chat_message_metadata_passthrough": ["content_item_kinds": ["user.text"]],
    ])
  }

  /// `finder` looks at `pane` at `seconds` after the launch.
  private func look(
    _ finder: CodexRolloutFinder, _ pane: AgentPaneMonitor, at seconds: TimeInterval, pid: pid_t = 4242,
    isCurrent: @escaping @Sendable () -> Bool = { true }
  ) {
    clock.now = launch.addingTimeInterval(seconds)
    finder.look(pane, childPID: pid, isCurrent: isCurrent)
  }

  private func promptTimes(_ events: [PaneSignalEvent]) -> [Date] {
    events.compactMap { if case .prompt(let prompt) = $0 { prompt.at } else { nil } }
  }

  /// The rotation's fold of `pane`'s drains, as the App keeps it.
  private final class Fold {
    private(set) var fold = RotationPaneFold(provider: .codex)

    func drain(_ pane: AgentPaneMonitor) -> [PaneSignalEvent] {
      let (signals, events) = pane.poll()
      fold = fold.applying(events, lastPromptInputAt: signals.machine.lastPromptInputAt).fold
      return events
    }
  }

  // MARK: Finding and switching

  /// The pane's child was reaped before its next look. Its retained pid now names a different CLI,
  /// which has one valid rollout open. The old file's final record still belongs to this monitor.
  func testReusedPIDAfterConfirmedExitKeepsTheOldRolloutAndDrainsItsFinalRecord() throws {
    let exit = FinderExitSource()
    let pane = monitor(source: exit)
    let old = try rollout("old-exit", born: 1, records: [try started(1.1, "old-turn")])
    let replacement = try rollout("replacement-exit", born: 5)
    let finder = finder()
    listing.paths = [old]
    look(finder, pane, at: 2)
    _ = pane.poll()
    exit.end(at: launch.addingTimeInterval(5))
    try append(old, [try ended(5.1, "old-turn")])
    listing.paths = [replacement]
    let calls = listing.calls
    look(finder, pane, at: 6)
    XCTAssertEqual(listing.calls, calls, "an ended child must not be looked up by its old pid")
    XCTAssertEqual(pane.cliFilePath, old)
    let events = pane.poll().events
    XCTAssertTrue(events.contains { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } },
      "the old rollout's pending task_complete must still drain")
    XCTAssertFalse(events.contains(.codexThreadSwitched))
  }

  func testReusedPIDKeepsTheOldUnresolvedTurnDiagnosticAtConfirmedExit() throws {
    let exit = FinderExitSource()
    let pane = monitor(source: exit)
    let turn = "11111111-2222-4333-8444-555555555555"
    let old = try rollout("old-diagnostic", born: 1, records: [
      try started(1.1, turn),
      try line(1.2, "event_msg", ["type": "token_count", "info": NSNull(), "rate_limits": [
        "primary": ["used_percent": 100, "window_minutes": 10080,
                    "resets_at": Int(launch.addingTimeInterval(600).timeIntervalSince1970)],
        "rate_limit_reached_type": "rate_limit_reached",
      ]]),
    ])
    let replacement = try rollout("replacement-diagnostic", born: 5)
    let finder = finder()
    listing.paths = [old]
    look(finder, pane, at: 2)
    _ = pane.poll()
    exit.end(at: launch.addingTimeInterval(5))
    listing.paths = [replacement]
    look(finder, pane, at: 6)
    let exits = pane.poll().events.compactMap { event -> CodexProcessExit? in
      if case .processExited(let evidence) = event { return evidence }
      return nil
    }
    XCTAssertEqual(exits.count, 1)
    XCTAssertEqual(exits.first?.turnID, turn)
    XCTAssertFalse(exits.first?.limitLines.isEmpty ?? true)
    XCTAssertEqual(pane.cliFilePath, old)
  }

  /// The child exits while the process table provider is gathering candidates. Its returned
  /// rollout is valid, but belongs to the replacement process at the same pid.
  func testExitDuringCandidateCollectionCannotPromoteReplacementOrSeenOpenHistory() throws {
    let exit = FinderExitSource()
    let pane = monitor(source: exit)
    let old = try rollout("old-race", born: 1, records: [try started(1.1, "old-turn")])
    let replacement = try rollout("replacement-race", born: 5)
    listing.paths = [old]
    let finder = finder(openRollouts: { [listing, exit, launch] _ in
      if listing.calls > 0 { exit.end(at: launch.addingTimeInterval(6)) }
      return listing.open()
    })
    look(finder, pane, at: 2)
    _ = pane.poll()
    listing.paths = [replacement]
    look(finder, pane, at: 6)
    XCTAssertEqual(pane.cliFilePath, old)
    XCTAssertEqual(finder.seenOpen(pane: pane.paneID, since: launch.addingTimeInterval(2)), .known([old]),
      "the replacement's open file must not enter the old process's history")
    try append(old, [try ended(6.1, "old-turn")])
    let events = pane.poll().events
    XCTAssertTrue(events.contains { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } })
    XCTAssertFalse(events.contains(.codexThreadSwitched))
  }

  /// The kernel start time is unavailable or different before a reap notification reaches the
  /// monitor. No source exit bit is needed to reject a reused pid.
  func testLaunchIdentityLossBeforeAndDuringLookupFailsClosed() throws {
    let identity = FinderIdentity()
    let pane = monitor()
    let old = try rollout("identity-old", born: 1)
    let replacement = try rollout("identity-replacement", born: 5)
    let finder = finder(openRollouts: { [listing, identity] _ in
      let paths = listing.open()
      if paths.contains(replacement) { identity.matches = false }
      return paths
    })
    listing.paths = [old]
    look(finder, pane, at: 2, isCurrent: { identity.matches })
    XCTAssertEqual(pane.cliFilePath, old, "an ordinary live lookup still attaches")
    listing.paths = [replacement]
    look(finder, pane, at: 6, isCurrent: { identity.matches })
    XCTAssertEqual(pane.cliFilePath, old, "identity changed during candidate collection")
    XCTAssertEqual(finder.seenOpen(pane: pane.paneID, since: launch.addingTimeInterval(2)), .known([old]))
    let calls = listing.calls
    look(finder, pane, at: 10, isCurrent: { identity.matches })
    XCTAssertEqual(listing.calls, calls, "an unavailable identity cannot begin a new lookup")
  }

  /// The child can exit after candidates were validated and history was committed, before the
  /// monitor follows a new path. The final identity check preserves its existing file.
  func testIdentityLossBeforeAttachmentKeepsExistingRollout() throws {
    let identity = FinderIdentity()
    let pane = monitor()
    let old = try rollout("attach-old", born: 1)
    let replacement = try rollout("attach-replacement", born: 5)
    let finder = finder()
    listing.paths = [old]
    look(finder, pane, at: 2, isCurrent: { identity.matches })
    listing.paths = [replacement]
    identity.loseOnCheck = 3
    look(finder, pane, at: 6, isCurrent: { identity.check() })
    XCTAssertEqual(pane.cliFilePath, old)
  }

  /// A confirmed end drains the old file. If another process replaces that path, its complete
  /// turn is not reinterpreted as this pane's final turn.
  func testConfirmedExitDoesNotReadReplacementAtTheSamePath() throws {
    let exit = FinderExitSource()
    let pane = monitor(source: exit)
    let old = try rollout("same-path", born: 1, records: [try started(1.1, "old-turn")])
    let finder = finder()
    listing.paths = [old]
    look(finder, pane, at: 2)
    _ = pane.poll()
    exit.end(at: launch.addingTimeInterval(5))
    let replacement = try rollout("other-inode", born: 5, records: [try started(5.1, "new-turn"), try ended(5.2, "new-turn")])
    try Data(contentsOf: URL(fileURLWithPath: replacement)).write(to: URL(fileURLWithPath: old), options: .atomic)
    let events = pane.poll().events
    XCTAssertFalse(events.contains { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } },
      "a replacement file's task_complete cannot settle the ended child's turn")
  }

  /// ⟲ The rollout appears at the first turn: it is followed at the next look, read whole.
  func testTheFirstRolloutIsFoundAtTheNextLook() throws {
    let finder = finder()
    let pane = monitor()
    look(finder, pane, at: 0.5)
    XCTAssertNil(pane.cliFilePath)
    let x = try rollout("x", born: 30, records: [try started(30.1, "x1"), try prompt(30.2, "first")])
    listing.paths = [x]
    look(finder, pane, at: 31)
    XCTAssertEqual(pane.cliFilePath, x)
    XCTAssertEqual(promptTimes(pane.poll().events), [launch.addingTimeInterval(30.2)])
  }

  /// ⟲ `/new` (or `/clear`, `/fork`): the old thread's file stays open, the new thread's appears, created
  /// after it — the pane follows the new one at once, and a later prompt there is read. Before, it kept
  /// the old file for good: deaf.
  func testANewThreadIsFollowedWhileTheOldFileStaysOpen() throws {
    let finder = finder()
    let pane = monitor()
    let x = try rollout("x", born: 1, records: [try started(1.1, "x1"), try prompt(1.2, "first"), try ended(3, "x1")])
    listing.paths = [x]
    look(finder, pane, at: 2)
    _ = pane.poll()
    let y = try rollout("y", born: 40, records: [try started(40.1, "y1"), try prompt(40.2, "second")])
    listing.paths = [x, y]
    look(finder, pane, at: 41)
    XCTAssertEqual(pane.cliFilePath, y)
    let (signals, events) = pane.poll()
    XCTAssertEqual(promptTimes(events), [launch.addingTimeInterval(40.2)])
    XCTAssertEqual(signals.machine.state, .working)
  }

  /// ⟲ `/resume` of an older thread: its file is older than the followed one, so the pane waits — then,
  /// once the old thread's file closes, follows the resumed one from the look before it opened: its
  /// history is skipped — a brief write by this process while it was not open too (Codex appends
  /// metadata to unloaded threads' files) — and what this process wrote since is read.
  func testAResumedOlderThreadIsFollowedOnceTheOldFileCloses() throws {
    let finder = finder()
    let pane = monitor()
    let z = try rollout("z", born: -7200, records: [try started(-7100, "z0"), try prompt(-7099, "z history")])
    let x = try rollout("x", born: 1, records: [try started(1.1, "x1"), try ended(3, "x1")])
    listing.paths = [x]
    look(finder, pane, at: 2)
    try append(z, [try prompt(8, "z brief write")])
    look(finder, pane, at: 10)
    try append(z, [
      try line(12, "event_msg", ["type": "thread_settings_applied"]), try started(12.5, "z1"), try prompt(13, "back to z"),
    ])
    listing.paths = [x, z]
    look(finder, pane, at: 14)
    XCTAssertEqual(pane.cliFilePath, x, "an older file beside the followed one waits")
    try append(z, [try ended(20, "z1"), try started(30, "z2"), try prompt(30.1, "and again")])
    listing.paths = [z]
    look(finder, pane, at: 80)
    XCTAssertEqual(pane.cliFilePath, z)
    XCTAssertEqual(
      promptTimes(pane.poll().events), [launch.addingTimeInterval(13), launch.addingTimeInterval(30.1)],
      "read from the look at 10 s, the last that saw it closed")
  }

  /// ⟲ (review-cx4 S1) `/new` to Y and a turn there, then `/resume` of X within its unload minute — Codex
  /// re-attaches X's still-open file — and the pane back on X once Y's file closes: only what X got since
  /// is read. Before, X was read again from the launch: its old prompts came again, and the rotation
  /// counted its old turns twice (its turn budget). Since CX8's review (F3) each switch starts the fold over: what it counted is the
  /// thread it follows now, and X's old turns are never read into it again.
  func testABackToARolloutThatNeverClosedReadsOnlyWhatItGotSince() throws {
    let finder = finder()
    let pane = monitor()
    let fold = Fold()
    let x = try rollout("x", born: 1, records: [
      try started(1.1, "x1"), try prompt(1.2, "first"), try ended(3, "x1"),
      try started(5, "x2"), try prompt(5.1, "second"), try ended(7, "x2"),
    ])
    listing.paths = [x]
    look(finder, pane, at: 8)
    XCTAssertEqual(promptTimes(fold.drain(pane)).count, 2)
    let y = try rollout("y", born: 40, records: [try started(40.1, "y1"), try prompt(40.2, "in y"), try ended(42, "y1")])
    listing.paths = [x, y]
    look(finder, pane, at: 44)
    XCTAssertEqual(pane.cliFilePath, y)
    _ = fold.drain(pane)
    try append(x, [
      try line(50, "event_msg", ["type": "thread_settings_applied"]), try started(51, "x3"), try prompt(51.1, "back in x"),
    ])
    look(finder, pane, at: 52)
    XCTAssertEqual(pane.cliFilePath, y, "an older file beside the followed one waits")
    _ = fold.drain(pane)
    XCTAssertEqual(fold.fold.turns, 1, "Y's own")
    listing.paths = [x]
    look(finder, pane, at: 112)
    XCTAssertEqual(pane.cliFilePath, x)
    let back = fold.drain(pane)
    XCTAssertEqual(promptTimes(back).count, 1)
    XCTAssertEqual(promptTimes(back).first?.timeIntervalSince(launch) ?? 0, 51.1, accuracy: 0.001)
    XCTAssertEqual(fold.fold.turns, 0, "no old turn of X read again: x3 still runs")
  }

  /// ⟲ (review-cx4 S2 and delta) `/fork` of an older (legacy) thread this process resumed: Codex copies
  /// the parent's whole stored history into the fork's file, every line re-stamped at the fork — the
  /// parent's `session_meta`, its old turns, and the settings line this process's resume wrote, which
  /// keeps the parent's `thread_id` — then writes the fork's own settings line. The pane switches to the
  /// newer file, but reads only what follows the fork's own settings line: the fork's version stands, no
  /// old prompt or turn end is read, and a live prompt after it is.
  func testALegacyForksCopiedHistoryIsNotReadAsLiveActivity() throws {
    let finder = finder()
    let pane = monitor()
    let x = try rollout("x", born: 1, records: [try started(1.1, "x1"), try prompt(1.2, "hi"), try ended(2, "x1")])
    listing.paths = [x]
    look(finder, pane, at: 3)
    _ = pane.poll()
    let parentMeta = try line(30.001, "session_meta", [
      "id": "thread-old", "timestamp": "2026-09-01T10:00:00.000Z", "cwd": "/private/tmp/finder", "source": "cli",
      "thread_source": "user", "cli_version": "0.157.1",
    ])
    let fork = try rollout("fork", born: 30, forkedFrom: "thread-old", records: [
      parentMeta, try started(30.001, "o0"), try prompt(30.001, "older prompt"), try ended(30.001, "o0"),
      try line(30.002, "event_msg", ["type": "thread_settings_applied", "thread_id": "thread-old"]),
      try started(30.002, "o1"), try prompt(30.002, "since the resume"), try ended(30.002, "o1"),
      try line(30.003, "event_msg", ["type": "thread_settings_applied", "thread_id": "thread-fork"]),
      try started(33, "f1"), try prompt(33.1, "live"),
    ])
    listing.paths = [x, fork]
    look(finder, pane, at: 34)
    XCTAssertEqual(pane.cliFilePath, fork)
    let (signals, events) = pane.poll()
    XCTAssertEqual(signals.reportedVersion, "0.161.0")
    XCTAssertEqual(promptTimes(events).map { ($0.timeIntervalSince(launch) * 1000).rounded() / 1000 }, [33.1])
    XCTAssertFalse(events.contains { if case .signal(let signal) = $0, case .turnEnded = signal.kind { true } else { false } })
  }

  /// ⟲ (review-cx4 LOW-3) Two quick `/new`s between looks: two top-level files newer than the followed
  /// one — the pane follows the one created last. Before, it kept the old file.
  func testTwoNewThreadsBetweenLooksFollowTheNewest() throws {
    let finder = finder()
    let pane = monitor()
    let x = try rollout("x", born: 1)
    listing.paths = [x]
    look(finder, pane, at: 2)
    let a = try rollout("a", born: 10)
    let b = try rollout("b", born: 11)
    listing.paths = [x, a, b]
    look(finder, pane, at: 12)
    XCTAssertEqual(pane.cliFilePath, b)
  }

  /// ⟲ (review-cx4 LOW-3) The followed file closed while two others are open: the one created after it is
  /// followed. With none created after it, the pane waits.
  func testTheFollowedFileClosedBesideTwoOthersFollowsTheOneCreatedAfterIt() throws {
    let finder = finder()
    let pane = monitor()
    let older = try rollout("older", born: -600)
    let x = try rollout("x", born: 1)
    listing.paths = [x]
    look(finder, pane, at: 2)
    let newer = try rollout("newer", born: 20)
    listing.paths = [older, newer]
    look(finder, pane, at: 22)
    XCTAssertEqual(pane.cliFilePath, newer)
    let other = monitor()
    listing.paths = [x]
    look(finder, other, at: 2)
    listing.paths = [older, try rollout("older2", born: -300)]
    look(finder, other, at: 22)
    XCTAssertEqual(other.cliFilePath, x, "none created after it: no guess")
  }

  /// ⟲ A sub-agent's rollout, written by the same process and created later, never takes the follow —
  /// beside the followed file or alone.
  func testASubAgentsRolloutNeverStealsTheFollow() throws {
    let finder = finder()
    let pane = monitor()
    let x = try rollout("x", born: 1, records: [try started(1.1, "x1")])
    listing.paths = [x]
    look(finder, pane, at: 2)
    let sub = try rollout("sub", born: 5, threadSource: "subagent", records: [try started(5.1, "s1")])
    listing.paths = [x, sub]
    look(finder, pane, at: 6)
    XCTAssertEqual(pane.cliFilePath, x)
    listing.paths = [sub]
    look(finder, pane, at: 10)
    XCTAssertEqual(pane.cliFilePath, x)
  }

  /// ⟲ Two top-level rollouts with nothing followed yet: no guess.
  func testTwoRolloutsWithNothingFollowedAreNoGuess() throws {
    let finder = finder()
    let pane = monitor()
    listing.paths = [try rollout("a", born: 1), try rollout("b", born: 2)]
    look(finder, pane, at: 3)
    XCTAssertNil(pane.cliFilePath)
  }

  // MARK: The cadence

  /// ⟲ Every 2 s until a rollout is followed, then every 4 s; never a Claude pane; a forgotten pane is
  /// looked at again at once.
  func testTheLooksAreBounded() throws {
    let finder = finder()
    let pane = monitor()
    for seconds in stride(from: 0.0, through: 3.75, by: 0.25) { look(finder, pane, at: seconds) }
    XCTAssertEqual(listing.calls, 2, "at 0 and 2 s")
    listing.paths = [try rollout("x", born: 1)]
    look(finder, pane, at: 4)
    XCTAssertEqual(pane.cliFilePath, listing.paths.first)
    for seconds in stride(from: 4.25, through: 11.75, by: 0.25) { look(finder, pane, at: seconds) }
    XCTAssertEqual(listing.calls, 4, "then at 8 s only")
    finder.look(monitor(provider: .claude), childPID: 4242, isCurrent: { true })
    XCTAssertEqual(listing.calls, 4)
    finder.keep([])
    look(finder, pane, at: 9)
    XCTAssertEqual(listing.calls, 5, "a forgotten pane is looked at though its last look was 1 s ago")
  }

  // MARK: The choice

  private func open(_ path: String, threadSource: String? = "user", source: String? = "cli", born: TimeInterval?) -> CodexRolloutFinder.OpenRollout {
    CodexRolloutFinder.OpenRollout(
      path: path,
      meta: CodexSessionMeta(id: path, cwd: "/private/tmp/finder", startedAt: launch, source: source, threadSource: threadSource),
      createdAt: born.map { launch.addingTimeInterval($0) })
  }

  /// The rules on their own: the only top-level one; else the one created last of those created after
  /// the followed one; else the followed one.
  func testTheChoice() {
    XCTAssertEqual(CodexRolloutFinder.choice(followed: nil, open: [open("x", born: 1)]), "x")
    XCTAssertNil(CodexRolloutFinder.choice(followed: nil, open: [open("x", born: 1), open("y", born: 2)]))
    XCTAssertNil(CodexRolloutFinder.choice(followed: nil, open: [open("e", source: "exec", born: 1)]))
    XCTAssertEqual(CodexRolloutFinder.choice(followed: "x", open: [open("x", born: 1), open("y", born: 2)]), "y")
    XCTAssertEqual(CodexRolloutFinder.choice(followed: "y", open: [open("x", born: 1), open("y", born: 2)]), "y")
    XCTAssertEqual(
      CodexRolloutFinder.choice(followed: "x", open: [open("x", born: 1), open("y", born: 2), open("z", born: 3)]), "z",
      "two newer: the newest")
    XCTAssertEqual(
      CodexRolloutFinder.choice(followed: "x", open: [open("x", born: 1), open("y", born: 3), open("z", born: 3)]), "x",
      "two newest at the same moment: no guess")
    XCTAssertEqual(
      CodexRolloutFinder.choice(followed: "x", open: [open("y", born: 2), open("z", born: 3)], followedCreatedAt: launch.addingTimeInterval(2.5)),
      "z", "the followed file closed: the one created after it")
    XCTAssertEqual(
      CodexRolloutFinder.choice(followed: "x", open: [open("y", born: 2), open("z", born: 3)]), "x",
      "closed, its creation unknown: no guess")
    XCTAssertEqual(CodexRolloutFinder.choice(followed: "x", open: [open("x", born: nil), open("y", born: 2)]), "x")
    XCTAssertEqual(CodexRolloutFinder.choice(followed: "x", open: []), "x")
    XCTAssertEqual(
      CodexRolloutFinder.choice(followed: "x", open: [open("x", born: 1), open("s", threadSource: "subagent", born: 2)]), "x")
    XCTAssertEqual(CodexRolloutFinder.choice(followed: "x", open: [open("y", born: 0.5)]), "y", "the only one, older too")
    let unread = CodexRolloutFinder.OpenRollout(path: "u", meta: nil, createdAt: launch.addingTimeInterval(9))
    XCTAssertEqual(CodexRolloutFinder.choice(followed: "x", open: [open("x", born: 1), unread]), "x")
  }
  // MARK: review-cx6 — every rollout seen open since an attempt

  /// `finder` looks at `pane`, its CLI `pid`, every 4 s from `from` through `through`, with `paths` open.
  private func looks(
    _ finder: CodexRolloutFinder, _ pane: AgentPaneMonitor, _ paths: [String], from: Double, through: Double,
    pid: pid_t = 4242
  ) {
    listing.paths = paths
    for seconds in stride(from: from, through: through, by: CodexRolloutFinder.switchInterval) {
      look(finder, pane, at: seconds, pid: pid)
    }
  }

  /// The rollouts seen open since `seconds` after the launch; nil when the finder can't say.
  private func seen(_ finder: CodexRolloutFinder, _ pane: AgentPaneMonitor, since seconds: TimeInterval) -> [String]? {
    if case .known(let paths) = seenOpen(finder, pane, since: seconds) { return paths }
    return nil
  }

  private func seenOpen(
    _ finder: CodexRolloutFinder, _ pane: AgentPaneMonitor, since seconds: TimeInterval
  ) -> CodexRolloutFinder.SeenOpen {
    finder.seenOpen(pane: pane.paneID, since: launch.addingTimeInterval(seconds))
  }

  /// ⟲ The search before Retry types again reads every rollout the pane's CLI held open since the attempt,
  /// closed ones included: the attempt may be in a thread Codex closed since (review-cx6). A rollout last
  /// seen open more than three missed looks before the attempt is not among them.
  func testTheRolloutsSeenOpenSinceATimeIncludeClosedOnes() {
    let finder = finder()
    let pane = monitor()
    looks(finder, pane, ["/r/a", "/r/sub"], from: 1, through: 61)
    looks(finder, pane, ["/r/c"], from: 65, through: 125)
    XCTAssertEqual(seen(finder, pane, since: 50), ["/r/a", "/r/c", "/r/sub"])
    XCTAssertEqual(seen(finder, pane, since: 70), ["/r/a", "/r/c", "/r/sub"], "last seen open at 61: within 12 s before")
    XCTAssertEqual(seen(finder, pane, since: 100), ["/r/c"])
    finder.keep([])
    XCTAssertNil(seen(finder, pane, since: 100), "a pane gone takes its record")
  }

  /// ⟲ It answers only for a time it watched without a break: not before its first look, not across a gap
  /// of more than three looks, not with no look lately — a rollout opened and closed in such a gap was
  /// never seen.
  func testTheRolloutsSeenOpenAreUnknownWithoutAnUnbrokenWatch() {
    let finder = finder()
    let pane = monitor()
    XCTAssertEqual(seenOpen(finder, pane, since: 5), .unwatched, "never looked at")
    looks(finder, pane, ["/r/a"], from: 10, through: 18)
    XCTAssertEqual(seenOpen(finder, pane, since: 5), .unwatched, "before the first look")
    XCTAssertEqual(seen(finder, pane, since: 12), ["/r/a"])
    look(finder, pane, at: 40)
    XCTAssertNil(seen(finder, pane, since: 12), "across a 22 s gap")
    XCTAssertEqual(seen(finder, pane, since: 41), ["/r/a"])
    clock.now = launch.addingTimeInterval(60)
    XCTAssertNil(seen(finder, pane, since: 41), "no look for 20 s")
  }

  /// ⟲ Bounded per pane: past `seenLimit` rollouts the oldest go, and with them any answer they were part of.
  func testTheRolloutsSeenOpenAreBounded() {
    let finder = finder()
    let pane = monitor()
    for index in 0...CodexRolloutFinder.seenLimit {
      listing.paths = ["/r/\(index)"]
      look(finder, pane, at: 1 + 4 * Double(index))
    }
    XCTAssertNil(seen(finder, pane, since: 2), "the first one went")
    let recent = seen(finder, pane, since: 1 + 4 * Double(CodexRolloutFinder.seenLimit))
    XCTAssertEqual(recent?.count, 4, "the last look's rollout and the three before it")
  }

  // MARK: review-cx4 (cx6 delta) — Codex's thread unload delay

  /// ⟲ A rollout is seen only if it stays open longer than a look gap: Codex closes an idle thread's file
  /// `thread_unload_delay_secs` after (60 s by default, at once for 0). An account whose config sets
  /// `maximumLookGap` or less, or that can't be read, leaves the record unknown, and says why.
  func testAShortOrUnknownUnloadDelayLeavesTheRecordUnknown() {
    let gap = UInt64(CodexRolloutFinder.maximumLookGap)
    let cases: [(UInt64?, Bool)] = [(nil, false), (0, false), (gap - 1, false), (gap, false), (gap + 1, true), (60, true)]
    for (delay, answers) in cases {
      let finder = finder(unloadDelay: { _, _ in delay })
      let pane = monitor()
      looks(finder, pane, ["/r/a"], from: 1, through: 61)
      let label = "thread_unload_delay_secs \(String(describing: delay))"
      XCTAssertEqual(seenOpen(finder, pane, since: 30), answers ? .known(["/r/a"]) : .mayCloseUnseen, label)
    }
  }

  /// ⟲ Codex reads the delay when its process starts: once a look found it short for the pane's CLI, that
  /// CLI counts as short to its end, though the config says more since. A Relaunch's new CLI starts over,
  /// and the record answers again for a time after the short one's last look plus a gap.
  func testAShortDelayCountsUntilItsProcessEnds() {
    let delay = DelayBox(0)
    let finder = finder(unloadDelay: { _, _ in delay.seconds })
    let pane = monitor()
    looks(finder, pane, ["/r/a"], from: 1, through: 21)
    delay.seconds = 60
    looks(finder, pane, ["/r/a"], from: 25, through: 61)
    XCTAssertEqual(seenOpen(finder, pane, since: 50), .mayCloseUnseen, "the same CLI: still short")
    looks(finder, pane, ["/r/b"], from: 65, through: 101, pid: 4343)
    XCTAssertEqual(seen(finder, pane, since: 80), ["/r/b"], "a new CLI, read at 60 s")
    XCTAssertNil(seen(finder, pane, since: 70), "the short CLI may have run then")
    delay.seconds = 5
    look(finder, pane, at: 105, pid: 4343)
    XCTAssertNil(seen(finder, pane, since: 80), "a config read short counts at once")
  }

  /// ⟲ The App's finder reads each account's own `config.toml`, the system's and the system's legacy managed
  /// one (fixture files; review-cx7 OOS-1): a short delay in any of them, or no CODEX_HOME for the pane's
  /// account, is unknown; none set is Codex's 60 s.
  func testTheAccountsOwnConfigSetsTheDelay() throws {
    let short = try codexHome("thread_unload_delay_secs = 5\n")
    let plain = try codexHome(nil)
    let none = plain + "/no-such-config.toml"
    let shortSystem = try codexHome("thread_unload_delay_secs = 0\n") + "/config.toml"
    let shortManaged = try codexHome("thread_unload_delay_secs = 2\n") + "/config.toml"
    let project = try codexHome(nil)
    let bad = Data([0xFF, 0xFE])
    let badHome = try codexHome(nil)
    try bad.write(to: URL(fileURLWithPath: badHome + "/config.toml"))
    let badSystem = try codexHome(nil) + "/config.toml"
    try bad.write(to: URL(fileURLWithPath: badSystem))
    let badManaged = try codexHome(nil) + "/config.toml"
    try bad.write(to: URL(fileURLWithPath: badManaged))
    let cases: [([Workspace: String], String, String, Bool)] = [
      ([.personal: short], none, none, false), ([.personal: plain], none, none, true), ([.work: plain], none, none, false),
      ([.personal: plain], shortSystem, none, false), ([.personal: plain], none, shortManaged, false),
      // A config it can't read is unknown, not Codex's 60 s (the guard on every reading having a value).
      ([.personal: badHome], none, none, false), ([.personal: plain], badSystem, none, false),
      ([.personal: plain], none, badManaged, false),
    ]
    for (homes, system, managed, answers) in cases {
      let read = CodexRolloutFinder.unloadDelaySeconds(
        codexHomes: homes, systemConfig: system, managedConfig: managed, workingFolder: { _ in project })
      let finder = finder(unloadDelay: read)
      let pane = monitor()
      looks(finder, pane, ["/r/a"], from: 1, through: 61)
      XCTAssertEqual(seen(finder, pane, since: 30) != nil, answers, "\(homes), system \(system), managed \(managed)")
    }
  }

  /// ⟲ lane-cx7: the `.codex/config.toml` layers of the folder the pane's CLI runs in count too — that CLI's
  /// own folder, by its pid. A CLI whose folder can't be read is unknown.
  func testTheProjectLayersOfTheCLIsFolderSetTheDelay() throws {
    let home = try codexHome(nil)
    let none = home + "/no-such-config.toml"
    let plain = try codexHome(nil)
    let short = try codexHome(nil)
    try layer(short, "thread_unload_delay_secs = 3\n")
    let folders: [pid_t: String] = [4242: short, 4343: plain]
    let read = CodexRolloutFinder.unloadDelaySeconds(
      codexHomes: [.personal: home], systemConfig: none, managedConfig: none, workingFolder: { folders[$0] })
    for (pid, answers) in [(pid_t(4242), false), (4343, true), (4444, false)] {
      let finder = finder(unloadDelay: read)
      let pane = monitor()
      looks(finder, pane, ["/r/a"], from: 1, through: 61, pid: pid)
      XCTAssertEqual(seen(finder, pane, since: 30) != nil, answers, "CLI \(pid) in \(folders[pid] ?? "no folder")")
    }
  }

  /// ⟲ review-cx7 OOS-1: Codex finds the project root with the markers its managed layer names too, so a
  /// managed config that names `project_root_markers` sends the walk to "/": a short layer above the
  /// repository's top counts then.
  func testAManagedConfigThatNamesRootMarkersReadsEveryFolderUp() throws {
    let home = try codexHome(nil)
    let none = home + "/no-such-config.toml"
    let top = try XCTUnwrap(CodexProjectTrust.realPath(try codexHome(nil)))
    try layer(top, "thread_unload_delay_secs = 3\n")
    try FileManager.default.createDirectory(atPath: top + "/repo/.git", withIntermediateDirectories: true)
    try Data("ref: refs/heads/main\n".utf8).write(to: URL(fileURLWithPath: top + "/repo/.git/HEAD"))
    let markers = try codexHome("project_root_markers = [\".hg\"]\n") + "/config.toml"
    for (managed, answers) in [(none, true), (markers, false)] {
      let read = CodexRolloutFinder.unloadDelaySeconds(
        codexHomes: [.personal: home], systemConfig: none, managedConfig: managed, workingFolder: { _ in top + "/repo" })
      let finder = finder(unloadDelay: read)
      let pane = monitor()
      looks(finder, pane, ["/r/a"], from: 1, through: 61)
      XCTAssertEqual(seen(finder, pane, since: 30) != nil, answers, "managed \(managed)")
    }
  }

  /// ⟲ lane-cx8: MDM can force a whole config (`config_toml_base64` of `com.openai.codex`) this reader can't
  /// see, so a forced one makes the delay unknown; not forced, the files decide as before.
  func testAForcedManagedPreferenceMakesTheDelayUnknown() throws {
    let home = try codexHome(nil)
    let none = home + "/no-such-config.toml"
    let project = try codexHome(nil)
    for (isForced, answers) in [(true, false), (false, true)] {
      let read = CodexRolloutFinder.unloadDelaySeconds(
        codexHomes: [.personal: home], systemConfig: none, managedConfig: none, isForcedConfig: { isForced },
        workingFolder: { _ in project })
      let finder = finder(unloadDelay: read)
      let pane = monitor()
      looks(finder, pane, ["/r/a"], from: 1, through: 61)
      XCTAssertEqual(seen(finder, pane, since: 30) != nil, answers, "forced \(isForced)")
    }
  }

  /// ⟲ lane-cx7: the folder a real process runs in, from the kernel; none for no process.
  func testTheWorkingFolderOfARealProcessIsRead() throws {
    let place = try XCTUnwrap(CodexProjectTrust.realPath(try codexHome(nil)))
    let sleeper = try sleeping(in: place)
    defer { stop(sleeper) }
    XCTAssertEqual(ProcessOpenFiles.workingFolder(pid: sleeper.processIdentifier), place)
    XCTAssertNil(ProcessOpenFiles.workingFolder(pid: -1), "no such process")
  }

  /// ⟲ review-cx7 LOW-1: the kernel keeps the path of a working folder removed since. A folder made again
  /// at that path is another folder, so the answer is none, not the new folder's path.
  func testARemovedAndRemadeWorkingFolderIsNone() throws {
    let place = try XCTUnwrap(CodexProjectTrust.realPath(try codexHome(nil))) + "/cwd"
    try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: false)
    let sleeper = try sleeping(in: place)
    defer { stop(sleeper) }
    XCTAssertEqual(ProcessOpenFiles.workingFolder(pid: sleeper.processIdentifier), place, "before")
    try FileManager.default.removeItem(atPath: place)
    XCTAssertNil(ProcessOpenFiles.workingFolder(pid: sleeper.processIdentifier), "removed")
    try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: false)
    XCTAssertNil(ProcessOpenFiles.workingFolder(pid: sleeper.processIdentifier), "made again at its path")
  }

  /// A `/bin/sleep 30` running in `folder`; `stop` ends it.
  private func sleeping(in folder: String) throws -> Process {
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
    sleeper.arguments = ["30"]
    sleeper.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
    try sleeper.run()
    return sleeper
  }

  private func stop(_ sleeper: Process) {
    sleeper.terminate()
    sleeper.waitUntilExit()
  }

  /// `<folder>/.codex/config.toml` holding `text`.
  private func layer(_ folder: String, _ text: String) throws {
    try FileManager.default.createDirectory(atPath: folder + "/.codex", withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: folder + "/.codex/config.toml"))
  }

  /// A CODEX_HOME under /private/tmp, with `config` as its `config.toml` when given.
  private func codexHome(_ config: String?) throws -> String {
    let home = "/private/tmp/rollout-finder-home-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: false)
    homes.append(home)
    if let config { try Data(config.utf8).write(to: URL(fileURLWithPath: home + "/config.toml")) }
    return home
  }
}

/// The delay a test's config says now.
private final class DelayBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: UInt64?

  init(_ seconds: UInt64?) { value = seconds }

  var seconds: UInt64? {
    get { lock.withLock { value } }
    set { lock.withLock { value = newValue } }
  }
}

private struct NoOutput: PaneOutputSource {
  func output(after cursor: UInt64?) -> PaneOutput { PaneOutput(frames: [], missedFrames: false) }
  var exitedAt: Date? { nil }
}

private final class FinderExitSource: PaneOutputSource, @unchecked Sendable {
  private let lock = NSLock()
  private var endedAt: Date?

  func end(at date: Date) { lock.withLock { endedAt = date } }
  func output(after cursor: UInt64?) -> PaneOutput { PaneOutput(frames: [], missedFrames: false) }
  var exitedAt: Date? { lock.withLock { endedAt } }
  var confirmedExitAt: Date? { exitedAt }
}

private final class FinderIdentity: @unchecked Sendable {
  private let lock = NSLock()
  private var current = true
  private var checks = 0
  private var loseAt: Int?

  var matches: Bool {
    get { lock.withLock { current } }
    set { lock.withLock { current = newValue } }
  }

  var loseOnCheck: Int? {
    get { lock.withLock { loseAt } }
    set { lock.withLock { loseAt = newValue; checks = 0 } }
  }

  func check() -> Bool {
    lock.withLock {
      checks += 1
      if checks == loseAt { current = false }
      return current
    }
  }
}


private final class FakeListing: @unchecked Sendable {
  private let lock = NSLock()
  private var current: [String] = []
  private var count = 0

  var paths: [String] {
    get { lock.withLock { current } }
    set { lock.withLock { current = newValue } }
  }

  var calls: Int { lock.withLock { count } }

  func open() -> [String] {
    lock.withLock {
      count += 1
      return current
    }
  }
}

/// Each file's creation time, as the test says it.
private final class FakeCreation: @unchecked Sendable {
  private let lock = NSLock()
  private var dates: [String: Date] = [:]

  func set(_ date: Date, for path: String) { lock.withLock { dates[path] = date } }
  func date(of path: String) -> Date? { lock.withLock { dates[path] } }
}

private final class FakeClock: @unchecked Sendable {
  private let lock = NSLock()
  private var time = Date(timeIntervalSince1970: 0)

  var now: Date {
    get { lock.withLock { time } }
    set { lock.withLock { time = newValue } }
  }
}
