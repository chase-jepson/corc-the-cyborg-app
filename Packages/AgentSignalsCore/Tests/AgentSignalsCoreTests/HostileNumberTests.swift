import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// B10 — one line with a hostile number never traps. A count, percent or time too large for an Int
/// reads as unavailable or absent, with a plain reason. Each test feeds the value through the real
/// read path (a raw spool line, a raw transcript line), as one bad line would reach the app.
final class HostileNumberTests: XCTestCase {
  private let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)

  /// A raw v1 status-line spool line as the app tails it; `fields` are the projected fields' JSON.
  private func statusLine(_ fields: String, at seconds: String = "1791413001") throws -> StatusLineSample {
    let line = #"{"agent":"\#(testAgent)","at":\#(seconds),"gen":1,"src":"statusline","v":1,"version":"2.1.293",\#(fields)}"#
    guard case .statusLine(let sample) = reader.read(line: Data(line.utf8)) else {
      throw Fixture.FixtureError.missing("status line")
    }
    return sample
  }

  private func claude(_ inputs: [ContextInput]) -> ContextReading {
    inputs.reduce(ContextReadingFold(provider: .claude)) { $0.applying($1) }.reading
  }

  // MARK: Percent

  /// ⟲ A `used_pct` too large for an Int (1e300 passes the finite, non-negative check) reads
  /// unavailable; it never traps on the Int conversion.
  func testAStatusLinePercentTooLargeForAnIntReadsUnavailable() throws {
    for percent in ["1e300", "1e19", "9.3e18"] {
      let reading = claude([.statusLine(try statusLine(#""window":1000000,"used_pct":\#(percent)"#))])
      XCTAssertEqual(reading.label, .unavailable, percent)
      XCTAssertNil(reading.usedPercent, percent)
      XCTAssertNil(reading.usedTokens, percent)
      XCTAssertEqual(reading.reason, "Claude's status line gave a percent out of range.", percent)
    }
    let negative = claude([.statusLine(try statusLine(#""window":1000000,"used_pct":-1e300"#))])
    XCTAssertEqual(negative.label, .unavailable)
    XCTAssertEqual(negative.reason, "No reading until the first turn ends.")
  }

  /// ⟲ A compaction's `postTokens` whose percent of the window does not fit an Int reads
  /// unavailable, for a huge count and for a huge negative one.
  func testACompactionSizeTooLargeForAPercentReadsUnavailable() throws {
    let status = try statusLine(#""window":1,"used_pct":0"#)
    for tokens in ["1e18", "-1e18"] {
      let line = #"{"type":"system","subtype":"compact_boundary","timestamp":"2026-10-07T22:45:04.673Z","compactMetadata":{"trigger":"manual","postTokens":\#(tokens)}}"#
      guard case .compactBoundary(let compaction) = ClaudeTranscriptParser.parse(line: Data(line.utf8)) else {
        return XCTFail("no compaction for \(tokens)")
      }
      XCTAssertNotNil(compaction.postTokens, "the count itself fits an Int: \(tokens)")
      let reading = claude([
        .statusLine(status), .claudeCompaction(postTokens: compaction.postTokens, at: compaction.at ?? Clock.at(2)),
      ])
      XCTAssertEqual(reading.label, .unavailable, tokens)
      XCTAssertNil(reading.usedPercent, tokens)
      XCTAssertNil(reading.usedTokens, tokens)
      XCTAssertEqual(reading.reason, "Claude's compaction summary gave a size out of range.", tokens)
    }
  }

  // MARK: Token sums

  /// ⟲ Status-line token parts that each fit an Int but whose sum does not: no token count, and the
  /// percent still reads. Negative parts (whose sum would underflow) make the reading unavailable
  /// (SpoolHardeningTests).
  func testStatusLineTokenPartsThatOverflowGiveNoTokenCount() throws {
    let usage = #"{"input":9e18,"cache_creation":9e18,"cache_read":0,"output":4}"#
    let sample = try statusLine(#""window":1000000,"used_pct":6,"usage":\#(usage)"#)
    XCTAssertNil(sample.contextTokens)
    let reading = claude([.statusLine(sample)])
    XCTAssertEqual(reading.label, .exact)
    XCTAssertEqual(reading.usedPercent, 6)
    XCTAssertNil(reading.usedTokens)
    let negative = try statusLine(#""window":1000000,"used_pct":6,"usage":{"input":-9e18,"cache_creation":-9e18,"cache_read":0,"output":4}"#)
    XCTAssertNil(negative.contextTokens)
    XCTAssertEqual(claude([.statusLine(negative)]).label, .unavailable)
  }

  /// ⟲ Transcript usage parts that each fit an Int but whose sum does not: no token count.
  func testTranscriptTokenPartsThatOverflowGiveNoTokenCount() throws {
    let line = #"{"type":"assistant","timestamp":"2026-10-07T22:45:04.673Z","message":{"id":"m1","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":9e18,"cache_creation_input_tokens":9e18,"cache_read_input_tokens":0,"output_tokens":4}}}"#
    guard case .assistant(let record) = ClaudeTranscriptParser.parse(line: Data(line.utf8)), let usage = record.usage else {
      return XCTFail("no usage")
    }
    XCTAssertNil(usage.contextTokens)
    let reading = claude([.claudeTranscriptUsage(usage, at: Clock.at(1))])
    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertNil(reading.usedTokens)
    XCTAssertEqual(reading.reason, "Claude's status line is off, so the window is unknown.")
  }

  // MARK: Time

  /// ⟲ A sample time so far back that its age in minutes does not fit an Int: the reading still goes
  /// stale while the agent works, with no minute count.
  func testAStaleReadingWithAnAgeTooLargeForAnIntNamesNoMinutes() throws {
    let reading = claude([.statusLine(try statusLine(#""window":1000000,"used_pct":6"#, at: "-1e300"))])
    XCTAssertEqual(reading.label, .exact)
    let stale = reading.aged(now: Clock.at(1), isWorking: true, isSourceLost: false)
    XCTAssertEqual(stale.label, .stale)
    XCTAssertEqual(stale.usedPercent, 6)
    XCTAssertEqual(stale.reason, "No new reading for a long time while the agent works.")
  }

  /// ⟲ The meter shows no age for a stale reading whose age in minutes does not fit an Int.
  func testTheMeterShowsNoAgeWhenTheAgeIsTooLargeForAnInt() throws {
    let reading = claude([.statusLine(try statusLine(#""window":1000000,"used_pct":6"#, at: "-1e300"))])
    let stale = reading.aged(now: Clock.at(1), isWorking: false, isSourceLost: true)
    XCTAssertEqual(stale.label, .stale)
    let text = ContextMeterText(reading: stale, now: Clock.at(1))
    XCTAssertEqual(text.chip, "6%")
    XCTAssertEqual(text.tone, .muted)
    XCTAssertEqual(text.accessibilityLabel, "Context: 6% used")
  }
}
