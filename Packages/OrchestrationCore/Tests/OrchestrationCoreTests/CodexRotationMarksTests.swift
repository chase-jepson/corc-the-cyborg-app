@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// CX8, round 3, on the stand-in's records (`codex/cx8-0164-rollout-turns.jsonl`, the real TUI with big token counts, zero model turns): when a Codex session
/// rotates. Real parser, `AgentPaneSignals`, `RotationPaneFold`, verdict, `RotationObservationMaker` and `RotationTriggerPolicy`, record by record.
final class CodexRotationMarksTests: XCTestCase {
  private let agent = AgentRef(agentID: AgentID(), generation: .first)
  private var folder: URL!

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-cx8-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  private static var fixture: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("AgentSignalsCore/Tests/AgentSignalsCoreTests/Fixtures/codex/cx8-0164-rollout-turns.jsonl")
  }

  private func records(_ session: String) throws -> [Data] {
    let all = try Data(contentsOf: Self.fixture).split(separator: 0x0A).map { Data($0) }
    return try all.filter { (try JSONSerialization.jsonObject(with: $0) as? [String: Any])?["session"] as? String == session }
  }

  private static func text(_ raw: Data) -> String { String(decoding: raw, as: UTF8.self) }
  private func stamp(_ raw: Data) throws -> Date {
    let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return try XCTUnwrap(formatter.date(from: try XCTUnwrap(fields["timestamp"] as? String)))
  }

  private struct Read {
    let signals: AgentPaneSignals
    let fold: RotationPaneFold
    let now: Date
  }

  /// The pane after `lines`, as the App reads it `after` seconds past the last one.
  private func read(_ lines: [Data], after: TimeInterval = 5) throws -> Read {
    let name = UUID().uuidString
    let rollout = folder.appendingPathComponent("\(name).jsonl")
    try lines.map { $0 + Data([0x0A]) }.reduce(Data(), +).write(to: rollout)
    let spool = folder.appendingPathComponent("\(name)-signals.jsonl")
    try Data().write(to: spool)
    let now = try stamp(try XCTUnwrap(lines.last)).addingTimeInterval(after)
    let drained = AgentPaneSignals(
      .init(
        agent: "agent-cx8", generation: 1, subscription: .codexPersonal, spoolPath: spool.path, launchedAt: .distantPast,
        launchVersion: "0.164.0", expectsStatusLine: false)
    ).followingCLIFile(rollout.path).feedingOutput(Data("\u{1B}[?2004h".utf8), at: now.addingTimeInterval(-60)).draining(now: now)
    let fold = RotationPaneFold(provider: .codex).applying(drained.events, lastPromptInputAt: nil).fold
    // The App's own read of the rollout's earlier records: none here.
    let thread = drained.signals.codexThread
    let signals = drained.signals.withCodexThread(thread.withHistory(ofFollow: thread.follow, hasSubAgent: false))
    return Read(signals: signals, fold: fold, now: now)
  }

  private func observation(_ read: Read, notice: TimeInterval = 0) -> RotationObservation {
    let context = VerdictContext(
      writeGate: read.signals.writeGate(SignalSupport(isCodexWriteEnabled: true)), terminal: read.signals.terminal,
      codexScreen: .mainConversation)
    let holds = read.signals.machine.injectionVerdict(for: .handoffRequest, now: read.now, context: context).holds
    let pane = RotationPaneReading(
      agent: agent, provider: .codex, state: read.signals.machine.state, holds: holds, reading: read.signals.reading(now: read.now),
      lastCleanTurnEndAt: read.signals.machine.lastCleanTurnEndAt, isTurnOpen: read.signals.machine.isTurnOpen,
      dependents: read.signals.machine.dependents, codexSession: read.signals.codexSession,
      isGoalDriven: read.signals.isCodexGoalDriven(now: read.now))
    return RotationObservationMaker.observation(
      pane, work: read.fold.work(now: read.now), protectedOperations: [], owner: nil,
      settings: RotationTrigger(minimumNotice: notice), isOptedOut: false)
  }

  private func decision(_ read: Read, notice: TimeInterval = 0) -> PolicyDecision {
    RotationTriggerPolicy().decide(PolicyInput(observation: observation(read, notice: notice), now: read.now))
  }

  private func plan(_ reason: RotationReason, _ origin: HandoffOrigin = .agentWritten) -> RotationPlan {
    RotationPlan(reason: reason, origin: origin, target: nil, initiator: .automatic)
  }

  /// The prefix through the `n`th turn's end (1-based), in file order.
  private func throughTurnEnd(_ lines: [Data], _ n: Int) throws -> [Data] {
    var seen = 0
    for (index, raw) in lines.enumerated() where Self.text(raw).contains(#""type": "task_complete""#) {
      seen += 1
      if seen == n { return Array(lines[...index]) }
    }
    throw XCTSkip("no turn end \(n)")
  }

  // MARK: The marks

  /// ⟲ Mutant: the Codex reading's generation dropped: no 70 and no 90 ever fire, and only the 40-turn budget would rotate.
  /// 90 at a turn's end fires, forced, before the record of Codex's compaction: the turn end at 232,560 comes three turns ahead of it.
  func testNinetyAtATurnsEndFiresBeforeCodexCompacts() throws {
    let lines = try records("M")
    let compactedAt = try XCTUnwrap(lines.firstIndex { Self.text($0).contains(#""type": "compacted""#) })

    let at180 = try read(try throughTurnEnd(lines, 1))
    XCTAssertEqual(at180.signals.reading(now: at180.now).usedPercent, 69)
    XCTAssertEqual(decision(at180), .nominal)

    let at90Lines = try throughTurnEnd(lines, 2)
    XCTAssertLessThan(at90Lines.count, compactedAt)
    let at90 = try read(at90Lines)
    XCTAssertEqual(at90.signals.reading(now: at90.now).usedPercent, 90)
    XCTAssertEqual(decision(at90), .start(plan(.context), isForced: true))

    for turn in [3, 4] {
      let later = try read(try throughTurnEnd(lines, turn))
      XCTAssertEqual(later.signals.reading(now: later.now).usedPercent, 94, "244,799 and 244,800 read 94")
      XCTAssertEqual(decision(later), .start(plan(.context), isForced: true))
    }
  }

  /// ⟲ 70 fires too, on Codex's own count, unforced; and the notice is a wait, with nothing to click.
  func testSeventyIsThePendingMark() throws {
    let lines = try records("M")
    let throughFirst = try throughTurnEnd(lines, 1)
    let count = Data(
      #"{"timestamp":"2026-11-04T19:36:56.693Z","type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":258400,"last_token_usage":{"total_tokens":184480}},"rate_limits":null}}"#.utf8)
    let end = try XCTUnwrap(throughFirst.last)
    let at70 = try read(Array(throughFirst.dropLast()) + [count, end])
    XCTAssertEqual(at70.signals.reading(now: at70.now).usedPercent, 70)
    XCTAssertEqual(decision(at70), .start(plan(.context), isForced: false))
    guard case .waiting(.pending, _, .notice, false) = decision(at70, notice: 120) else {
      return XCTFail("\(decision(at70, notice: 120))")
    }
  }

  /// ⟲ A count that names no window is no reading, and a stale reading fires nothing: only Codex's own count of this pane does.
  func testAReadingOfNoSourceIsNone() {
    let none = ContextReading(
      provider: .codex, generation: nil, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil, observedAt: nil, source: .none,
      reason: "No sample yet.")
    let pane = RotationPaneReading(
      agent: agent, provider: .codex, state: .starting, holds: [], reading: none, lastCleanTurnEndAt: nil, isTurnOpen: false, dependents: .none)
    XCTAssertNil(RotationObservationMaker.reading(of: pane))
  }

  /// ⟲ The review's M3: only Codex's own count takes the pane's generation. A reading of no generation from any other source is none, as it was, though no such reading is live today.
  func testAnotherSourcesReadingWithNoGenerationIsNone() {
    let transcript = ContextReading(
      provider: .claude, generation: nil, label: .exact, usedPercent: 95, usedTokens: 190_000, windowTokens: 200_000, observedAt: Date(), source: .claudeTranscript,
      reason: "Tokens with no generation.")
    let pane = RotationPaneReading(
      agent: agent, provider: .claude, state: .starting, holds: [], reading: transcript, lastCleanTurnEndAt: nil, isTurnOpen: false, dependents: .none)
    XCTAssertNil(RotationObservationMaker.reading(of: pane))
  }

  // MARK: A compaction Codex starts by itself

  /// ⟲ Mutants: a Codex self-compact showing the full-context ask, or not rotating at all. At a turn's start: an ordinary automatic rotation, once that turn ended.
  func testASelfCompactAtATurnsStartRotatesAtThatTurnsEndWithNoAsk() throws {
    let lines = try records("M")
    let compactedAt = try XCTUnwrap(lines.firstIndex { Self.text($0).contains(#""type": "compacted""#) })
    for end in compactedAt..<(lines.count - 1) {
      let running = try read(Array(lines[...end]), after: 0)
      if Self.text(lines[end]).contains("task_complete") { break }
      if case .start = decision(running) { XCTFail("a rotation started inside the turn, at record \(end)") }
      XCTAssertFalse(observation(running).isContextFull, "\(end)")
    }
    let ended = try read(try throughTurnEnd(lines, 5))
    let seen = observation(ended)
    XCTAssertFalse(seen.isContextFull, "a compaction is no full context")
    XCTAssertTrue(seen.work.compacted)
    XCTAssertEqual(decision(ended), .start(plan(.compaction), isForced: false))
    guard case .waiting(.pending, _, .notice, false) = decision(ended, notice: 120) else { return XCTFail("\(decision(ended, notice: 120))") }
  }

  /// ⟲ The same inside a turn, a big tool round past 94 %: the turn is not interrupted, and the rotation starts at its end.
  func testASelfCompactInsideATurnRotatesAtThatTurnsEnd() throws {
    let lines = try records("T")
    let big = try XCTUnwrap(lines.firstIndex { Self.text($0).contains(#""total_tokens": 250000"#) })
    let past = try read(Array(lines[...big]), after: 0)
    XCTAssertTrue(past.signals.machine.isTurnOpen)
    guard case .waiting(.awaitingSafePoint, _, .notAtPrompt, true) = decision(past) else { return XCTFail("\(decision(past))") }

    let compactedAt = try XCTUnwrap(lines.firstIndex { Self.text($0).contains(#""type": "compacted""#) })
    let after = try read(Array(lines[...compactedAt]), after: 0)
    XCTAssertTrue(after.signals.machine.isTurnOpen)
    if case .start = decision(after) { XCTFail("a rotation started inside the turn") }

    let ended = try read(try throughTurnEnd(lines, 1))
    XCTAssertEqual(decision(ended), .start(plan(.compaction), isForced: false))
    XCTAssertFalse(observation(ended).isContextFull)
  }

  /// ⟲ Mutant: the owner's `/compact` counted. It leaves the session alone, also after his next turn.
  func testTheOwnersCompactLeavesTheSessionAlone() throws {
    let lines = try records("O")
    let compactTurn = try read(try throughTurnEnd(lines, 2))
    XCTAssertFalse(compactTurn.fold.work(now: compactTurn.now).compacted)
    XCTAssertEqual(decision(compactTurn), .nominal)
    let next = try read(try throughTurnEnd(lines, 3))
    XCTAssertFalse(next.fold.work(now: next.now).compacted)
    XCTAssertEqual(decision(next), .nominal)
  }

  /// ⟲ Mutant: `context_window_exceeded` not mapped. Codex's own "full" is the one thing that asks (Q115), on Automatic too: nothing starts.
  func testOnlyATurnThatFailedOnTheWindowAsks() throws {
    let lines = try records("F")
    let failed = try read(try throughTurnEnd(lines, 1))
    let seen = observation(failed)
    XCTAssertEqual(seen.input, .contextExhausted)
    XCTAssertTrue(seen.isContextFull)
    XCTAssertEqual(decision(failed), .waiting(phase: .pending, plan: plan(.contextFull, .commandOSBuilt), wait: .askFirst, isForced: true))
  }

  // MARK: Goal sessions (G3)

  /// ⟲ Mutant: a goal session rotating. Over the mark, a goal's running turn leaves it to Codex.
  func testAGoalsTurnOverTheMarkLeavesItToCodex() throws {
    let lines = try records("G")
    let turn = try XCTUnwrap(lines.firstIndex { Self.text($0).contains(#""turn_trigger": "goal""#) })
    let count = Data(
      #"{"timestamp":"2026-11-04T19:27:28.000Z","type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":258400,"last_token_usage":{"total_tokens":240000}},"rate_limits":null}}"#.utf8)
    let running = try read(Array(lines[...turn]) + [count], after: 0)
    let seen = observation(running)
    XCTAssertTrue(seen.isGoalDriven)
    XCTAssertEqual(decision(running), .nominal)
    XCTAssertTrue(RotationTriggerPolicy().isGoalCompacting(seen))
  }

  // MARK: The words

  private func banner(_ status: RotationStatus, _ provider: Provider) -> String? {
    RotationBanners.display(status, facts: RotationBannerFacts(percent: 72, mode: .automatic, provider: provider), time: { _ in "" }).banner?.text
  }

  /// ⟲ Providers are interchangeable: what the banner says of the session names the one it runs.
  func testTheWordsNameTheProvider() throws {
    let compaction = RotationStatus(phase: .pending, reason: .compaction)
    XCTAssertEqual(
      banner(compaction, .codex),
      "Codex compacted this session's context — a fresh session takes over at the next pause. Codex's thread name and any paused goal don't carry over.")
    XCTAssertEqual(
      banner(compaction, .claude),
      "Claude compacted this session's context — a fresh session takes over at the next pause. Claude's /rename name and scheduled tasks don't carry over.")
    XCTAssertEqual(
      banner(RotationStatus(phase: .pending, reason: .context, isForced: true), .codex),
      "Context 72% — rotating at the next pause. Codex's thread name and any paused goal don't carry over.")
  }

  /// ⟲ R2, mutants: the wait's banner only where a Done banner shows, and over a failure's words. A wait stands where no Done banner can: after a rotation of that session rolled back, and after a
  /// rotation came due and went. Cancel's badge stays beside it. A failure says its own words first, and the banner comes back once they go. With no wait, nothing shows.
  func testAWaitKeepsItsBannerWhereNoDoneBannerShows() throws {
    let facts = RotationBannerFacts(percent: 5, mode: .automatic, provider: .codex)
    let note = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."
    for phase: RotationPhase in [.rolledBack, .nominal] {
      let display = RotationBanners.display(RotationStatus(phase: phase, launchNote: note, isWaitingAfterPlanMode: true), facts: facts, time: { _ in "" })
      let banner = try XCTUnwrap(display.banner, "\(phase)")
      XCTAssertEqual(banner.text, note, "\(phase)")
      XCTAssertEqual(banner.tone, .warning, "\(phase)")
      XCTAssertNil(banner.expiresAt, "\(phase)")
    }
    let cancelled = RotationBanners.display(
      RotationStatus(phase: .rolledBack, lastRollback: .cancelled, launchNote: note, isWaitingAfterPlanMode: true), facts: facts, time: { _ in "" })
    XCTAssertEqual(cancelled.banner?.text, note)
    XCTAssertNotNil(cancelled.badge)
    let failed = RotationBanners.display(
      RotationStatus(phase: .rolledBack, lastRollback: .handoffNotReceived, launchNote: note, isWaitingAfterPlanMode: true), facts: facts, time: { _ in "" })
    XCTAssertEqual(failed, RotationBanners.display(RotationStatus(phase: .rolledBack, lastRollback: .handoffNotReceived), facts: facts, time: { _ in "" }))
    XCTAssertEqual(RotationBanners.display(RotationStatus(phase: .rolledBack, launchNote: note), facts: facts, time: { _ in "" }), .none)
  }

  /// ⟲ Mutants: the banner gone in 10 s, or kept on every rotation. A fresh session that waits because Plan mode didn't carry says so until the owner types: gone sooner, it would sit idle
  /// with no word. With that over, the Done banner has its 10 s again, and a session not in Plan mode never loses them.
  func testPlanModesBannerStaysUntilTheOwnerTypes() throws {
    let rotatedAt = Date(timeIntervalSince1970: 1_800_000_000)
    let facts = RotationBannerFacts(percent: 5, mode: .automatic, rotatedAt: rotatedAt, provider: .codex)
    let note = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do."
    let waiting = try XCTUnwrap(
      RotationBanners.display(RotationStatus(phase: .rotated, launchNote: note, isWaitingAfterPlanMode: true), facts: facts, time: { _ in "" }).banner)
    XCTAssertEqual(waiting.text, "Rotated. The fresh session confirmed the handoff. " + note)
    XCTAssertNil(waiting.expiresAt)
    XCTAssertEqual(waiting.tone, .warning)
    XCTAssertTrue(waiting.buttons.isEmpty)
    let over = try XCTUnwrap(RotationBanners.display(RotationStatus(phase: .rotated, launchNote: note), facts: facts, time: { _ in "" }).banner)
    XCTAssertEqual(over.expiresAt, rotatedAt.addingTimeInterval(RotationBanners.doneShows))
    XCTAssertEqual(over.tone, .info)
  }

  /// ⟲ G3's note: words, and nothing to click.
  func testTheGoalNoteHasNothingToClick() throws {
    let display = RotationBanners.display(
      RotationStatus(phase: .nominal, isGoalCompacting: true), facts: RotationBannerFacts(percent: 92, mode: .automatic, provider: .codex), time: { _ in "" })
    let banner = try XCTUnwrap(display.banner)
    XCTAssertEqual(banner.text, "Codex is working on a goal, so it compacts this session by itself instead of rotating.")
    XCTAssertTrue(banner.buttons.isEmpty)
    XCTAssertEqual(banner.tone, .info)
    XCTAssertEqual(RotationBanners.display(.nominal, facts: RotationBannerFacts(percent: 92, mode: .automatic, provider: .codex), time: { _ in "" }), .none)
  }

  /// ⟲ A15: with the toggle gone off, a rotation that waited says nothing of a fresh session: it can't start. A run keeps its banner. Claude's pane is as before.
  func testAWaitOverTheToggleSaysNothing() {
    let off = AgentAutomationUse.of(launch: AgentLaunchFacts(provider: .codex, writeGate: .allowed, lineage: .usable), offReason: nil, livePause: .providerWritesOff(.codex))
    let waiting = RotationStatus(phase: .pending, reason: .context, wait: .notice(until: Date()))
    XCTAssertTrue(RotationBanners.isWaitOverTyping(waiting, provider: .codex, use: off))
    XCTAssertTrue(RotationBanners.isWaitOverTyping(RotationStatus(phase: .awaitingSafePoint, reason: .context), provider: .codex, use: off))
    XCTAssertTrue(RotationBanners.isWaitOverTyping(RotationStatus(phase: .nominal, isGoalCompacting: true), provider: .codex, use: off))
    XCTAssertFalse(RotationBanners.isWaitOverTyping(RotationStatus(phase: .requestingHandoff, reason: .context), provider: .codex, use: off))
    XCTAssertFalse(RotationBanners.isWaitOverTyping(waiting, provider: .codex, use: .full))
    XCTAssertFalse(RotationBanners.isWaitOverTyping(waiting, provider: .claude, use: off))
  }

  /// ⟲ A15: the pane says so. A pane the switch went off in shows the pause, in the switch's words.
  func testAPaneTheSwitchWentOffInSaysSo() throws {
    let pause = WritePause.providerWritesOff(.codex)
    let notice = PausedVersionNotice(.paused(pause), provider: .codex)
    let banner = try XCTUnwrap(PausedVersionBanner.banner(notice: notice, needsRelaunch: false, provider: .codex))
    XCTAssertEqual(banner.text, "Type into Codex sessions is off in Settings ▸ Automation.")
    XCTAssertEqual(pause.text, banner.text)
  }
}
