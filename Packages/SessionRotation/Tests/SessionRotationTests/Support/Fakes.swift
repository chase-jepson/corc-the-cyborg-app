import enum AgentSignalsCore.HandoffMark
import struct AgentSignalsCore.SessionDependents
import enum AgentSignalsCore.TurnSettle
import enum AgentSignalsCore.UnsentInput
import AgentStateCore
import Foundation
import SessionAllocation
@testable import SessionRotation

/// One ordered log the fakes share, so a test can check what happened before what.
actor EventLog {
  private(set) var entries: [String] = []

  func add(_ entry: String) { entries.append(entry) }

  func index(of entry: String) -> Int? { entries.firstIndex(of: entry) }

  func contains(_ entry: String) -> Bool { entries.contains(entry) }

  func count(prefix: String) -> Int { entries.filter { $0.hasPrefix(prefix) }.count }
}

/// Wraps a journal and logs each lineage event it appends as `journal:<kind>`.
struct SpyJournal: EventJournal {
  let inner: any EventJournal
  let log: EventLog

  func append(stream: JournalStream, expectedRevision: UInt64, commandID: UUID, events: [Data]) async throws
    -> ClosedRange<UInt64>
  {
    let range = try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
    for payload in events {
      if let event = try? LineageEvent.decode(payload, revision: 0) { await log.add("journal:\(event.kindName)") }
    }
    return range
  }

  func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    try await inner.read(stream: stream, after: revision)
  }

  func head(of stream: JournalStream) async throws -> UInt64 { try await inner.head(of: stream) }
}

extension LineageEvent {
  var kindName: String {
    switch change {
    case .generationStarted: "generationStarted"
    case .processAttached: "processAttached"
    case .conversationBound: "conversationBound"
    case .rotationPhase(let phase, _): "phase.\(phase)"
    case .cutoverWon: "cutoverWon"
    case .rolledBack: "rolledBack"
    case .retired(let generation): "retired.\(generation)"
    }
  }
}

/// A journal that misbehaves once its trigger event comes: it drops the write but reports success
/// (`drop`), or throws (`fail`). It counts the appends made from then on.
final class FaultJournal: EventJournal, @unchecked Sendable {
  enum Fault: Sendable {
    case drop
    case fail(JournalError)
    /// The write lands, then the call throws (an fsync error after the write).
    case landThenFail(JournalError)
    /// Throws, and every read from then on throws too: nobody can tell whether it landed.
    case failBlind(JournalError)
  }

  let inner: any EventJournal
  let trigger: String
  let fault: Fault
  private let lock = NSLock()
  private var armed = false
  private var attemptsSinceArmed = 0

  init(inner: any EventJournal, trigger: String, fault: Fault) {
    self.inner = inner
    self.trigger = trigger
    self.fault = fault
  }

  var appendsSinceTrigger: Int { lock.withLock { attemptsSinceArmed } }

  func append(stream: JournalStream, expectedRevision: UInt64, commandID: UUID, events: [Data]) async throws
    -> ClosedRange<UInt64>
  {
    let kinds = events.compactMap { try? LineageEvent.decode($0, revision: 0).kindName }
    let isFaulty: Bool = lock.withLock {
      if kinds.contains(trigger) { armed = true }
      if armed { attemptsSinceArmed += 1 }
      return armed
    }
    guard isFaulty else {
      return try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
    }
    switch fault {
    case .drop: return (expectedRevision + 1)...(expectedRevision + UInt64(events.count))
    case .fail(let error), .failBlind(let error): throw error
    case .landThenFail(let error):
      _ = try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
      throw error
    }
  }

  private var readsFail: Bool {
    lock.withLock {
      guard armed, case .failBlind = fault else { return false }
      return true
    }
  }

  func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    if readsFail { throw JournalError.ioFailed(path: "/private/tmp/x/lineage.log", code: 5) }
    return try await inner.read(stream: stream, after: revision)
  }

  func head(of stream: JournalStream) async throws -> UInt64 { try await inner.head(of: stream) }
}

/// Another writer that slips its own lineage events in, through the same journal, right before the
/// first append that carries `trigger`, so that append meets a revision conflict.
final class InterleavingJournal: EventJournal, @unchecked Sendable {
  let inner: any EventJournal
  let trigger: String
  let other: [LineageChange]
  private let lock = NSLock()
  private var remaining: Int

