import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// lane-cl2: a successor's first turn — its kickoff, whose reply carries the readiness nonce — is read the
/// way the handoff request's turn is (V1i N(b)). A `Stop` after another `UserPromptSubmit` or a turn Claude
/// started on its own, or with a prompt folded in anywhere, may answer that other prompt: it is no
/// readiness reply, and the transcript's turn, which knows what it took in, decides. One that took a
/// prompt in is refused for good (lane-cl3a): that turn is over, so the run rolls back at once
/// (`.tookInAnotherPrompt`) instead of waiting out the readiness deadline.
final class SuccessorFirstTurnTests: XCTestCase {
  private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  private let ready = "CORC-READY ab12cd34ef567890"

  private func event(_ kind: AgentSignal.Kind, at seconds: TimeInterval) -> PaneSignalEvent {
    .signal(AgentSignal(generation: 2, at: Self.t0.addingTimeInterval(seconds), kind: kind))
  }

  private var kickoff: PaneSignalEvent { event(.promptSubmitted(promptID: "kick", markers: []), at: 0) }

  private func stop(_ reply: String) -> PaneSignalEvent {
    event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "kick", replyHead: reply, replyLength: reply.utf8.count)), at: 6)
  }

  private func transcript(absorbing: Bool) throws -> PaneSignalEvent {
    .turn(try RotationSignalsTests.claudeTurn(prompt: "kickoff", promptID: "kick", reply: ready, absorbing: absorbing))
  }

  /// ⟲ A prompt folded into the kickoff turn, its record read before or after the `Stop`: that `Stop` is
  /// no readiness reply, and it waits for the transcript's turn. That turn took the prompt in: refused for
  /// good, at once.
  func testAStopWhoseTurnTookInAPromptIsNoReadinessReply() throws {
    let absorbed = event(.promptAbsorbed(isAutomatic: false), at: 3)
    for events in [[kickoff, absorbed, stop(ready)], [kickoff, stop(ready), absorbed]] {
      let history = RotationTurnHistory().adding(events)
      XCTAssertNil(history.end(of: .first), "\(events)")
      XCTAssertEqual(
        history.adding([try transcript(absorbing: true)]).end(of: .first), .tookInAnotherPrompt, "\(events)")
    }
  }

  /// ⟲ Another `UserPromptSubmit`, or a turn Claude started on its own, before the kickoff's `Stop`: the
  /// `Stop` may answer it. The transcript's kickoff turn, which took nothing in, is the reply.
  func testAStopAfterAnotherPromptIsNoReadinessReply() throws {
    let others = [
      event(.promptSubmitted(promptID: "p1", markers: []), at: 2),
      event(.automaticPrompt(promptID: "p-tn"), at: 2),
      event(.automaticPromptRecorded(promptID: "p-tn"), at: 2),
    ]
    for other in others {
      let history = RotationTurnHistory().adding([kickoff, other, stop("an answer to another prompt")])
      XCTAssertNil(history.end(of: .first), "\(other)")
      XCTAssertEqual(history.adding([try transcript(absorbing: false)]).end(of: .first), .finished(ready), "\(other)")
    }
  }

  /// ⟲ Another prompt's `Stop` before the kickoff's — its `UserPromptSubmit` went unread — is never the
  /// reply, and the kickoff's own `Stop` after it may answer that prompt too: the transcript decides.
  func testAnotherPromptsStopIsNoReadinessReply() throws {
    let other = event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "p1", replyHead: "other", replyLength: 5)), at: 4)
    let history = RotationTurnHistory().adding([kickoff, other, stop(ready)])
    XCTAssertNil(history.end(of: .first))
    XCTAssertEqual(history.adding([try transcript(absorbing: false)]).end(of: .first), .finished(ready))
  }

  /// ⟲ A transcript turn that took a prompt in is refused even when it is read before any `Stop` (its line
  /// late or lost): it is read at the turn's `turn_duration`, so that turn is over.
  func testATranscriptTurnThatTookInAPromptIsNoReadinessReply() throws {
    XCTAssertEqual(RotationTurnHistory().adding([kickoff, try transcript(absorbing: true)]).end(of: .first), .tookInAnotherPrompt)
    let history = RotationTurnHistory().adding([kickoff, try transcript(absorbing: true), stop(ready)])
    XCTAssertEqual(history.end(of: .first), .tookInAnotherPrompt)
  }

  /// ⟲ A folded-in prompt's record with no time of its own still tells the capture: the `Stop` waits for the
  /// transcript's turn (review-cl1b final INFO).
  func testAnUntimedFoldedInPromptRecordStillRefusesTheStop() throws {
    let untimed = event(.promptAbsorbed(isAutomatic: true, isStamped: false), at: 3)
    XCTAssertNil(RotationTurnHistory().adding([kickoff, untimed, stop(ready)]).end(of: .first))
  }

  /// ⟲ The waiting readiness check hears the refusal as soon as the transcript's turn is fed: no deadline.
  /// The wait is bounded, so a watch that never answers fails here by name instead of hanging the run.
  func testTheWaitingReadinessCheckHearsTheRefusalAtOnce() async throws {
    let agent = AgentRef(agentID: AgentID(), generation: Generation(rawValue: 2)!)
    let watch = RotationTurnWatch()
    watch.feed([kickoff, event(.promptAbsorbed(isAutomatic: true), at: 3), stop(ready)], of: agent)
    let waiting = Task { try await watch.turnEnd(of: agent, .first) }
    try await Task.sleep(nanoseconds: 50_000_000)

    watch.feed([try transcript(absorbing: true)], of: agent)

    let end = await Self.answer(of: waiting, within: 5)
    XCTAssertEqual(end, .tookInAnotherPrompt, "the waiting readiness check never heard the refusal")
  }

  /// `waiting`'s answer, or nil after `seconds`: it is then cancelled, and the watch ends a cancelled wait
  /// at once.
  private static func answer(
    of waiting: Task<SessionRotation.TurnEnd, Error>, within seconds: Double
  ) async -> SessionRotation.TurnEnd? {
    let timer = Task {
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      waiting.cancel()
    }
    defer { timer.cancel() }
    return try? await waiting.value
  }

  /// The handoff request's turn is unchanged: one that took a prompt in is no handoff, and A9, which hears
  /// that prompt, rolls the run back; the capture answers nothing.
  func testAnAbsorbingRequestTurnStillAnswersNothing() throws {
    let nonce = "0123456789abcdef"
    let request = event(.promptSubmitted(promptID: "req", markers: [nonce]), at: 0)
    let turn = PaneSignalEvent.turn(
      try RotationSignalsTests.claudeTurn(prompt: "rotation \(nonce)", promptID: "req", reply: "the handoff", absorbing: true))
    XCTAssertNil(RotationTurnHistory().adding([request, turn]).end(of: .promptHolding(nonce)))
  }

  /// The kickoff turn that took nothing in still ends at its `Stop`, its own transcript prompt record (no
  /// prompt id) changing nothing; a cut reply still waits for the transcript's turn.
  func testAKickoffTurnThatTookNothingInEndsAsAlways() throws {
    let record = event(.promptRecorded(markers: []), at: 1)
    XCTAssertEqual(RotationTurnHistory().adding([kickoff, record, stop(ready)]).end(of: .first), .finished(ready))
    let cut = RotationTurnHistory().adding([
      kickoff,
      event(.turnEnded(AgentSignalsCore.TurnEnd(promptID: "kick", replyHead: "COMMANDOS", replyLength: 32)), at: 6),
    ])
    XCTAssertNil(cut.end(of: .first))
    XCTAssertEqual(cut.adding([try transcript(absorbing: false)]).end(of: .first), .finished(ready))
  }
}
