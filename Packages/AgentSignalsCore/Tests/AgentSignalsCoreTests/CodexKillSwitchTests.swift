import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// I4, CX7: Settings ▸ Automation's "Type into Codex sessions" is the live kill switch. `PaneInjector` reads the gate at each of a
/// write's drains, so turning it off stops every Codex write at its next check, wherever the write was going: a message, the
/// rotation's handoff request, a Hand Off's first message. On the fake Codex: no real CLI, no model call.
final class CodexKillSwitchTests: XCTestCase {
  private static let off = SignalSupport(isCodexWriteEnabled: false).writeGate(provider: .codex, version: "0.164.0")
  private static let offWords = InjectionHold.writesPaused(.providerWritesOff(.codex)).text
  private static let enter = Data([0x0D])

  private func readyPane() async throws -> FakeCodexPane {
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(2)
    return pane
  }

  private func run(_ write: AutomationWrite, _ pane: FakeCodexPane) async -> AutomationWriteOutcome {
    await pane.runner().run(write, into: pane, writeAhead: KillSwitchWriteAhead())
  }

  private func write(_ kind: WriteKind) throws -> AutomationWrite {
    kind == .handoffRequest ? try lineWrite(kind: kind) : try messageWrite(kind: kind)
  }

  /// ⟲ The toggle off gives the next verdict of every kind a hold, with its words, and not one byte. Deliver Now and the limit's
  /// continue too. The words name the setting.
  func testTheToggleOffHoldsTheNextVerdictOfEveryKind() async throws {
    XCTAssertEqual(Self.offWords, "Type into Codex sessions is off in Settings ▸ Automation.")
    for kind in WriteKind.allCases {
      let pane = try await readyPane()
      await pane.set { $0.gate = Self.off }
      let outcome = await run(try write(kind), pane)
      XCTAssertEqual(outcome, .notWritten(Self.offWords), "\(kind)")
      let writes = await pane.writes
      XCTAssertEqual(writes, [], "\(kind)")
    }
  }

  /// ⟲ The toggle off past a write's first byte: no further byte, no Enter, and the write ends `uncertain`: Corc can't say what the
  /// box holds now. The breaker opens as for any miss past the first byte.
  func testTheToggleOffPastTheFirstByteEndsUncertainWithNoEnter() async throws {
    let pane = try await readyPane()
    await pane.set { $0.gateOnceWritten = Self.off }
    let outcome = await run(try messageWrite(), pane)
    guard case .uncertain(_, let enterSent, _) = outcome else { return XCTFail("\(outcome)") }
    XCTAssertFalse(enterSent)
    let writes = await pane.writes
    XCTAssertFalse(writes.isEmpty, "the first byte went in")
    XCTAssertFalse(writes.contains(Self.enter))
  }

  /// ⟲ Mid-rotation: the handoff request, the one write a rotation hold lets through, stops at the toggle like any other.
  func testTheToggleOffStopsTheRotationsHandoffRequest() async throws {
    let pane = try await readyPane()
    await pane.set {
      $0.isRotationHold = true
      $0.gate = Self.off
    }
    let outcome = await run(try lineWrite(), pane)
    XCTAssertEqual(outcome, .notWritten(Self.offWords))
    let writes = await pane.writes
    XCTAssertEqual(writes, [])
  }

  /// ⟲ Mid-rotation, past the first byte: the handoff request has no Enter either.
  func testTheToggleOffMidHandoffRequestHasNoEnter() async throws {
    let pane = try await readyPane()
    await pane.set {
      $0.isRotationHold = true
      $0.gateOnceWritten = Self.off
    }
    let outcome = await run(try lineWrite(), pane)
    guard case .uncertain = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertFalse(writes.contains(Self.enter))
  }

  /// ⟲ Mid-Hand Off: a Hand Off's successor gets its "Continue" and its messages by the same injector, so they stop too.
  func testTheToggleOffStopsAHandOffsWritesIntoTheSuccessor() async throws {
    for kind in [WriteKind.continuePrompt, .message] {
      let pane = try await readyPane()
      await pane.set { $0.gate = Self.off }
      let outcome = await run(try write(kind), pane)
      XCTAssertEqual(outcome, .notWritten(Self.offWords), "\(kind)")
    }
  }

  /// ⟲ It is a switch: on again, the next write goes in, with no Relaunch, for a pane launched with it on.
  func testTheToggleOnAgainLetsTheNextWriteIn() async throws {
    let pane = try await readyPane()
    await pane.set { $0.gate = Self.off }
    _ = await run(try messageWrite(), pane)
    await pane.set { $0.gate = .allowed }
    let outcome = await run(try messageWrite(), pane)
    guard case .recorded = outcome else { return XCTFail("\(outcome)") }
    let writes = await pane.writes
    XCTAssertTrue(writes.contains(Self.enter))
  }
}

private struct KillSwitchWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