  /// Interleaves before the first `times` appends that carry `trigger`.
  init(inner: any EventJournal, trigger: String, other: [LineageChange], times: Int = 1) {
    self.inner = inner
    self.trigger = trigger
    self.other = other
    self.remaining = times
  }

  func append(stream: JournalStream, expectedRevision: UInt64, commandID: UUID, events: [Data]) async throws
    -> ClosedRange<UInt64>
  {
    let kinds = events.compactMap { try? LineageEvent.decode($0, revision: 0).kindName }
    let interleave: Bool = lock.withLock {
      guard remaining > 0, kinds.contains(trigger) else { return false }
      remaining -= 1
      return true
    }
    if interleave {
      let payloads = try other.map { try LineageEvent(at: Date(timeIntervalSince1970: 1_800_000_000), change: $0).encoded() }
      let head = try await inner.head(of: stream)
      try await inner.append(stream: stream, expectedRevision: head, commandID: UUID(), events: payloads)
    }
    return try await inner.append(stream: stream, expectedRevision: expectedRevision, commandID: commandID, events: events)
  }

  func read(stream: JournalStream, after revision: UInt64) async throws -> [EventRecord] {
    try await inner.read(stream: stream, after: revision)
  }

  func head(of stream: JournalStream) async throws -> UInt64 { try await inner.head(of: stream) }

  /// The kinds of every lineage event in the journal, in order.
  func kinds() async throws -> [String] {
    try await inner.read(stream: .lineage, after: 0).compactMap { try? LineageEvent.decode($0.payload, revision: $0.revision).kindName }
  }
}

