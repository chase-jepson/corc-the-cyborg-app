@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import XCTest
@testable import OrchestrationCore
@testable import SessionRotation

/// CX8g, finding 2 of the second on-screen run (docs/evidence/codex-live-cx8f-2026-11-05.md), through `CodexPlay`, with the real reader and the real wait: a pane narrow enough that the banner's
/// buttons wrap resizes as the run begins, and the first look read a dialog. 9 of 9. A retry worked, but both counted as starts: about 1 rotation an hour, then a hold with no click offered. No real turn.
final class CodexWrappingPaneTests: CodexPlayTestCase {
  /// 90 %: past the forced mark.
  private let tokensPastTheMarks = 232_560

  override func setUp() async throws {
    try await super.setUp()
    play.readsItsScreen = true
    try play.turn(first, tokens: 40_000, reply: "M0-DONE", at: Date().addingTimeInterval(-30))
    _ = play.pump(first)
  }

  private func activeRef() async -> AgentRef {
    let generation = await store.load().lineage?.activeGeneration ?? .first
    return AgentRef(agentID: agentID, generation: generation)
  }

  private func starts() async -> Int { await coordinator.guards.startsInLastHour(before: Date()) }

  /// Ticks the active session until `done`, within a bound.
  private func tickActive(until done: @escaping () async -> Bool, within seconds: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      let active = await activeRef()
      await tick(active)
      // The fresh session a run started, as `RotationService`'s poll reads it.
      let next = AgentRef(agentID: agentID, generation: Generation(rawValue: active.generation.rawValue + 1)!)
      if play.isOpen(next) { _ = play.pump(next) }
      if await done() { return }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    let status = await coordinator.status
    XCTFail("no end in \(seconds) s: \(status)", file: file, line: line)
  }

  private func isOn(_ generation: UInt64) async -> Bool {
    let run = await coordinator.status.phase
    let active = await store.load().lineage?.activeGeneration?.rawValue
    return active == generation && (run == .rotated || run == .nominal)
  }

  /// ⟲ Mutants: no rule at the reader, no wait in the runner. An automatic rotation on a wrapping pane: no false try, no rollback, one start.
  func testAnAutomaticRotationOnAWrappingPaneSpendsOneStart() async throws {
    play.wrapsItsBanner = true
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: isRotated)
    let status = await coordinator.status
    XCTAssertNil(status.lastRollback)
    XCTAssertEqual(play.heldWrites, [], "no false first try")
    XCTAssertEqual(play.typed(into: first).count, 1, "one handoff request")
    let spent = await starts()
    XCTAssertEqual(spent, 1)
  }

  /// ⟲ Three rotations in an hour reach the cap by three real ones, on a wrapping pane, and only then: the fourth holds in the cap's words.
  func testThreeRealRotationsReachTheCap() async throws {
    play.wrapsItsBanner = true
    for generation in UInt64(2)...4 {
      let active = await activeRef()
      try play.turn(active, tokens: tokensPastTheMarks, reply: "M\(generation)-DONE")
      await tickActive(until: { await self.isOn(generation) })
      let next = await activeRef()
      XCTAssertEqual(next.generation.rawValue, generation)
      XCTAssertEqual(play.heldWrites, [], "generation \(generation)")
      // Continue's own turn, and its settle, before the next one comes due.
      try await Task.sleep(nanoseconds: 800_000_000)
      await tick(next)
    }
    let spent = await starts()
    XCTAssertEqual(spent, 3)
    let last = await activeRef()
    try play.turn(last, tokens: tokensPastTheMarks, reply: "M5-DONE")
    await tick(last)
    let status = await coordinator.status
    XCTAssertEqual(status.wait, .hourlyLimit)
  }

  /// ⟲ Mutant: a false try counts. The redraw comes late, past the whole wait: the look reads a dialog and the try holds, in those words. That costs no start, and the next try spends the only one.
  func testAFalseTryIsNoStart() async throws {
    play.redrawWindow = 2
    play.bannerChangesBeforeTheNextLook(first)
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    await tick(until: { !self.play.heldWrites.isEmpty })
    XCTAssertEqual(play.heldWrites, [InjectionHold.codexScreenUnclear(.inputBoxHidden).text])
    _ = await coordinator.waitForRun()
    let afterTheFalseTry = await starts()
    XCTAssertEqual(afterTheFalseTry, 0)
    await tick(until: isRotated)
    let spent = await starts()
    XCTAssertEqual(spent, 1)
    let failures = await coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 0)
  }

  /// ⟲ Mutant: a hold while settling counts as a held write. The size keeps moving: nothing is typed, in its own words, and it never reaches a rollback that counts, however many tries.
  func testASizeThatKeepsMovingNeverReachesARollbackThatCounts() async throws {
    play.sizeKeepsChanging = true
    try play.turn(first, tokens: tokensPastTheMarks, reply: "M2-DONE")
    _ = play.pump(first)
    for _ in 0..<2 {
      await coordinator.observe(play.observation(of: first, owner: .rotateNow))
      _ = await coordinator.waitForRun()
    }
    XCTAssertTrue(play.typed(into: first).isEmpty)
    XCTAssertTrue(play.launches.isEmpty)
    let spent = await starts()
    XCTAssertEqual(spent, 0)
    let held = await coordinator.heldRequestWrites
    XCTAssertEqual(held, 0)
    let failures = await coordinator.guards.consecutiveFailures
    XCTAssertEqual(failures, 0)
    play.sizeKeepsChanging = false
    await tick(until: isRotated)
  }
}
