import AgentStateCore
import CommandOSShell
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import XCTest

/// The sheet's normal follow path: a saved predecessor can outlive its 60-second fast reread cap.
@MainActor
final class HistoryResumeFollowTests: XCTestCase {
  private let pane = UUID()
  private let at = Date(timeIntervalSince1970: 1_800_000_000)

  func testLongOpenHistoryUpdatesRowAndResumeAfterTheFastCap() async throws {
    let me = try XCTUnwrap(ProcessStartIdentity.read(pid: getpid()))
    let process = AgentProcessIdentity(pid: me.pid, startMicroseconds: me.startMicroseconds)
    let fixture = Fixture(lineage: try lineage(process: process), process: process, exitAt: 75)

    await HistoryResume.follow(
      pane: pane, reload: { _ in await fixture.reload() }, isCurrent: { true },
      sleep: { try await fixture.sleep($0) }, processRuns: { fixture.probe($0) })

    XCTAssertEqual(fixture.reloadTimes, Array(stride(from: 0, through: 60, by: 2)) + [80])
    XCTAssertEqual(fixture.sleeps, Array(repeating: .seconds(2), count: 30) + [.seconds(10), .seconds(10)])
    XCTAssertEqual(fixture.probes, [process, process])
    XCTAssertEqual(fixture.rendered.first?.state, "Replaced; still ending")
    XCTAssertEqual(fixture.rendered.first?.button, .unavailable(HistoryResume.stillEnding))
    XCTAssertEqual(fixture.rendered.last?.state, "Ended")
    XCTAssertEqual(fixture.rendered.last?.button, .available)
  }

  func testUnknownProcessKeepsStillEndingWithoutTailPolling() async throws {
    let fixture = Fixture(lineage: try lineage(process: nil), process: nil, exitAt: 0)

    await HistoryResume.follow(
      pane: pane, reload: { _ in await fixture.reload() }, isCurrent: { true },
      sleep: { try await fixture.sleep($0) }, processRuns: { fixture.probe($0) })

    XCTAssertEqual(fixture.reloadTimes, Array(stride(from: 0, through: 60, by: 2)))
    XCTAssertEqual(fixture.sleeps, Array(repeating: .seconds(2), count: 30))
    XCTAssertTrue(fixture.probes.isEmpty)
    XCTAssertEqual(fixture.rendered.last?.state, "Replaced; still ending")
    XCTAssertEqual(fixture.rendered.last?.button, .unavailable(HistoryResume.stillEnding))
  }

  func testLiveIdentityNeverCausesAnotherFullRead() async throws {
    let me = try XCTUnwrap(ProcessStartIdentity.read(pid: getpid()))
    let process = AgentProcessIdentity(pid: me.pid, startMicroseconds: me.startMicroseconds)
    let fixture = Fixture(lineage: try lineage(process: process), process: process, exitAt: .max)

    await HistoryResume.follow(
      pane: pane, reload: { _ in await fixture.reload() }, isCurrent: { true },
      sleep: { interval in
        try await fixture.sleep(interval)
        if fixture.now == 100 { throw Stop() }
      }, processRuns: { fixture.probe($0) })

    XCTAssertEqual(fixture.reloadTimes, Array(stride(from: 0, through: 60, by: 2)))
    XCTAssertEqual(fixture.probes, Array(repeating: process, count: 3))
    XCTAssertEqual(fixture.rendered.last?.button, .unavailable(HistoryResume.stillEnding))
  }

