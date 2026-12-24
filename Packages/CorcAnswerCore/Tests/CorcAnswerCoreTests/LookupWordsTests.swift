import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import CorcAnswerCore

/// Review SHOULD-2: the local lookup's words say the real reason, and never promise Help pages it does
/// not show.
final class LookupWordsTests: XCTestCase {
  /// ⟲ Each reason's words, with topics and with none, verbatim.
  func testEachReasonsWords() {
    let cases: [(CorcLookupReason, [String], [String])] = [
      (.noModel, ["No model is signed in. These Help pages match:", "Sign in to Claude or Codex for typed answers."],
       ["No model is signed in.", "Sign in to Claude or Codex for typed answers."]),
      (.atLimit, ["Every signed-in account is at its usage limit. These Help pages match:"], ["Every signed-in account is at its usage limit."]),
      (.codexNotChecked, ["I can't use this Codex version yet. These Help pages match:"], ["I can't use this Codex version yet."]),
      (.codexOff, ["I can't use Codex for answers yet. These Help pages match:"], ["I can't use Codex for answers yet."]),
    ]
    for (reason, withTopics, withNone) in cases {
      XCTAssertEqual(CorcAnswer.helpPages(reason, topicIDs: ["git"]).words, withTopics, "\(reason)")
      XCTAssertEqual(CorcAnswer.helpPages(reason, topicIDs: []).words, withNone, "\(reason)")
    }
  }

  /// End to end: every ready account at its own limit gets the limit words and no sign-in line; a
  /// question that matches no Help word gets no "These Help pages match:".
  func testTheEngineSaysTheRealReason() async throws {
    let engine = CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests)
    let places = CorcPlaces(
      dataFolder: URL(fileURLWithPath: "/private/tmp/corc-k1-unused"), homeFolder: URL(fileURLWithPath: "/private/tmp"),
      openProjectFolders: [], defaultClaudeConfigHome: nil, baseEnvironment: [:])
    let full = CorcAccount(
      subscription: Subscription(provider: .claude, workspace: .personal), executablePath: "/private/tmp/corc-k1-none/claude",
      configHome: "/private/tmp/corc-k1-none/home", readiness: .ready, limit: .atLimit)

    let limited = await engine.answer(
      CorcQuestion("how do i commit my changes")!, accounts: [full], counts: CorcFixtures.counts, places: places,
      control: .init())
    XCTAssertEqual(limited, .helpPages(.atLimit, topicIDs: CorcTestHelp.help.lookupTopics("how do i commit my changes")))
    XCTAssertEqual(limited.words, ["Every signed-in account is at its usage limit. These Help pages match:"])

    let nothing = await engine.answer(
      CorcQuestion("zzqx qqzv")!, accounts: [], counts: CorcFixtures.counts, places: places, control: .init())
    XCTAssertEqual(nothing, .helpPages(.noModel, topicIDs: []))
    XCTAssertEqual(nothing.words, ["No model is signed in.", "Sign in to Claude or Codex for typed answers."])
  }
}
