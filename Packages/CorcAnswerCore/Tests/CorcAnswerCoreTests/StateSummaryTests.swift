import CommandOSShell
import Foundation
import SessionAllocation
import XCTest

@testable import CorcAnswerCore
@_spi(CorcAnswer) @testable import PlaybookRunner

/// Item 9 (plan §4.5 "Grounding"): the state summary is built only from typed counts and states;
/// planted names, paths, UUIDs, emails, message bodies and handoff text never reach a model, on either
/// leg; the App's pane names go into the answer only after the reply.
final class StateSummaryTests: XCTestCase {
  private var scratch: CorcScratch!

  override func setUpWithError() throws {
    scratch = try CorcScratch()
  }

  override func tearDownWithError() throws {
    scratch.finish()
  }

  /// The summary, word for word (model-facing): counts, states and neutral pane tokens only.
  func testTheSummaryIsCountsAndStates() {
    XCTAssertEqual(
      CorcStateSummary.text(CorcFixtures.counts),
      """
      Agent panes: 3. 1 working (pane 1); 1 waiting for you (pane 2); 1 idle (pane 3); 0 ended; 1 at a usage limit (pane 3); 1 near full (pane 2).
      Open asks: 1 context full, 1 waiting pane.
      Usage: Claude personal 5-hour 42 %, weekly 61 %.
      Readiness: Claude ready; Codex signed out.
      Settings: rotation ask first; at a usage limit, wait and resume; messages between agents on; waiting alerts on; usage on.
      """)
  }

  /// ⟲ The summary's one input holds no text: every value in it, all the way down, is a number, a
  /// Boolean, an enum case or a collection of those — so no name, path, id or body can be put in it.
  func testTheCountsHoldNoText() {
    var found: [String] = []
    func walk(_ value: Any, _ path: String) {
      switch value {
      case is String, is Substring, is Character, is URL, is UUID, is Data:
        found.append(path)
        return
      default:
        break
      }
      for child in Mirror(reflecting: value).children {
        walk(child.value, path + "." + (child.label ?? "?"))
      }
    }
    walk(CorcFixtures.counts, "counts")
    XCTAssertEqual(found, [])
  }

  /// ⟲ Claude leg: the planted strings in the places, the accounts and the environment never reach
  /// the message on stdin or the system prompt.
  func testPlantedNamesNeverReachClaude() async throws {
    let claude = try scratch.fakeClaude(try CorcFixtures.claudeAnswer("pane 2 is waiting.\nHelp: sessions"))
    let answer = await CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests).answer(
      CorcQuestion("which pane is waiting")!, accounts: [scratch.claudeAccount(claude)], counts: CorcFixtures.counts,
      places: scratch.places, control: .init())

    guard case .answered = answer else { return XCTFail("\(answer)") }
    let sent = scratch.text("stdin.txt") + "\n" + (scratch.calls.first ?? []).joined(separator: "\n")
    XCTAssertTrue(sent.contains("pane 2"))
    for planted in CorcScratch.planted {
      XCTAssertFalse(sent.contains(planted), planted)
    }
    XCTAssertFalse(sent.contains(scratch.root.path), "a scratch path reached the prompt")
  }

  /// ⟲ Codex leg: the same, on stdin (its rules lead it).
  func testPlantedNamesNeverReachCodex() async throws {
    let codex = try scratch.fakeCodex(
      lines: CorcFixtures.codexOpening + [try CorcFixtures.codexMessage("pane 2 is waiting.\nHelp: sessions"), CorcFixtures.codexCompleted])
    let answer = await CorcAnswerEngine.test(help: CorcTestHelp.help).answer(
      CorcQuestion("which pane is waiting")!, accounts: [scratch.codexAccount(codex)], counts: CorcFixtures.counts,
      places: scratch.places, control: .init())

    guard case .answered = answer else { return XCTFail("\(answer)") }
    let sent = scratch.text("stdin.txt")
    XCTAssertTrue(sent.contains("pane 2"))
    for planted in CorcScratch.planted {
      XCTAssertFalse(sent.contains(planted), planted)
    }
    XCTAssertFalse(sent.contains(scratch.root.path), "a scratch path reached the prompt")
  }

  /// ⟲ The local-name swap comes after the reply only: the answer keeps the neutral token, and the App's
  /// swap writes the name the voice guide's way.
  func testTheNameSwapIsAfterTheReplyOnly() async throws {
    let claude = try scratch.fakeClaude(try CorcFixtures.claudeAnswer("Pane 2 is waiting. pane 12 is fine.\nHelp: sessions"))
    let answer = await CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests).answer(
      CorcQuestion("which pane is waiting")!, accounts: [scratch.claudeAccount(claude)], counts: CorcFixtures.counts,
      places: scratch.places, control: .init())

    guard case .answered(let reply, _) = answer else { return XCTFail("\(answer)") }
    XCTAssertEqual(reply.text, "Pane 2 is waiting. pane 12 is fine.")
    XCTAssertEqual(
      CorcPaneNames.swapped(reply.text, names: [2: "api", 12: "web\u{7}"]), #"Pane "api" is waiting. pane "web" is fine."#)
    XCTAssertEqual(CorcPaneNames.swapped("pane 3 and spane 2", names: [2: "api"]), "pane 3 and spane 2")
    XCTAssertFalse(scratch.text("stdin.txt").contains("\"api\""))
  }
}
