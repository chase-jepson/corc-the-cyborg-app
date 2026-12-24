import CommandOSShell
import Foundation
import XCTest

@testable import CorcAnswerCore
@_spi(CorcAnswer) @testable import PlaybookRunner

/// Item 7 (plan §4.5): `BoundedProcess` against fake CLIs. A hang is killed at the limit, huge output
/// is capped, bad JSON gives the failure words, and quit sends SIGTERM, waits the grace, then sweeps.
/// (The signed-out exits are `ClaudeLegTests` and `CodexLegTests`.)
final class ProcessBoundsTests: XCTestCase {
  private var scratch: CorcScratch!

  override func setUpWithError() throws {
    scratch = try CorcScratch()
  }

  override func tearDownWithError() throws {
    scratch.finish()
  }

  private var initLine: String {
    get throws { try CorcFixtures.claudeAnswer("x")[0] }
  }

  private func ask(_ claude: URL, limits: CorcCallLimits = .test) async -> (CorcAnswer, TimeInterval) {
    let start = Date()
    let answer = await CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests, limits: limits).answer(
      CorcQuestion("what does rotate now do")!, accounts: [scratch.claudeAccount(claude)],
      counts: CorcFixtures.counts, places: scratch.places, control: BoundedProcessControl())
    return (answer, Date().timeIntervalSince(start))
  }

  private func limits(time: TimeInterval = 10, output: Int = 1 << 20) -> CorcCallLimits {
    CorcCallLimits(claudeTimeLimit: time, codexTimeLimit: time, checkTimeLimit: 5, killGrace: 1, outputLimit: output)
  }

  /// ⟲ A CLI that never answers (and ignores SIGTERM) is killed at the limit, then the grace.
  func testAHangIsKilledAtTheLimit() async throws {
    let claude = try scratch.fakeClaude([try initLine], after: "trap '' TERM; sleep 30")
    let (answer, elapsed) = await ask(claude, limits: limits(time: 2))

    guard case .failed = answer else { return XCTFail("\(answer)") }
    XCTAssertGreaterThanOrEqual(elapsed, 2)
    XCTAssertLessThan(elapsed, 8)
  }

  /// ⟲ Output past the budget is a kill, long before the limit.
  func testHugeOutputIsCapped() async throws {
    let flood = #"i=0; while [ $i -lt 5000 ]; do echo '{"type":"system","subtype":"thinking_tokens","estimated_tokens":1}'; i=$((i+1)); done; sleep 30"#
    let claude = try scratch.fakeClaude([try initLine], after: flood)
    let (answer, elapsed) = await ask(claude, limits: limits(output: 32 * 1_024))

    guard case .failed = answer else { return XCTFail("\(answer)") }
    XCTAssertLessThan(elapsed, 6)
  }

  /// Bad JSON after the init is a kill: the failure words.
  func testBadJSONFails() async throws {
    let claude = try scratch.fakeClaude([try initLine, "this is not json", #"{"type":"result","is_error":false,"result":"LEAK"}"#])
    let (answer, _) = await ask(claude)

    XCTAssertEqual(answer, .failed(topicIDs: CorcTestHelp.help.lookupTopics("what does rotate now do")))
    XCTAssertEqual(answer.words, [CorcAnswerWords.failed])
  }

  /// No stream at all, or a result before the init: the failure words.
  func testNoInitFails() async throws {
    for lines in [[String](), [#"{"type":"result","is_error":false,"result":"LEAK"}"#]] {
      let (answer, _) = await ask(try scratch.fakeClaude(lines))
      guard case .failed = answer else { return XCTFail("\(lines): \(answer)") }
    }
  }

  /// ⟲ Quit: SIGTERM first (the CLI's own clean-up runs: here it writes a marker and keeps running), the
  /// grace, then the SIGKILL sweep. `cancelAndWait` returns only once the CLI is gone.
  func testQuitSendsTermThenWaitsTheGraceThenSweeps() async throws {
    let marker = scratch.url("got-term").path
    let pidFile = scratch.url("cli.pid").path
    let claude = try scratch.fakeClaude(
      [try initLine],
      after: "echo $$ > '\(pidFile)'; trap \"touch '\(marker)'\" TERM; while true; do sleep 0.2; done")
    let service = CorcAnswerService(engine: .test(help: CorcTestHelp.help, fence: .refusingForTests))
    let accounts = [scratch.claudeAccount(claude)]
    let places = scratch.places
    let asking = Task {
      await service.answer(
        CorcQuestion("what does rotate now do")!, accounts: accounts, counts: CorcFixtures.counts, places: places)
    }
    let scratch = scratch!
    try await waitFor(seconds: 5) { scratch.exists("cli.pid") }
    let pid = try XCTUnwrap(Int32(scratch.text("cli.pid").trimmingCharacters(in: .whitespacesAndNewlines)))

    let start = Date()
    await service.cancelAndWait()
    let elapsed = Date().timeIntervalSince(start)

    XCTAssertTrue(scratch.exists("got-term"), "SIGTERM came first")
    XCTAssertGreaterThanOrEqual(elapsed, 0.9, "the grace was waited")
    XCTAssertLessThan(elapsed, 5)
    XCTAssertFalse(isAlive(pid), "the sweep ended it")
    let answer = await asking.value
    XCTAssertEqual(answer, .cancelled)
  }

}

struct CorcWaitTimedOut: Error {}

/// Polls `condition` every 50 ms until it holds, for at most `seconds`; a timeout fails the test.
func waitFor(seconds: TimeInterval, _ condition: @escaping () -> Bool) async throws {
  let deadline = Date().addingTimeInterval(seconds)
  while !condition() {
    guard Date() < deadline else { throw CorcWaitTimedOut() }
    try await Task.sleep(nanoseconds: 50_000_000)
  }
}
