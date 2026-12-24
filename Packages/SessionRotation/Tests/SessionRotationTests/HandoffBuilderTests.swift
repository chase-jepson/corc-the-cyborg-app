import Foundation
import XCTest
@testable import SessionRotation

/// S3 #5 — the CommandOS-built handoff (fold B, plan §6): labeled, error records skipped, tool results
/// and subagent records dropped, capped at 24 KB.
final class HandoffBuilderTests: XCTestCase {
  private func prompt(_ text: String) -> TranscriptEntry { TranscriptEntry(kind: .userPrompt, text: text) }
  private func reply(_ text: String) -> TranscriptEntry { TranscriptEntry(kind: .assistantReply, text: text, model: "claude-opus") }

  /// The record Claude writes when the context is full (R-C8 fixture values).
  private let promptTooLong = TranscriptEntry(
    kind: .assistantReply, text: "Prompt is too long", isAPIErrorMessage: true, model: "<synthetic>")

  func testLastThreeRepliesSkipAPIErrorAndSyntheticRecords() {  // Gate FINAL #3
    let synthetic = TranscriptEntry(kind: .assistantReply, text: "No response requested.", model: "<synthetic>")
    let input = HandoffBuilderInput(entries: [
      prompt("Start"), reply("reply one"), reply("reply two"), prompt("Next"), reply("reply three"),
      promptTooLong, synthetic, promptTooLong,
    ])
    let text = CommandOSHandoffBuilder.build(input)
    XCTAssertTrue(text.contains("reply one"))
    XCTAssertTrue(text.contains("reply two"))
    XCTAssertTrue(text.contains("reply three"))
    XCTAssertFalse(text.contains("Prompt is too long"))
    XCTAssertFalse(text.contains("No response requested."))
  }

  func testToolResultsEnvironmentAndSubagentRecordsAreDropped() {
    let input = HandoffBuilderInput(entries: [
      prompt("Start"),
      TranscriptEntry(kind: .toolResult, text: "SECRET FILE BODY"),
      TranscriptEntry(kind: .environment, text: "<environment_context>cwd</environment_context>"),
      TranscriptEntry(kind: .assistantReply, text: "subagent says hi", isSidechain: true, model: "claude-haiku"),
      TranscriptEntry(kind: .userPrompt, text: "subagent task", isSidechain: true),
      reply("main reply"),
    ])
    let text = CommandOSHandoffBuilder.build(input)
    XCTAssertFalse(text.contains("SECRET FILE BODY"))
    XCTAssertFalse(text.contains("environment_context"))
    XCTAssertFalse(text.contains("subagent"))
    XCTAssertTrue(text.contains("main reply"))
  }

  func testHoldsTheLabelFirstPromptRecentPromptsGitAndMessages() {
    let prompts = (1...14).map { prompt("request \($0)") }
    let input = HandoffBuilderInput(
      entries: prompts + [reply("done so far")], gitStatus: " M Sources/a.swift", diffStat: " 1 file changed",
      unconfirmed: [UnconfirmedMessage(id: "7F3A91C2", sender: "codex·personal·sol 1", firstLine: "Check CI")],
      reason: "The session's context is full.")
    let text = CommandOSHandoffBuilder.build(input)
    XCTAssertTrue(text.hasPrefix(CommandOSHandoffBuilder.label))
    XCTAssertTrue(text.contains("First request:\nrequest 1"))
    XCTAssertFalse(text.contains("- request 4\n"))   // only the last 10 recent requests
    XCTAssertTrue(text.contains("- request 5"))
    XCTAssertTrue(text.contains("- request 14"))
    XCTAssertTrue(text.contains(" M Sources/a.swift"))
    XCTAssertTrue(text.contains(" 1 file changed"))
    XCTAssertTrue(text.contains("- 7F3A91C2 from codex·personal·sol 1"))
    XCTAssertFalse(text.contains("Check CI"), "another agent's words never reach the built handoff")
    XCTAssertTrue(text.contains("The session's context is full."))
    XCTAssertEqual(HandoffCapture.status(of: text), .working)
  }

  func testCappedAt24KB() {
    let big = String(repeating: "é", count: 3_000)
    let entries = (1...30).flatMap { [prompt("p\($0) " + big), reply("r\($0) " + big)] }
    let text = CommandOSHandoffBuilder.build(HandoffBuilderInput(entries: entries, gitStatus: String(repeating: "g", count: 9_000)))
    XCTAssertLessThanOrEqual(text.utf8.count, CommandOSHandoffBuilder.capBytes)
    XCTAssertTrue(text.hasPrefix(CommandOSHandoffBuilder.label))
    XCTAssertTrue(text.hasSuffix("STATUS: working"))
    XCTAssertTrue(text.contains("r30 "))   // the newest reply survives the cut
  }

  func testCutOnACharacterBoundaryWhenOneReplyIsStillTooLarge() {
    let wide = String(repeating: "🚀", count: 4_000)  // 4 bytes each
    let input = HandoffBuilderInput(entries: [prompt(wide), reply(wide)], gitStatus: wide, diffStat: wide)
    let text = CommandOSHandoffBuilder.build(input)
    XCTAssertLessThanOrEqual(text.utf8.count, CommandOSHandoffBuilder.capBytes)
    XCTAssertTrue(text.contains("[Corc cut this handoff at 24 KB]"))
    XCTAssertTrue(text.hasSuffix("STATUS: working"))
  }
}
