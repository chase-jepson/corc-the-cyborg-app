import CommandOSShell
import Darwin
import Foundation
import XCTest

@testable import CorcAnswerCore

/// Item 10 (plan §4.5): one call at a time. A new question stops the one in flight, and its process is
/// gone before the new one starts; closing the bubble cancels.
final class OneCallTests: XCTestCase {
  private var scratch: CorcScratch!

  override func setUpWithError() throws {
    scratch = try CorcScratch()
  }

  override func tearDownWithError() throws {
    scratch.finish()
  }

  /// A fake `claude` that records its pid, notes whether the first call had already ended when it
  /// started, answers `text` only after `wait` seconds, and on SIGTERM takes half a second (its own
  /// clean-up, inside the grace), records its end and exits.
  private func slowClaude(_ text: String, wait: Int, name: String = "claude") throws -> URL {
    let lines = try CorcFixtures.claudeAnswer(text + "\nHelp: sessions")
    let dir = scratch.root.path
    try Data(lines.dropFirst().map { $0 + "\n" }.joined().utf8).write(to: scratch.url("\(name)-rest.jsonl"))
    return try scratch.fakeClaude(
      [lines[0]], name: name,
      after: """
        n=$(ls '\(dir)/calls' | wc -l | tr -d ' ')
        echo $$ > '\(dir)/pid-'"$n"
        [ -f '\(dir)/ended-1' ] && touch '\(dir)/saw-first-ended-'"$n"
        trap "sleep 0.5; touch '\(dir)/ended-$n'; exit 143" TERM
        i=0; while [ $i -lt \(wait * 5) ]; do sleep 0.2; i=$((i+1)); done
        cat '\(dir)/\(name)-rest.jsonl'
        """)
  }

  /// Asks in a task of its own, with only Sendable values captured.
  private func asking(_ service: CorcAnswerService, _ claude: URL, _ question: String) -> Task<CorcAnswer, Never> {
    let accounts = [scratch.claudeAccount(claude)]
    let places = scratch.places
    return Task {
      await service.answer(CorcQuestion(question)!, accounts: accounts, counts: CorcFixtures.counts, places: places)
    }
  }

  /// ⟲ A second question cancels the first; the first's CLI is gone before the second's starts; the
  /// second answers.
  func testANewQuestionStopsTheOneInFlightFirst() async throws {
    let claude = try slowClaude("Second answer.", wait: 20)
    let service = CorcAnswerService(engine: .test(help: CorcTestHelp.help, fence: .refusingForTests))
    let first = asking(service, claude, "first question")
    try await waitFor(seconds: 5) { [scratch] in scratch!.exists("pid-1") }
    let firstPid = try XCTUnwrap(Int32(scratch.text("pid-1").trimmingCharacters(in: .whitespacesAndNewlines)))

    // The second fake answers at once.
    let quick = try slowClaude("Second answer.", wait: 0, name: "claude-quick")
    let start = Date()
    let second = await asking(service, quick, "second question").value
    let firstAnswer = await first.value

    XCTAssertEqual(firstAnswer, .cancelled)
    XCTAssertEqual(second, .answered(CorcReply(text: "Second answer.", topicIDs: ["sessions"]), by: .claude))
    XCTAssertLessThan(Date().timeIntervalSince(start), 6)
    XCTAssertFalse(isAlive(firstPid))
    XCTAssertTrue(scratch.exists("ended-1"), "the first got SIGTERM")
    XCTAssertTrue(scratch.exists("saw-first-ended-2"), "the second must start only AFTER the first has ended")
    XCTAssertEqual(scratch.calls.count, 2, "one call per question, never two at once")
    XCTAssertTrue(scratch.text("stdin.txt").hasSuffix("second question"))
  }

  /// ⟲ Closing the bubble cancels the question in flight, and its CLI ends.
  func testCloseCancels() async throws {
    let claude = try slowClaude("Never shown.", wait: 20)
    let service = CorcAnswerService(engine: .test(help: CorcTestHelp.help, fence: .refusingForTests))
    let task = asking(service, claude, "a question")
    try await waitFor(seconds: 5) { [scratch] in scratch!.exists("pid-1") }
    let pid = try XCTUnwrap(Int32(scratch.text("pid-1").trimmingCharacters(in: .whitespacesAndNewlines)))

    service.cancel()
    let start = Date()
    let answer = await task.value

    XCTAssertEqual(answer, .cancelled)
    XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    XCTAssertFalse(isAlive(pid))
  }

  /// ⟲ Review L1: a cancel that lands after the call's task ended, before `answer` returns, still wins.
  func testACancelAfterTheCallEndedStillWins() async throws {
    final class Box: @unchecked Sendable { var service: CorcAnswerService? }
    let box = Box()
    let service = CorcAnswerService(
      engine: .test(help: CorcTestHelp.help, fence: .refusingForTests), afterCall: { box.service?.cancel() })
    box.service = service
    let answer = await service.answer(
      CorcQuestion("how do i commit")!, accounts: [], counts: CorcFixtures.counts, places: scratch.places)
    XCTAssertEqual(answer, .cancelled)
  }

  /// Cancelling the asking task (the App's own) cancels the call too.
  func testCancellingTheAskingTaskCancels() async throws {
    let claude = try slowClaude("Never shown.", wait: 20)
    let service = CorcAnswerService(engine: .test(help: CorcTestHelp.help, fence: .refusingForTests))
    let task = asking(service, claude, "a question")
    try await waitFor(seconds: 5) { [scratch] in scratch!.exists("pid-1") }

    task.cancel()
    let start = Date()
    let answer = await task.value
    XCTAssertEqual(answer, .cancelled)
    XCTAssertLessThan(Date().timeIntervalSince(start), 5)
  }
}
