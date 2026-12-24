import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// The B10 advisories, as hardening (corc4): spool lines come from CommandOS's helper but sit in a
/// folder the user can write, and a bad value must never drive a rotation. A line from the far future
/// is unreadable; a negative token count or a percent over 100 reads unavailable, never as a number.
final class SpoolHardeningTests: XCTestCase {
  private let reader = SignalSpoolReader(agent: testAgent, generation: 1, subscription: testAccount)
  private var folders: [TempFolder] = []

  override func tearDown() {
    folders.forEach { $0.remove() }
    folders = []
    super.tearDown()
  }

  private func line(_ fields: String, at seconds: TimeInterval) -> Data {
    let at = String(format: "%.3f", Clock.at(seconds).timeIntervalSince1970)
    return Data(#"{"agent":"\#(testAgent)","at":\#(at),"gen":1,"src":"statusline","v":1,"version":"2.1.293",\#(fields)}"#.utf8)
  }

  private func claude(_ fields: String) throws -> ContextReading {
    guard case .statusLine(let sample) = reader.read(line: line(fields, at: 1), now: Clock.at(2)) else {
      throw Fixture.FixtureError.missing("status line")
    }
    return ContextReadingFold(provider: .claude).applying(.statusLine(sample)).reading
  }

  // MARK: Time

  /// ⟲ A line stamped more than a day after the reader's clock is unreadable; skew under a day reads.
  func testALineFromTheFarFutureIsUnreadable() {
    let day = SignalSpoolReader.maxFutureSkew
    let far = reader.read(line: line(#""window":1000000,"used_pct":10"#, at: day + 60), now: Clock.at(0))
    let near = reader.read(line: line(#""window":1000000,"used_pct":10"#, at: 3_600), now: Clock.at(0))

    XCTAssertEqual(far, .unreadable("A signal line's time is in the future."))
    guard case .statusLine = near else { return XCTFail("a line an hour ahead still reads: \(near)") }
  }

  /// ⟲ Through a pane's drain, on the drain's own clock: a line from that clock's far future never
  /// stands as the reading; the line written at that clock's now does. (The times are years before the
  /// real one, so only the drain's clock can tell the future line apart.)
  func testAFarFutureLineNeverOutranksTheReadingOfNow() throws {
    let folder = try TempFolder()
    folders.append(folder)
    let base = Date(timeIntervalSince1970: 1_600_000_000)
    func line(_ percent: Int, at offset: TimeInterval) -> String {
      let at = String(format: "%.3f", base.addingTimeInterval(offset).timeIntervalSince1970)
      return #"{"agent":"\#(testAgent)","at":\#(at),"gen":1,"src":"statusline","v":1,"version":"2.1.293","window":1000000,"used_pct":\#(percent)}"#
    }
    try folder.write("signals.jsonl", line(12, at: 5) + "\n" + line(95, at: 30 * 24 * 3_600) + "\n")
    let signals = AgentPaneSignals(
      .init(
        agent: testAgent, generation: 1, subscription: .claudePersonal, spoolPath: folder.path("signals.jsonl"),
        launchedAt: base, launchVersion: "2.1.293", expectsStatusLine: true))

    let now = base.addingTimeInterval(10)
    let reading = signals.draining(now: now).signals.reading(now: now)

    XCTAssertEqual(reading.usedPercent, 12)
    XCTAssertEqual(reading.observedAt.map { Int($0.timeIntervalSince(base)) }, 5)
  }

  // MARK: Negative counts

  /// ⟲ A negative token part makes the status-line reading unavailable: never a negative count.
  func testANegativeTokenPartReadsUnavailable() throws {
    let reading = try claude(#""window":1000000,"used_pct":40,"usage":{"input":-5000,"cache_creation":0,"cache_read":10,"output":3}"#)

    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertNil(reading.usedPercent)
    XCTAssertEqual(reading.reason, "Claude's status line gave a negative token count.")
  }

  /// ⟲ A negative compaction size is no estimate.
  func testANegativeCompactionSizeIsNoEstimate() throws {
    guard case .statusLine(let sample) = reader.read(line: line(#""window":1000,"used_pct":0"#, at: 1), now: Clock.at(2))
    else { return XCTFail("no status line") }
    let reading = ContextReadingFold(provider: .claude)
      .applying(.statusLine(sample)).applying(.claudeCompaction(postTokens: -5, at: Clock.at(3))).reading

    XCTAssertEqual(reading.label, .unavailable)
    XCTAssertNil(reading.usedPercent)
    XCTAssertEqual(reading.reason, "Claude's compaction summary gave a size out of range.")
  }

  // MARK: Over 100

  /// ⟲ A percent over 100 that its tokens agree with is an exact reading — after a 1M → 200K window
  /// drop Claude's own formula gives round(100 × 300K / 200K) = 150, and Gate FINAL #2 needs it exact,
  /// so the full window is caught before the next turn fails (review-f3's probe).
  func testAnOverFullPercentTheTokensAgreeWithStaysExact() throws {
    let reading = try claude(
      #""window":200000,"used_pct":150,"usage":{"input":2,"cache_creation":299998,"cache_read":0,"output":4}"#)

    XCTAssertEqual(reading.label, .exact, reading.reason)
    XCTAssertEqual(reading.usedPercent, 150)
    XCTAssertEqual(reading.usedTokens, 300_000)
    XCTAssertTrue(reading.meetsWindow)
    let full = try claude(#""window":1000000,"used_pct":100"#)
    XCTAssertEqual(full.label, .exact)
    XCTAssertEqual(full.usedPercent, 100)
  }

  /// ⟲ A percent over 100 its tokens don't agree with — or with no tokens at all — is unavailable:
  /// never an exact 5000% that forces a rotation.
  func testAnOverFullPercentTheTokensDontAgreeWithReadsUnavailable() throws {
    for fields in [
      #""window":200000,"used_pct":5000,"usage":{"input":2,"cache_creation":10000,"cache_read":0,"output":4}"#,
      #""window":200000,"used_pct":153,"usage":{"input":2,"cache_creation":299998,"cache_read":0,"output":4}"#,
      #""window":1000000,"used_pct":101"#,
    ] {
      let reading = try claude(fields)
      XCTAssertEqual(reading.label, .unavailable, fields)
      XCTAssertNil(reading.usedPercent, fields)
      XCTAssertEqual(reading.reason, "Claude's status line gave a percent out of range.", fields)
    }
  }

  /// ⟲ Tokens at or past the window with a low percent never read as a full context: a hand-edited
  /// spool line can't start a built-handoff rotation (corc4's ruling on lane-f3's residual).
  func testTokensPastTheWindowNeedTheirPercentToAgree() throws {
    let forged = try claude(#""window":200000,"used_pct":10,"usage":{"input":200000,"cache_creation":0,"cache_read":0,"output":4}"#)
    let honest = try claude(#""window":200000,"used_pct":100,"usage":{"input":200000,"cache_creation":0,"cache_read":0,"output":4}"#)

    XCTAssertFalse(forged.meetsWindow)
    XCTAssertTrue(honest.meetsWindow)
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    machine = machine.applying(AgentSignal(generation: 1, at: Clock.at(0), kind: .turnEnded(TurnEnd())))
    XCTAssertEqual(machine.noting(forged).state, machine.state, "a forged line never blocks the pane")
    guard case .contextExhausted = machine.noting(honest).state else {
      return XCTFail("an agreeing full reading blocks the pane: \(machine.noting(honest).state)")
    }
  }
}

/// review-f3 M4: input that answers the agent's own permission prompt or elicitation dialog is not the
/// owner's prompt input (A9 counts UserPromptSubmit, a queued prompt, a turn start, or a draft key).
final class PromptInputTests: XCTestCase {
  /// ⟲ A key or Enter while a dialog shows moves `lastUserInputAt` only; at the prompt both move.
  func testAnAnswerToADialogIsNoPromptInput() {
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 1)
    machine = machine.applying(AgentSignal(generation: 1, at: Clock.at(0), kind: .promptSubmitted(promptID: "p", markers: [])))
    machine = machine.applying(AgentSignal(generation: 1, at: Clock.at(1), kind: .permissionRequested(tool: "Bash")))
    machine = machine.recordingUserInput(at: Clock.at(2), isSubmitKey: false)
    machine = machine.recordingUserInput(at: Clock.at(3), isSubmitKey: true)

    XCTAssertEqual(machine.lastUserInputAt, Clock.at(3))
    XCTAssertNil(machine.lastPromptInputAt)

    machine = machine.applying(AgentSignal(generation: 1, at: Clock.at(4), kind: .turnEnded(TurnEnd())))
    machine = machine.recordingUserInput(at: Clock.at(5), isSubmitKey: false)
    XCTAssertEqual(machine.lastPromptInputAt, Clock.at(5), "a draft key at the prompt still counts")
  }
}
