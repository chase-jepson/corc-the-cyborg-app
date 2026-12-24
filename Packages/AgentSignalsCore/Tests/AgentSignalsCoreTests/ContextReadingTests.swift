import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// S1 #5 — `StatusLineSample` + `ContextReading` (§3.3 tables, A5, I6): Claude's own percent and
/// window, estimated after a compaction, Codex's own formula, no window table.
final class ContextReadingTests: XCTestCase {
  private let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)

  /// C0 status-line stdin row `index` (0 startup, 1 after turn 1, 2 after `/compact`) as the app reads it.
  private func sample(_ index: Int, at seconds: TimeInterval) throws -> StatusLineSample {
    let stdin = try Fixture.lines("claude/statusline-stdin.jsonl")[index]
    return try sample(stdin: stdin, at: seconds)
  }

  private func sample(stdin: Data, at seconds: TimeInterval) throws -> StatusLineSample {
    let line = StatusLineProjection.line(stdin: stdin, agent: testAgent, generation: 1, at: Clock.at(seconds))
    guard case .statusLine(let sample) = reader.read(line: line) else { throw Fixture.FixtureError.missing("status line") }
    return sample
  }

  private func synthetic(window: Int?, used: Int?, version: String = "2.1.293", at seconds: TimeInterval) throws -> StatusLineSample {
    var context: [String: Any] = ["used_percentage": used.map { $0 as Any } ?? NSNull()]
    if let window { context["context_window_size"] = window }
    let stdin = try JSONSerialization.data(withJSONObject: ["version": version, "context_window": context])
    return try sample(stdin: stdin, at: seconds)
  }

  private func claude(_ inputs: [ContextInput]) -> ContextReading {
    inputs.reduce(ContextReadingFold(provider: .claude)) { $0.applying($1) }.reading
  }

  // MARK: Status line → sample

  func testStatusLineProjectionKeepsOnlyTheContextAndLimits() throws {
    let stdin = try Fixture.lines("claude/statusline-stdin.jsonl")[1]
    let line = String(decoding: StatusLineProjection.line(stdin: stdin, agent: testAgent, generation: 1, at: Clock.at(1)), as: UTF8.self)
    XCTAssertFalse(line.contains("commandos-test"), "no cwd or paths")
    XCTAssertFalse(line.contains("total_cost_usd"))
    let parsed = try sample(1, at: 1)
    XCTAssertEqual(parsed.version, "2.1.293")
    XCTAssertEqual(parsed.modelID, "claude-haiku-5-5")
    XCTAssertEqual(parsed.windowTokens, 1_000_000)
    XCTAssertEqual(parsed.usedPercentage, 6)
    XCTAssertEqual(parsed.contextTokens, 64_537)
    XCTAssertEqual(parsed.outputTokens, 4)
    XCTAssertEqual(parsed.fiveHour, RateWindowSample(usedPercentage: 7, resetsAt: Date(timeIntervalSince1970: 1_791_421_200)))
    XCTAssertEqual(parsed.sevenDay?.usedPercentage, 3)
    XCTAssertEqual(parsed.missingFields, [])
  }

  // MARK: Claude

  /// ⟲ I6: exact = Claude's own percent (output excluded) and its own window.
  func testClaudeStatusLineIsExact() throws {
    let reading = claude([.statusLine(try sample(1, at: 1))])
    XCTAssertEqual(reading.label, .exact)
    XCTAssertEqual(reading.usedPercent, 6)
    XCTAssertEqual(reading.usedTokens, 64_537)
    XCTAssertEqual(reading.windowTokens, 1_000_000)
    XCTAssertEqual(reading.source, .claudeStatusLine)
    XCTAssertEqual(reading.generation, 1, "stamped with its sample's generation (final #2)")
  }

  /// ⟲ No turn yet (C0 startup row: `used_percentage` null) → unavailable with its reason.
  func testNoTurnYetIsUnavailable() throws {
    let reading = claude([.statusLine(try sample(0, at: 0))])
    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertNil(reading.usedPercent)
    XCTAssertEqual(reading.reason, "No reading until the first turn ends.")
  }

  /// ⟲ After a compaction the status line reads 0 % until the next turn (C0): the reading is
  /// `postTokens` / window, estimated — then exact again once a real sample comes.
  func testAfterACompactionTheReadingIsEstimatedFromPostTokens() throws {
    let compacted = claude([
      .statusLine(try sample(1, at: 1)), .claudeCompaction(postTokens: 11_780, at: Clock.at(2)),
      .statusLine(try sample(2, at: 3)),
    ])
    XCTAssertEqual(compacted.label, .estimated)
    XCTAssertEqual(compacted.usedPercent, 1)
    XCTAssertEqual(compacted.usedTokens, 11_780)
    XCTAssertEqual(compacted.source, .claudeCompaction)
    let next = claude([
      .statusLine(try sample(1, at: 1)), .claudeCompaction(postTokens: 11_780, at: Clock.at(2)),
      .statusLine(try sample(2, at: 3)), .statusLine(try synthetic(window: 1_000_000, used: 2, at: 4)),
    ])
    XCTAssertEqual(next.label, .exact)
    XCTAssertEqual(next.usedPercent, 2)
  }

  /// ⟲ A `PostCompact` hook has no token count: unavailable until the transcript's record supplies
  /// it. The two reports of one compaction (within a minute) merge in either order.
  func testCompactionReportsMergeInEitherOrder() throws {
    let status = ContextInput.statusLine(try sample(1, at: 1))
    let hook = ContextInput.claudeCompaction(postTokens: nil, at: Clock.at(2.5))
    let transcript = ContextInput.claudeCompaction(postTokens: 11_780, at: Clock.at(2))
    XCTAssertEqual(claude([status, hook]).label, .unavailable)
    for order in [[status, hook, transcript], [status, transcript, hook]] {
      let reading = claude(order)
      XCTAssertEqual(reading.label, .estimated)
      XCTAssertEqual(reading.usedPercent, 1)
    }
  }

  /// ⟲ The window can change mid-session (1M → 200K, binary clamp): each reading uses its sample's
  /// own window.
  func testWindowChangeMidSessionUsesEachSamplesWindow() throws {
    let reading = claude([
      .statusLine(try synthetic(window: 1_000_000, used: 6, at: 1)),
      .statusLine(try synthetic(window: 200_000, used: 32, at: 2)),
    ])
    XCTAssertEqual(reading.windowTokens, 200_000)
    XCTAssertEqual(reading.usedPercent, 32)
    XCTAssertEqual(reading.label, .exact)
  }

  /// ⟲ I6: no window in the sample → unavailable; never a guessed window.
  func testNoWindowIsNeverGuessed() throws {
    let reading = claude([.statusLine(try synthetic(window: nil, used: 40, at: 1))])
    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertNil(reading.windowTokens)
    XCTAssertNil(reading.usedPercent)
  }

  /// ⟲ Status line off: transcript tokens shown, fraction unavailable (the budget path rotates).
  func testStatusLineOffShowsTokensOnly() {
    let usage = ClaudeUsage(inputTokens: 2, cacheCreationInputTokens: 65, cacheReadInputTokens: 63_645, outputTokens: 4)
    let reading = claude([.claudeTranscriptUsage(usage, at: Clock.at(1))])
    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertEqual(reading.usedTokens, 63_712)
    XCTAssertNil(reading.usedPercent)
    XCTAssertEqual(reading.source, .claudeTranscript)
  }

  /// ⟲ Chase, 2026-10-23: the fold labels no Claude version — every version reads as its status line says, the
  /// probed ones (2.1.295 to 2.1.308) and any other. Whether that number is exact is the pane's own self-check's call
  /// (`AgentPaneSignals.reading(now:)`, `AnyClaudeVersionTests`).
  func testTheFoldLabelsNoClaudeVersion() throws {
    for version in ["2.1.295", "2.1.296", "2.1.300", "2.1.302", "2.1.303", "2.1.308", "2.1.294", "2.1.311", "dev"] {
      let reading = claude([.statusLine(try synthetic(window: 1_000_000, used: 6, version: version, at: 1))])
      XCTAssertEqual(reading.label, .exact, version)
      XCTAssertEqual(reading.caveats, [], version)
    }
  }

  /// ⟲ lane-anyver P4: a caveat the pane notes makes an exact reading CommandOS's estimate — the same number — and
  /// leaves any other label as it is.
  func testANotedCaveatMakesAnExactReadingAnEstimate() {
    let exact = ContextReading(
      provider: .claude, generation: 1, label: .exact, usedPercent: 4, usedTokens: 8_000, windowTokens: 200_000,
      observedAt: Clock.at(1), source: .claudeStatusLine, reason: "From Claude's status line.")
    let noted = exact.noting(.signalsUnconfirmed(waitingFor: nil))
    XCTAssertEqual(noted.label, .estimated)
    XCTAssertEqual(noted.usedPercent, 4)
    XCTAssertEqual(noted.caveats, [.signalsUnconfirmed(waitingFor: nil)])
    XCTAssertEqual(ContextReading.unavailable(.claude, reason: "No reading yet.").noting(.signalsChanged).label, .unavailable)
  }

  // MARK: Codex

  private func codex(_ count: CodexTokenCount) -> ContextReading {
    ContextReadingFold(provider: .codex)
      .applying(.codexTokenCount(count, at: Clock.at(1))).reading
  }

  /// ⟲ Codex's own "% left" with the 12,000 baseline, shown as used (C0 fixture: 16,707 of 258,400 → 2 %).
  func testCodexUsesItsOwnFormula() throws {
    guard case .tokenCount(let count) = CodexRolloutRecordParser.parse(line: try Fixture.lines("codex/rollout-shapes.jsonl")[4]).record
    else { return XCTFail("no token count") }
    let reading = codex(count)
    XCTAssertEqual(reading.usedPercent, 2)
    XCTAssertEqual(reading.label, .exact)
    XCTAssertEqual(reading.caveats, [])
    XCTAssertEqual(CodexContextFormula.usedPercent(windowTokens: 258_400, lastTotalTokens: 130_000), 48)
    XCTAssertEqual(CodexContextFormula.usedPercent(windowTokens: 258_400, lastTotalTokens: 9_000), 0)
    XCTAssertEqual(CodexContextFormula.usedPercent(windowTokens: 258_400, lastTotalTokens: 300_000), 100)
    XCTAssertNil(CodexContextFormula.usedPercent(windowTokens: 12_000, lastTotalTokens: 5))
  }

  /// ⟲ Codex with no window in its token count → unavailable.
  func testCodexWithoutAWindowIsUnavailable() {
    let reading = codex(CodexTokenCount(windowTokens: nil, lastTotalTokens: 16_707, rateLimits: nil))
    XCTAssertEqual(reading.label, .unavailable)
  }

  // MARK: Stale

  /// ⟲ Working with no new sample for 5 min → stale (the number stays); idle never goes stale.
  func testStaleWhileWorkingWithNoNewSample() throws {
    let reading = claude([.statusLine(try sample(1, at: 1))])
    XCTAssertEqual(reading.aged(now: Clock.at(1 + 299), isWorking: true, isSourceLost: false).label, .exact)
    let stale = reading.aged(now: Clock.at(1 + 360), isWorking: true, isSourceLost: false)
    XCTAssertEqual(stale.label, .stale)
    XCTAssertEqual(stale.usedPercent, 6)
    XCTAssertEqual(stale.reason, "No new reading for 6 min while the agent works.")
    XCTAssertEqual(reading.aged(now: Clock.at(10_000), isWorking: false, isSourceLost: false).label, .exact)
  }

  /// ⟲ A lost file makes the reading stale at once.
  func testStaleWhenTheFileIsLost() throws {
    let reading = claude([.statusLine(try sample(1, at: 1))])
    XCTAssertEqual(reading.aged(now: Clock.at(2), isWorking: false, isSourceLost: true).label, .stale)
  }
}