actor FakeControl: RotationSessionControl {
  let log: EventLog
  var writeOutcome: RotationWriteOutcome = .recorded
  var endsSucceed = true
  private(set) var writes: [(String, AgentRef)] = []
  private(set) var endedProcesses: [AgentProcessIdentity] = []

  init(log: EventLog) { self.log = log }

  /// Outcomes for the next writes, in order; then `writeOutcome`.
  var queuedOutcomes: [RotationWriteOutcome] = []

  func setWriteOutcome(_ outcome: RotationWriteOutcome) { writeOutcome = outcome }
  func queueWriteOutcomes(_ outcomes: [RotationWriteOutcome]) { queuedOutcomes = outcomes }
  func setEndsSucceed(_ value: Bool) { endsSucceed = value }

  /// Runs inside each write, before it returns (input that lands during the write).
  var onWrite: (@Sendable () async -> Void)?
  private(set) var leases: [AutomationLease] = []
  /// When set, `lockInput` signals `locking` and waits for the gate: the run holds at `paused`.
  var lockGate: Beacon?
  let locking = Beacon()

  func setOnWrite(_ hook: (@Sendable () async -> Void)?) { onWrite = hook }
  func setLockGate(_ gate: Beacon?) { lockGate = gate }

  func write(_ line: String, to agent: AgentRef, lease: AutomationLease) async -> RotationWriteOutcome {
    writes.append((line, agent))
    leases.append(lease)
    await log.add("write#\(agent.generation)")
    if let onWrite { await onWrite() }
    return queuedOutcomes.isEmpty ? writeOutcome : queuedOutcomes.removeFirst()
  }

  /// When set, `release` signals `releasing` and waits for the gate: a rollback holds before its words.
  var releaseGate: Beacon?
  let releasing = Beacon()
  func setReleaseGate(_ gate: Beacon?) { releaseGate = gate }

  /// Runs when a wait after Plan mode starts, before it returns (input that lands right then).
  var onPlanModeWait: (@Sendable () async -> Void)?
  func setOnPlanModeWait(_ hook: (@Sendable () async -> Void)?) { onPlanModeWait = hook }
  func setPlanModeWait(_ isWaiting: Bool, of agent: AgentRef) async {
    await log.add("planWait\(isWaiting ? "+" : "-")#\(agent.generation)")
    if isWaiting, let onPlanModeWait { await onPlanModeWait() }
  }

  func hold(_ agent: AgentRef) async { await log.add("hold#\(agent.generation)") }
  func release(_ agent: AgentRef) async {
    await log.add("release#\(agent.generation)")
    releasing.signal()
    if let releaseGate { _ = await releaseGate.wait(seconds: 30) }
  }
  func lockInput(_ agent: AgentRef) async {
    await log.add("lock#\(agent.generation)")
    locking.signal()
    if let lockGate { _ = await lockGate.wait(seconds: 30) }
  }
  func unlockInput(_ agent: AgentRef) async { await log.add("unlock#\(agent.generation)") }

  /// What each `backgroundProcesses` scan answers, in order; then none.
  var backgroundScans: [[ProtectedOperation]] = []
  func queueBackgroundScans(_ scans: [[ProtectedOperation]]) { backgroundScans = scans }
  /// Runs inside scan N (1-based), before it answers: input that lands during the cutover's looks.
  var onScan: [Int: @Sendable () async -> Void] = [:]
  func setOnScan(_ number: Int, _ hook: @escaping @Sendable () async -> Void) { onScan[number] = hook }
  /// When set, every scan waits for the gate first: a stuck process read.
  var scanGate: Beacon?
  func setScanGate(_ gate: Beacon?) { scanGate = gate }
  private(set) var scans = 0

  func backgroundProcesses(of agent: AgentRef) async -> [ProtectedOperation] {
    scans += 1
    await log.add("scan#\(agent.generation)")
    if let hook = onScan[scans] { await hook() }
    if let scanGate { _ = await scanGate.wait(seconds: 30) }
    return backgroundScans.isEmpty ? [] : backgroundScans.removeFirst()
  }

  /// What each `helpersInFlight` look answers, in order; then none. Its looks are counted, and kept out of the shared log, whose order other tests read: a plain rotation's log is as before.
  var helperScans: [[ProtectedOperation]] = []
  func queueHelperScans(_ scans: [[ProtectedOperation]]) { helperScans = scans }
  private(set) var helperLooks = 0
  /// Every look's place in the shared log: how many entries came before it.
  private(set) var helperLookPlaces: [Int] = []

  /// When set, every helper look waits for the gate first: a stuck read.
  var helperGate: Beacon?
  func setHelperGate(_ gate: Beacon?) { helperGate = gate }

  /// What each `stopPhaseProcesses` look answers, in order; then none (lane-mark6 item 7). Its looks are counted, with their place in the shared log, and kept out of it.
  var stopPhaseScans: [[ProtectedOperation]] = []
  func queueStopPhaseScans(_ scans: [[ProtectedOperation]]) { stopPhaseScans = scans }
  private(set) var stopPhaseLooks = 0
  private(set) var stopPhaseLookPlaces: [Int] = []
  /// Every look, by the agent it was asked of.
  private(set) var stopPhaseAgents: [AgentRef] = []

  /// When set, every Stop-phase look of that generation waits for the gate first: a stuck read (lane-mark8 item 5).
  var stopPhaseGate: (generation: UInt64, gate: Beacon)?
  func setStopPhaseGate(_ gate: (generation: UInt64, gate: Beacon)?) { stopPhaseGate = gate }

  func stopPhaseProcesses(of agent: AgentRef) async -> [ProtectedOperation] {
    stopPhaseLooks += 1
    stopPhaseAgents.append(agent)
    stopPhaseLookPlaces.append(await log.entries.count)
    if let stopPhaseGate, stopPhaseGate.generation == agent.generation.rawValue { _ = await stopPhaseGate.gate.wait(seconds: 30) }
    return stopPhaseScans.isEmpty ? [] : stopPhaseScans.removeFirst()
  }

  func helpersInFlight(of agent: AgentRef) async -> [ProtectedOperation] {
    helperLooks += 1
    helperLookPlaces.append(await log.entries.count)
    if let helperGate { _ = await helperGate.wait(seconds: 30) }
    return helperScans.isEmpty ? [] : helperScans.removeFirst()
  }

  /// What `unsentInput` answers, in order; then `unsent`.
  var unsent: UnsentInput?
  var draftAnswers: [UnsentInput?] = []
  func setUnsentDraft(_ value: Bool) { unsent = value ? .draft : nil }
  func setUnsentInput(_ value: UnsentInput?) { unsent = value }
  private var typingOff = false
  func setTypingOff(_ value: Bool) { typingOff = value }
  func isTypingOff(_ agent: AgentRef) async -> Bool { typingOff }
  private var acrossResize = false
  func setAcrossResize(_ value: Bool) { acrossResize = value }
  private var onResizeLook: (@Sendable () async -> Void)?
  func setOnResizeLook(_ hook: @escaping @Sendable () async -> Void) { onResizeLook = hook }
  func isLookAcrossResize(_ agent: AgentRef) async -> Bool {
    await onResizeLook?()
    return acrossResize
  }
  func queueDraftAnswers(_ answers: [Bool]) { draftAnswers = answers.map { $0 ? .draft : nil } }

  func unsentInput(_ agent: AgentRef) async -> UnsentInput? {
    await log.add("draft#\(agent.generation)")
    return draftAnswers.isEmpty ? unsent : draftAnswers.removeFirst()
  }

  /// What each `turnSettle` look answers, in order; then `.settled`.
  var turnLooks: [TurnSettle] = []
  func queueTurnLooks(_ looks: [TurnSettle]) { turnLooks = looks }
  /// Runs inside each turn look, before it answers.
  var onTurnLook: (@Sendable () async -> Void)?
  func setOnTurnLook(_ hook: (@Sendable () async -> Void)?) { onTurnLook = hook }

  /// What each `dependents` look answers, in order; then none.
  var dependentLooks: [SessionDependents] = []
  func queueDependents(_ looks: [SessionDependents]) { dependentLooks = looks }

  /// How many looks came (kept out of the shared log, whose order other tests read).
  var dependentLookCount = 0
  /// How many times a run passed a sub-agent doubt (CX8).
  var doubtPasses = 0

  func passSubAgentDoubt(_ agent: AgentRef) async { doubtPasses += 1 }

  func dependents(of agent: AgentRef) async -> SessionDependents {
    dependentLookCount += 1
    return dependentLooks.isEmpty ? .none : dependentLooks.removeFirst()
  }

  /// When each look said the handoff was taken, in order.
  var lookMarks: [HandoffMark] = []

  func turnSettle(of agent: AgentRef, since handoff: HandoffMark) async -> TurnSettle {
    lookMarks.append(handoff)
    await log.add("turn#\(agent.generation)")
    if let onTurnLook { await onTurnLook() }
    return turnLooks.isEmpty ? .settled : turnLooks.removeFirst()
  }

  func end(_ agent: AgentRef) async -> Bool {
    await log.add("end#\(agent.generation)")
    return endsSucceed
  }

  /// What retire leaves running for a `git` (lane-mark14 item 5); nil: nothing, and it ends as `end(_:)` does.
  var retireLeftForGit: Set<Int32>?
  func setRetireLeftForGit(_ pids: Set<Int32>?) { retireLeftForGit = pids }

  /// What retire says it did (lane-mark15 item 3); nil: as `retireLeftForGit` and `endsSucceed` say.
  var retireOutcome: RetireOutcome?
  func setRetireOutcome(_ outcome: RetireOutcome?) { retireOutcome = outcome }

  func retire(_ agent: AgentRef) async -> RetireOutcome {
    await log.add("end#\(agent.generation)")
    if let retireOutcome { return retireOutcome }
    guard let left = retireLeftForGit else { return RetireOutcome(isEnded: endsSucceed) }
    return RetireOutcome(isEnded: false, leftForGit: left, isEndedButForGit: true)
  }

  private var onEndProcess: (@Sendable () async -> Void)?
  func setOnEndProcess(_ hook: @escaping @Sendable () async -> Void) { onEndProcess = hook }

  func end(process: AgentProcessIdentity) async -> Bool {
    await onEndProcess?()
    endedProcesses.append(process)
    await log.add("endProcess#\(process.pid)")
    return endsSucceed
  }

  /// Each hook Rotate Anyway's click ended (`endHook`), in order (lane-mark13 item 1).
  private(set) var endedHooks: [AgentProcessIdentity] = []
  /// What the next hook ends answer, in order (false: a `git` in its tree left it running); then true.
  var hookEndAnswers: [Bool] = []
  func queueHookEndAnswers(_ answers: [Bool]) { hookEndAnswers = answers }
  /// Each hook end waits for this once it started, as a real end takes its grace (lane-mark14 item 8).
  var hookEndGate: Beacon?
  func setHookEndGate(_ gate: Beacon?) { hookEndGate = gate }

  func endHook(_ process: AgentProcessIdentity) async -> Bool {
    endedHooks.append(process)
    await log.add("endHook#\(process.pid)")
    if let hookEndGate { _ = await hookEndGate.wait(seconds: 30) }
    return hookEndAnswers.isEmpty ? true : hookEndAnswers.removeFirst()
  }

  var writtenLines: [String] { writes.map(\.0) }
}

