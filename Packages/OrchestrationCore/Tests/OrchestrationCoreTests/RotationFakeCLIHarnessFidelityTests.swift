import AgentSignalsCore
import Foundation
import XCTest
@testable import OrchestrationCore

/// lane-mark11 item 4 (review-mark3 round 4 part 4): the fake CLI plays what the live CLI does, where a guard rests on it.
final class RotationFakeCLIHarnessFidelityTests: XCTestCase {
  private var harness: RotationFakeCLIHarness!

  override func setUpWithError() throws {
    harness = try RotationFakeCLIHarness()
  }

  override func tearDown() {
    harness.close()
  }

  /// The fake `tool_use_id`s a text names, in order.
  private func toolUseIDs(in text: String) throws -> [String] {
    let pattern = try NSRegularExpression(pattern: #"toolu_FAKE[A-Z0-9]+_[0-9]+_[A-Za-z]+_[A-Za-z0-9-]+"#)
    return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
  }

  /// ⟲ (c), mutant "toolu_FAKE_<tool>_<prompt>": two Bash calls of one prompt, written with no id, get one id each, and each `PostToolUse` takes its own call's, oldest first.
  func testEachFakeCallHasItsOwnID() throws {
    let call: [String: Any] = ["tool_name": "Bash", "prompt_id": "p9"]
    let lines = try ["PreToolUse", "PreToolUse", "PostToolUse", "PostToolUse"].map { event in
      try harness.hook(call.merging(["hook_event_name": event]) { $1 }, generation: 1)
    }
    let ids = try lines.map { try XCTUnwrap(try toolUseIDs(in: $0).first, $0) }
    XCTAssertNotEqual(ids[0], ids[1], "two calls share an id")
    XCTAssertEqual(ids[2], ids[0], "the first call's end")
    XCTAssertEqual(ids[3], ids[1], "the second call's end")
  }

  /// ⟲ (c) on a live fake, mutant "no Enter in the id": the Bash call the fake writes around every Enter's job (`<name>-tool-pre.lines`, `<name>-tool-post.lines`, written once)
  /// names a new call at each Enter, and each turn's windows hold its own call.
  func testTheFakesCallAtEachEnterHasItsOwnID() async throws {
    try harness.write(try harness.startLines(generation: 1), to: "a-start.lines")
    for enter in 1...2 {
      try harness.write(
        try harness.hook(["hook_event_name": "UserPromptSubmit", "prompt_id": "p\(enter + 1)", "prompt": "run job \(enter)"], generation: 1), to: "a-enter\(enter).lines")
      try harness.write("exec /bin/sleep 20", to: "a-enter\(enter).spawn")
      try harness.write(
        try harness.hook(["hook_event_name": "Stop", "prompt_id": "p\(enter + 1)", "last_assistant_message": "Done.", "background_tasks": []], generation: 1),
        to: "a-enter\(enter)-reply.lines")
    }
    try await harness.startPredecessor()
    harness.makeCoordinator()
    let predecessor = try XCTUnwrap(harness.pane(of: harness.predecessor))
    for enter in 1...2 {
      try predecessor.pane.write(Data("run job \(enter)\r".utf8))
      let isOver = await harness.tick(
        until: {
          let turns = await self.harness.turns(of: predecessor.pane)
          return turns.windows.count >= enter + 1 && !turns.isOpen
        }, within: 15)
      XCTAssertTrue(isOver, "turn \(enter) never ended")
    }

    let ids = try toolUseIDs(in: harness.read("a.jsonl"))
    XCTAssertEqual(ids.count, 4, "\(ids)")
    XCTAssertEqual(Set(ids).count, 2, "\(ids)")
    XCTAssertEqual(ids[0], ids[1], "Enter 1's call pairs")
    XCTAssertEqual(ids[2], ids[3], "Enter 2's call pairs")
    XCTAssertTrue(ids[0].hasPrefix("toolu_FAKE1_"), ids[0])
    XCTAssertTrue(ids[2].hasPrefix("toolu_FAKE2_"), ids[2])
    let turns = await harness.turns(of: predecessor.pane)
    XCTAssertEqual(turns.windows.suffix(2).map(\.toolCalls.count), [1, 1], "\(turns.windows)")
  }
}
