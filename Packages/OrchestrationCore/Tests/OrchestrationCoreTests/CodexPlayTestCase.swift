@testable import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// A coordinator over `CodexPlay`, for a test class that drives its own ticks.
class CodexPlayTestCase: XCTestCase {
  var folder: URL!
  var play: CodexPlay!
  var coordinator: RotationCoordinator!
  var store: LineageStore!
  let agentID = AgentID()
  var first: AgentRef { AgentRef(agentID: agentID, generation: .first) }
  var second: AgentRef { AgentRef(agentID: agentID, generation: Generation(rawValue: 2)!) }
  /// How long before the test the first session launched: a back-dated record must fall after it.
  var launchedSecondsAgo: TimeInterval { 120 }

  override func setUp() async throws {
    folder = URL(fileURLWithPath: "/private/tmp/commandos-cx8d-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    store = LineageStore(journal: InMemoryEventJournal())
    let start = GenerationStart(
      generation: .first, reason: .launch, account: .codexPersonal, model: "gpt-6-luna", conversation: ConversationID("rollout-1"))
    _ = try await store.append([LineageEvent(at: Date(), change: .generationStarted(start))], onto: .empty, commandID: UUID())
    let watch = RotationTurnWatch()
    play = CodexPlay(folder: folder, watch: watch)
    let environment = RotationEnvironment(
      store: store, arbiter: AgentAutomationArbiter(agent: agentID), control: play, launcher: play, turnEnds: watch,
      archive: CodexPlayArchive(), collector: RotationFakeCLIHarness.NoCollector(), messages: RotationFakeCLIHarness.NoMessages(),
      makeNonce: RotationNonce.make)
    coordinator = RotationCoordinator(agent: agentID, environment: environment)
    await coordinator.load()
    try play.open(first, launchedSecondsAgo: launchedSecondsAgo)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
  }

  /// Ticks until `done`, within a bound, as `RotationService` makes them: the drains' activity, then an observation of the active generation. None while typing is off.
  func tick(until done: @escaping () async -> Bool, within seconds: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line) async {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
      let status = await coordinator.status
      let active = status.phase == .rotated || play.isOpen(second) && status.phase == .nominal ? second : first
      await tick(active)
      if play.isOpen(second) { _ = play.pump(second) }
      if await done() { return }
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    let status = await coordinator.status
    XCTFail("no end in \(seconds) s: \(status)", file: file, line: line)
  }

  func tick(_ active: AgentRef) async {
    for found in play.pump(active) { await coordinator.activity(found, of: active) }
    if play.isTypingOn { await coordinator.observe(play.observation(of: active)) }
  }

  func isRotated() async -> Bool { await coordinator.status.phase == .rotated }

  func hasStopped() async -> Bool { await coordinator.status.lastRollback != nil }
}