actor FakeLauncher: SuccessorLauncher {
  enum Conversation { case atLaunch, boundLater, never }

  let log: EventLog
  var conversation: Conversation = .atLaunch
  var failure: String?
  /// When set, the launch reports this ref instead of the one asked for.
  var reportedRef: AgentRef?
  private(set) var requests: [SuccessorLaunchRequest] = []

  func setReportedRef(_ ref: AgentRef?) { reportedRef = ref }

  /// When set, the launch reports this process (nil inside: no process) instead of its own.
  var reportedProcess: AgentProcessIdentity??
  private(set) var launched: [SuccessorHandle] = []
  private(set) var discarded: [UUID] = []

  func setReportedProcess(_ process: AgentProcessIdentity?) { reportedProcess = .some(process) }

  private var onDiscard: (@Sendable () async -> Void)?
  func setOnDiscard(_ hook: @escaping @Sendable () async -> Void) { onDiscard = hook }

  func discard(_ paneID: UUID) async -> Bool {
    await onDiscard?()
    discarded.append(paneID)
    await log.add("discard")
    return true
  }

  init(log: EventLog) { self.log = log }

  func setConversation(_ value: Conversation) { conversation = value }
  func setFailure(_ value: String?) { failure = value }
  /// When set, every target is refused up front with this reason.
  var refusal: String?
  func setRefusal(_ value: String?) { refusal = value }

  func launchRefusal(for target: RotationTarget, replacing predecessor: AgentRef) async -> String? { refusal }
  /// Whether successors launch with the message tools; the targets asked about, in order.
  var hasMessageTools = true
  private(set) var messageToolsAsked: [RotationTarget] = []
  func setMessageTools(_ value: Bool) { hasMessageTools = value }

  func launchesWithMessageTools(for target: RotationTarget, replacing predecessor: AgentRef) async -> Bool {
    messageToolsAsked.append(target)
    return hasMessageTools
  }
  /// The folder successors start in; how many times a run asked.
  var folder: String? = "/private/tmp/corc-project"
  private(set) var folderAsked = 0
  func setFolder(_ value: String?) { folder = value }

  func launchFolder(replacing predecessor: AgentRef) async -> String? {
    folderAsked += 1
    return folder
  }
  /// When set, the launch throws this error.
  var thrownError: (any Error)?
  func setThrownError(_ error: (any Error)?) { thrownError = error }

  /// Runs inside each launch.
  private var onLaunch: (@Sendable () async -> Void)?
  func setOnLaunch(_ action: (@Sendable () async -> Void)?) { onLaunch = action }

  func launch(_ request: SuccessorLaunchRequest) async throws -> SuccessorHandle {
    requests.append(request)
    await log.add("launch#\(request.successor.generation)")
    await onLaunch?()
    if let thrownError { throw thrownError }
    if let failure { throw FakeError(failure) }
    let generation = request.successor.generation.rawValue
    let own = AgentProcessIdentity(pid: Int32(1_000 + generation), startMicroseconds: generation)
    let handle = SuccessorHandle(
      agent: reportedRef ?? request.successor, paneID: UUID(),
      process: reportedProcess ?? own,
      conversation: conversation == .atLaunch ? ConversationID("conv-\(generation)") : nil)
    launched.append(handle)
    return handle
  }

  func boundConversation(of successor: SuccessorHandle) async -> ConversationID? {
    conversation == .boundLater ? ConversationID("rollout-\(successor.agent.generation)") : nil
  }

  /// When set, `adopt` signals `adopting` and waits for the gate: the run holds at `retiring`.
  var adoptGate: Beacon?
  let adopting = Beacon()

  func setAdoptGate(_ gate: Beacon?) { adoptGate = gate }

  /// What `adopt` answers.
  var adoptOutcome = AdoptOutcome.adopted(warning: nil)

  func setAdoptOutcome(_ outcome: AdoptOutcome) { adoptOutcome = outcome }

  func adopt(_ successor: SuccessorHandle, replacing predecessor: AgentRef) async -> AdoptOutcome {
    await log.add("adopt#\(successor.agent.generation)")
    adopting.signal()
    if let adoptGate { _ = await adoptGate.wait(seconds: 30) }
    return adoptOutcome
  }

  /// The readiness line the last kickoff asked for.
  var readyLine: String? {
    guard let kickoff = requests.last?.kickoff,
          let range = kickoff.range(of: "CORC-READY [0-9A-Fa-f]+", options: .regularExpression)
    else { return nil }
    return String(kickoff[range])
  }

  var lastKickoff: String? { requests.last?.kickoff }
}

