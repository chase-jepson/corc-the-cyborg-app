import struct AgentSignalsCore.SessionDependents
import AgentStateCore
import Foundation
import SessionAllocation
import XCTest
@testable import SessionRotation

/// Which journal a test runs on: the I1–I8 tests run on both (S3 #1).
enum JournalKind {
  case memory
  case file
}

/// A folder of its own under /private/tmp for the file journal; removed by `remove()`.
final class ScratchFolder {
  let url: URL

  init() throws {
    url = URL(fileURLWithPath: "/private/tmp/sessionrotation-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  func remove() { try? FileManager.default.removeItem(at: url) }
}

/// One agent at generation 1 (Claude Personal unless `make` names another account, opus, conversation `conv-1`,
/// process 100), a coordinator
/// over fakes, and the shared event log. Settings default to no minimum notice so a trigger can start
/// at once.
struct RotationFixture {
  static let account = Subscription.claudePersonal
  static let model = "opus"
  static let firstProcess = AgentProcessIdentity(pid: 100, startMicroseconds: 1)

  let agent: AgentID
  let journal: any EventJournal
  let store: LineageStore
  let log: EventLog
  let control: FakeControl
  let launcher: FakeLauncher
  let turnEnds: FakeTurnEnds
  let archive: FakeArchive
  let messages: FakeMessages
  let clock: ManualClock
  let arbiter: AgentAutomationArbiter
  let coordinator: RotationCoordinator
  let statuses: StatusRecorder

  var first: AgentRef { AgentRef(agentID: agent, generation: .first) }
  var second: AgentRef { AgentRef(agentID: agent, generation: try! Generation.first.next()) }

  static func make(
    journal kind: JournalKind = .memory, scratch: ScratchFolder? = nil,
    collected: HandoffBuilderInput = HandoffBuilderInput(entries: [TranscriptEntry(kind: .userPrompt, text: "Build it")]),
    collector: (any HandoffInputCollector)? = nil,
    account: Subscription = RotationFixture.account,
    wrap: (any EventJournal) -> any EventJournal = { $0 }
  ) async throws -> RotationFixture {
    let agent = AgentID()
    let log = EventLog()
    let inner: any EventJournal
    switch kind {
    case .memory:
      inner = InMemoryEventJournal()
    case .file:
      // One journal per agent per process, through the layout's entry point.
      inner = try AgentDataLayout(dataFolder: try XCTUnwrap(scratch).url).openAgentJournal(agent)
    }
    let journal = SpyJournal(inner: wrap(inner), log: log)
    let store = LineageStore(journal: journal)
    let clock = ManualClock()
    try await seedFirstGeneration(store: store, clock: clock, account: account)
    let control = FakeControl(log: log)
    let launcher = FakeLauncher(log: log)
    let turnEnds = FakeTurnEnds(launcher: launcher)
    let archive = FakeArchive()
    let messages = FakeMessages(log: log)
    let arbiter = AgentAutomationArbiter(agent: agent)
    let statuses = StatusRecorder()
    let nonces = NonceSequence()
    let environment = RotationEnvironment(
      store: store, arbiter: arbiter, control: control, launcher: launcher, turnEnds: turnEnds, archive: archive,
      collector: collector ?? FakeCollector(input: collected), messages: messages, clock: clock,
      makeNonce: { nonces.next() }, onStatus: { statuses.add($0) })
    let coordinator = RotationCoordinator(agent: agent, environment: environment)
    await coordinator.load()
    return RotationFixture(
      agent: agent, journal: journal, store: store, log: log, control: control, launcher: launcher,
      turnEnds: turnEnds, archive: archive, messages: messages, clock: clock, arbiter: arbiter,
      coordinator: coordinator, statuses: statuses)
  }

  private static func seedFirstGeneration(store: LineageStore, clock: ManualClock, account: Subscription) async throws {
    let start = GenerationStart(
      generation: .first, reason: .launch, account: account, model: model, conversation: ConversationID("conv-1"))
    _ = try await store.append(
      [
        LineageEvent(at: clock.now(), change: .generationStarted(start)),
        LineageEvent(at: clock.now(), change: .processAttached(.first, firstProcess)),
      ],
      onto: .empty, commandID: UUID())
  }

  /// A second coordinator for the same agent over the same journal, with its own fakes and arbiter —
  /// the stray second contender I1 guards against.
  func contender() async -> (coordinator: RotationCoordinator, launcher: FakeLauncher, control: FakeControl, log: EventLog) {
    let ownLog = EventLog()
    let launcher = FakeLauncher(log: ownLog)
    let control = FakeControl(log: ownLog)
    let nonces = NonceSequence()
    let environment = RotationEnvironment(
      store: store, arbiter: AgentAutomationArbiter(agent: agent), control: control, launcher: launcher,
      turnEnds: FakeTurnEnds(launcher: launcher), archive: FakeArchive(),
      collector: FakeCollector(input: HandoffBuilderInput(entries: [])), messages: messages, clock: clock,
      makeNonce: { "CC" + nonces.next() })
    let coordinator = RotationCoordinator(agent: agent, environment: environment)
    await coordinator.load()
    return (coordinator, launcher, control, ownLog)
  }

  // MARK: Observations

  static let immediate = RotationTrigger(minimumNotice: 0)

  func observation(
    _ generation: Generation = .first,
    fraction: Double? = nil,
    confidence: ContextConfidence = .exact,
    input: RotationInputState = .atPrompt,
    owner: OwnerCommand? = nil,
    protected: [ProtectedOperation] = [],
    usage: UsagePressure? = nil,
    settings: RotationTrigger = RotationFixture.immediate,
    work: GenerationWork = .none,
    reading: RotationReading? = nil,
    dependents: SessionDependents = .none,
    carried: CarriedSession = .none,
    isGoalDriven: Bool = false,
    readingPause: ReadingPause? = nil,
    isOptedOut: Bool = false,
    subAgentDoubtsLetGo: Int = 0,
    cliHelpers: [ProtectedOperation] = [],
    stopPhase: [ProtectedOperation] = []
  ) -> RotationObservation {
    let made = reading ?? fraction.map {
      RotationReading(
        generation: generation, fraction: $0, usedTokens: Int($0 * 1_000_000), windowTokens: 1_000_000,
        confidence: confidence, source: .statusLine, isAfterLastTurnEnd: true)
    }
    return RotationObservation(
      agent: AgentRef(agentID: agent, generation: generation), reading: made, work: work, input: input,
      protectedOperations: protected, owner: owner, usagePressure: usage, settings: settings, isOptedOut: isOptedOut, dependents: dependents,
      carried: carried, isGoalDriven: isGoalDriven, readingPause: readingPause, subAgentDoubtsLetGo: subAgentDoubtsLetGo,
      cliHelpers: cliHelpers, stopPhase: stopPhase)
  }

  /// Observes a forced reading at a safe point and waits for the run to end.
  @discardableResult
  func rotateFully(settings: RotationTrigger = RotationFixture.immediate) async -> RotationStatus {
    await coordinator.observe(observation(fraction: 0.95, settings: settings))
    return await coordinator.waitForRun()
  }

  /// `waitForRun`, but at most `seconds`: nil while the run still goes. A run a mutant leaves waiting on
  /// the manual clock then fails its test by name instead of hanging it (review-f3a delta S5).
  func runEnd(within seconds: TimeInterval = 10) async -> RotationStatus? {
    let ended = RunEnd()
    let coordinator = self.coordinator
    Task { ended.set(await coordinator.waitForRun()) }
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline, ended.status == nil {
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return ended.status
  }

  /// `rotateFully`, bounded as `runEnd`.
  func rotateFullyWithin(_ seconds: TimeInterval = 10, fraction: Double = 0.95) async -> RotationStatus? {
    await coordinator.observe(observation(fraction: fraction))
    return await runEnd(within: seconds)
  }

  func lineage() async throws -> AgentLineage {
    try await unwrap(await store.load().lineage)
  }
}

/// A run's end status, set once from another task.
final class RunEnd: @unchecked Sendable {
  private let lock = NSLock()
  private var value: RotationStatus?

  func set(_ status: RotationStatus) { lock.withLock { value = status } }

  var status: RotationStatus? { lock.withLock { value } }
}

final class StatusRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [RotationStatus] = []

  func add(_ status: RotationStatus) { lock.withLock { items.append(status) } }

  var all: [RotationStatus] { lock.withLock { items } }
}

/// AB00000000000001, AB00000000000002, …: distinct, predictable hex nonces.
final class NonceSequence: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func next() -> String {
    lock.withLock {
      count += 1
      return String(format: "AB%014X", count)
    }
  }
}
