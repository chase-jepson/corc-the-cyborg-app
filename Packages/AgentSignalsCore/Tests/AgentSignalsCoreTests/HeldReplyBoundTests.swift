import XCTest
@testable import AgentSignalsCore

/// review-cxw L3: a whole Codex reply (up to 4 MB) is read by the rotation's capture alone. The state
/// machine lives as long as its pane and holds 64 recent signals and the ready turn end; it keeps a
/// bounded head of each reply, not the text.
final class HeldReplyBoundTests: XCTestCase {
  private static let fourMegabytes = String(repeating: "x", count: 4 * 1024 * 1024)

  private func codexEnd(_ reply: String, markers: [String] = []) -> AgentSignal.Kind {
    .turnEnded(TurnEnd(turnID: "t", replyHead: reply, replyLength: reply.utf8.count, replyMarkers: markers))
  }

  private func heldReplyBytes(_ machine: AgentInputStateMachine) -> Int {
    machine.recentSignals.reduce(0) { total, signal in
      guard case .turnEnded(let end) = signal.kind else { return total }
      return total + (end.replyHead?.utf8.count ?? 0)
    }
  }

  /// ⟲ 64 replies of 4 MB: the recent signals hold 64 heads, never 64 whole replies.
  func testSixtyFourWholeRepliesLeaveOnlyHeadsInTheRecentSignals() {
    var machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    for index in 0..<AgentInputStateMachine.recentSignalLimit {
      machine = machine.applying(signal(codexEnd(Self.fourMegabytes), at: Double(index)))
    }

    XCTAssertEqual(machine.recentSignals.count, AgentInputStateMachine.recentSignalLimit)
    XCTAssertLessThanOrEqual(heldReplyBytes(machine), AgentInputStateMachine.recentSignalLimit * TurnEnd.heldReplyBytes)
  }

  /// ⟲ The `.ready` turn end keeps a head too, and everything else a reader looks at: whether there is a
  /// reply, the whole reply's length, its markers, and the turn.
  func testTheReadyTurnEndKeepsAHeadAndEverythingElse() throws {
    let marked = "0123456789abcdef"
    var machine = AgentInputStateMachine(subscription: .codexPersonal, generation: 1)
    machine = machine.applying(signal(codexEnd(Self.fourMegabytes, markers: [marked]), at: 1))

    let end = try XCTUnwrap(machine.lastTurnEnd)
    XCTAssertEqual(end.replyHead?.utf8.count, TurnEnd.heldReplyBytes)
    XCTAssertEqual(end.replyLength, Self.fourMegabytes.utf8.count)
    XCTAssertEqual(end.replyMarkers, [marked])
    XCTAssertEqual(end.turnID, "t")
  }

  /// A short reply and a missing reply pass through untouched, and the cut never splits a character.
  func testShortAndMissingRepliesAreUntouchedAndTheCutKeepsWholeCharacters() throws {
    XCTAssertEqual(TurnEnd(replyHead: "ok", replyLength: 2).holdingBoundedReply().replyHead, "ok")
    XCTAssertNil(TurnEnd(turnID: "t").holdingBoundedReply().replyHead)
    let wide = String(repeating: "é", count: TurnEnd.heldReplyBytes)  // two bytes each
    let cut = try XCTUnwrap(TurnEnd(replyHead: wide, replyLength: wide.utf8.count).holdingBoundedReply().replyHead)
    XCTAssertEqual(cut.utf8.count, TurnEnd.heldReplyBytes)
    XCTAssertTrue(cut.allSatisfy { $0 == "é" })
  }
}