struct FakeError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// Turn ends by script. A script that waits suspends until cancelled, and fires `entered` first.
final class FakeTurnEnds: TurnEndSource, @unchecked Sendable {
  enum Script: Sendable {
    /// The handoff with this STATUS, between the right markers.
    case handoff(status: String)
    /// A reply with no markers.
    case reply(String)
    /// A handoff with another rotation's nonce.
    case foreignNonce
    case failure(TurnFailure)
    /// A turn that took in another prompt while it ran (V1i N(b)).
    case tookInAnotherPrompt
    /// A turn that gave its reply at an earlier `Stop` and then went on (review-rot4 MUST-1).
    case wentOnAfterItsReply
    /// The readiness line the kickoff asked for.
    case ready
    /// Waits until cancelled.
    case wait
    /// Waits for `release`, then answers as `.ready` (or with the handoff for a handoff turn).
    case waitForRelease
  }

  let release = Beacon()

  private let lock = NSLock()
  private var handoffScript: Script = .handoff(status: "working")
  private var firstScript: Script = .ready
  let launcher: FakeLauncher
  let entered = Beacon()

  init(launcher: FakeLauncher) { self.launcher = launcher }

  func setHandoff(_ script: Script) { lock.withLock { handoffScript = script } }
  func setFirst(_ script: Script) { lock.withLock { firstScript = script } }