  func testCancelledTaskAndChangedPaneCannotReloadAfterSleep() async throws {
    let me = try XCTUnwrap(ProcessStartIdentity.read(pid: getpid()))
    let process = AgentProcessIdentity(pid: me.pid, startMicroseconds: me.startMicroseconds)
    let cancelled = Fixture(lineage: try lineage(process: process), process: process, exitAt: .max)
    let cancelledTask = Task {
      await HistoryResume.follow(
        pane: pane, reload: { _ in await cancelled.reload() }, isCurrent: { true },
        sleep: { interval in
          try await cancelled.sleep(interval)
          withUnsafeCurrentTask { $0?.cancel() }
        }, processRuns: { cancelled.probe($0) })
    }
    await cancelledTask.value
    XCTAssertEqual(cancelled.reloadTimes, [0])
    XCTAssertTrue(cancelled.probes.isEmpty)

    let changed = Fixture(lineage: try lineage(process: process), process: process, exitAt: .max)
    var current = true
    await HistoryResume.follow(
      pane: pane, reload: { _ in await changed.reload() }, isCurrent: { current },
      sleep: { interval in
        try await changed.sleep(interval)
        current = false
      }, processRuns: { changed.probe($0) })
    XCTAssertEqual(changed.reloadTimes, [0])
    XCTAssertTrue(changed.probes.isEmpty)
  }

  private func lineage(process: AgentProcessIdentity?) throws -> AgentLineage {
    let old = GenerationStart(
      generation: .first, reason: .launch, account: .claudePersonal, model: "opus",
      conversation: ConversationID("old"))
    let new = GenerationStart(
      generation: Generation(rawValue: 2)!, reason: .rotation, account: .claudePersonal, model: "opus",
      conversation: ConversationID("new"))
    var changes: [LineageChange] = [.generationStarted(old)]
    if let process { changes.append(.processAttached(.first, process)) }
    changes += [
      .rotationPhase(phase: "reason.context", successor: nil), .generationStarted(new),
      .cutoverWon(from: .first, to: new.generation, conversation: ConversationID("new")!),
    ]
    return try changes.reduce(.empty) { try $0.applying(LineageEvent(at: at, change: $1)) }
  }

  private struct Stop: Error {}

  @MainActor
  private final class Fixture {
    let lineage: AgentLineage
    let process: AgentProcessIdentity?
    let exitAt: Int
    var now = 0
    var reloadTimes: [Int] = []
    var sleeps: [Duration] = []
    var probes: [AgentProcessIdentity] = []
    var rendered: [(state: String, button: HistoryResume.Button?)] = []

    init(lineage: AgentLineage, process: AgentProcessIdentity?, exitAt: Int) {
      self.lineage = lineage
      self.process = process
      self.exitAt = exitAt
    }

    func sleep(_ duration: Duration) async throws {
      sleeps.append(duration)
      now += duration == .seconds(2) ? 2 : 10
    }

    func probe(_ identity: AgentProcessIdentity) -> Bool {
      probes.append(identity)
      return identity == process && now < exitAt && HistoryResume.processRuns(identity)
    }

    func reload() async -> HistoryResume.FollowSnapshot {
      reloadTimes.append(now)
      let current = now < exitAt
      let running = AgentSessionRecord(
        id: UUID(), subscription: .claudePersonal, model: "opus",
        project: ProjectContext(name: "demo", url: URL(fileURLWithPath: "/private/tmp/demo")),
        conversation: AgentConversation(sessionID: "new", startedAt: Date(timeIntervalSince1970: 1_800_000_000)),
        agent: AgentRef(agentID: AgentID(), generation: Generation(rawValue: 2)!))
      let facts = HistoryResume.Facts(
        running: running, shown: [running], live: [running.id], saved: [],
        accounts: [AgentAccount(subscription: .claudePersonal, executablePath: "/bin/true", configHome: "/private/tmp")],
        isProcessRunning: { identity in current && HistoryResume.processRuns(identity) },
        conversationExists: { _, _ in true }, directoryExists: { _ in true })
      let display = HistoryResume.display(lineage, facts: facts)
      let row = RotationHistoryRows.rows(lineage, endedGenerations: display.endedGenerations) { _ in "now" }
        .first { $0.generation == .first }!
      rendered.append((row.state, display.buttons[.first]))
      return .init(lineage: lineage, endedGenerations: display.endedGenerations)
    }
  }
}