  func turnEnd(of agent: AgentRef, _ turn: TurnSelector) async throws -> TurnEnd {
    switch turn {
    case .promptHolding(let nonce): try await play(lock.withLock { handoffScript }, nonce: nonce)
    case .first: try await play(lock.withLock { firstScript }, nonce: nil)
    }
  }

  private func play(_ script: Script, nonce: String?) async throws -> TurnEnd {
    switch script {
    case .handoff(let status):
      let nonce = nonce ?? "NONE"
      return .finished("Here it is.\nCORC-HANDOFF-BEGIN \(nonce)\nGoal: ship it.\nSTATUS: \(status)\nCORC-HANDOFF-END \(nonce)")
    case .reply(let text): return .finished(text)
    case .foreignNonce:
      return .finished("CORC-HANDOFF-BEGIN FFFF0000FFFF0000\nGoal\nCORC-HANDOFF-END FFFF0000FFFF0000")
    case .failure(let failure): return .failed(failure)
    case .tookInAnotherPrompt: return .tookInAnotherPrompt
    case .wentOnAfterItsReply: return .wentOnAfterItsReply
    case .ready: return .finished(await launcher.readyLine ?? "no kickoff")
    case .wait:
      entered.signal()
      try await Task.sleep(nanoseconds: 300 * 1_000_000_000)
      return .finished("late")
    case .waitForRelease:
      entered.signal()
      guard await release.wait(seconds: 30) else { throw CancellationError() }
      return try await play(nonce == nil ? .ready : .handoff(status: "working"), nonce: nonce)
    }
  }
}

/// Fires once; `wait()` returns when it has (bounded by the test's own deadline).
final class Beacon: @unchecked Sendable {
  private let lock = NSLock()
  private var isSignaled = false

  func signal() { lock.withLock { isSignaled = true } }

  /// Polls every 5 ms for at most `seconds`; false on time-out or when the task is cancelled.
  func wait(seconds: Double = 10) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline, !Task.isCancelled {
      if lock.withLock({ isSignaled }) { return true }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return false
  }
}

actor FakeArchive: HandoffArchive {
  var failure: String?
  private(set) var saved: [(String, AgentRef, HandoffKind)] = []

  func setFailure(_ value: String?) { failure = value }
  /// Runs inside each save, before it answers: activity that lands while the kickoff is saved.
  var onSave: (@Sendable (HandoffKind) async -> Void)?
  func setOnSave(_ hook: (@Sendable (HandoffKind) async -> Void)?) { onSave = hook }

  func save(_ text: String, of agent: AgentRef, kind: HandoffKind) async throws -> URL {
    if let onSave { await onSave(kind) }
    if let failure { throw FakeError(failure) }
    saved.append((text, agent, kind))
    let suffix = kind == .kickoff ? "-kickoff" : ""
    return URL(fileURLWithPath: "/private/tmp/rotation-test/handoffs/\(agent.generation)\(suffix).md")
  }

  var handoffs: [String] { saved.filter { $0.2 == .handoff }.map(\.0) }
}

/// A collector that always throws `error`.
struct FailingCollector: HandoffInputCollector {
  let error: any Error

  func collect(for agent: AgentRef) async throws -> HandoffBuilderInput { throw error }
}

struct FakeCollector: HandoffInputCollector {
  let input: HandoffBuilderInput

  func collect(for agent: AgentRef) async throws -> HandoffBuilderInput { input }
}

actor FakeMessages: RotationMessages {
  let log: EventLog
  var unconfirmedList: [UnconfirmedMessage] = []

  init(log: EventLog) { self.log = log }

  func setUnconfirmed(_ list: [UnconfirmedMessage]) { unconfirmedList = list }

  func unconfirmed(for agent: AgentRef) async -> [UnconfirmedMessage] { unconfirmedList }

  func cutoverWon(agent: AgentID, from: Generation, to: Generation) async {
    await log.add("messages.cutoverWon")
  }
}

/// A clock the test moves. `sleep(until:)` returns once `advance` passes the deadline.
final class ManualClock: RotationClock, @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date
  private var sleepers: [UUID: (Date, CheckedContinuation<Void, Error>)] = [:]

  init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }

  func now() -> Date { lock.withLock { current } }

  func advance(by seconds: TimeInterval) {
    let due: [CheckedContinuation<Void, Error>] = lock.withLock {
      current = current.addingTimeInterval(seconds)
      let ready = sleepers.filter { $0.value.0 <= current }
      ready.keys.forEach { sleepers.removeValue(forKey: $0) }
      return ready.values.map(\.1)
    }
    due.forEach { $0.resume() }
  }

  func sleep(until deadline: Date) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        let immediate: Result<Void, Error>? = lock.withLock {
          if Task.isCancelled { return .failure(CancellationError()) }
          if deadline <= current { return .success(()) }
          sleepers[id] = (deadline, continuation)
          return nil
        }
        if let immediate { continuation.resume(with: immediate) }
      }
    } onCancel: {
      let sleeper = lock.withLock { sleepers.removeValue(forKey: id) }
      sleeper?.1.resume(throwing: CancellationError())
    }
  }

  var sleeperCount: Int { lock.withLock { sleepers.count } }

  /// Whether a sleeper is due within `seconds` from now (a wait of that length, not a longer deadline).
  func hasSleeper(dueWithin seconds: TimeInterval) -> Bool {
    lock.withLock { sleepers.values.contains { $0.0 <= current.addingTimeInterval(seconds) } }
  }

  /// Waits (up to 10 s) for a sleeper due within `seconds`, then moves the clock `seconds` on. False when
  /// none came.
  func advanceWhenSleeping(by seconds: TimeInterval) async -> Bool {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline, !Task.isCancelled {
      if hasSleeper(dueWithin: seconds) {
        advance(by: seconds)
        return true
      }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return false
  }

  /// `advanceWhenSleeping` `times` times, in order; the number of advances made.
  func advanceEachWait(by seconds: TimeInterval, times: Int) async -> Int {
    var made = 0
    for _ in 0..<times {
      guard await advanceWhenSleeping(by: seconds) else { break }
      made += 1
    }
    return made
  }
}
