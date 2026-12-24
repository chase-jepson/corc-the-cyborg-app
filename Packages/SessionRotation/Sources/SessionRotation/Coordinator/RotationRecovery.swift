import AgentStateCore
import Foundation

/// What launch recovery found and did for one agent.
public enum RecoveryOutcome: Sendable, Equatable {
  /// No history: a new agent, or one saved before descriptor v5.
  case fresh
  /// The journal can't be used: keep the agent and its descriptor, turn automation off, say why (A23).
  case automationOff(LineageProblem)
  case recovered(RecoveredAgent)
}

public struct RecoveredAgent: Sendable, Equatable {
  /// The agent's lineage after recovery: the truth the descriptor is rebuilt from (§3.2).
  public let lineage: AgentLineage
  /// A rotation was under way before cutover and is now rolled back.
  public let rolledBackRotation: Bool
  /// Generations whose process recovery ended (or found gone) and recorded as retired.
  public let ended: [Generation]
  /// Generations whose saved process would not end; recovery tries again at the next launch.
  public let stillRunning: [Generation]

  /// What Relaunch resumes: the active generation, with its account, model and conversation.
  public var active: GenerationRecord? { lineage.active }
}

/// Launch recovery from the journal (S3 #7, I8, Review Focus 3). Runs before any pane starts:
///
/// - A rotation before cutover (the app quit mid-rotation) is rolled back: the predecessor keeps its
///   authority, and the successor's process, if it survived, ends by its saved identity.
/// - After a won cutover the successor is the active generation, with its own conversation (A23);
///   a surviving predecessor ends by its saved identity. A won cutover is never treated as finished
///   until its predecessor is recorded as retired.
/// - A missing or corrupt journal turns automation off for the agent; the agent stays.
public struct RotationRecovery: Sendable {
  public static let appQuitReason = "Corc stopped during the rotation."
  /// The detail of an error with no words of its own: "Corc can't read this agent's history (…)".
  static let unknownError = "an error Corc can't describe"

  private let store: LineageStore
  private let control: any RotationSessionControl
  private let clock: any RotationClock

  public init(store: LineageStore, control: any RotationSessionControl, clock: any RotationClock = SystemRotationClock()) {
    self.store = store
    self.control = control
    self.clock = clock
  }

  /// Journal calls block (pwrite and F_FULLFSYNC under a lock): this runs off the caller's actor.
  @concurrent
  public func recover(expectingHistory: Bool = false) async -> RecoveryOutcome {
    let loaded: AgentLineage
    switch await store.load(expectingHistory: expectingHistory) {
    case .empty: return .fresh
    case .unusable(let problem): return .automationOff(problem)
    case .loaded(let lineage): loaded = lineage
    }
    do {
      let (afterRollback, rolledBack) = try await rollBackOpenRotation(loaded)
      let (final, ended, stillRunning) = try await endSurvivors(afterRollback)
      return .recovered(
        RecoveredAgent(lineage: final, rolledBackRotation: rolledBack, ended: ended, stillRunning: stillRunning))
    } catch let error as JournalError {
      return .automationOff(.journal(error))
    } catch let error as LineageError {
      return .automationOff(.lineage(error))
    } catch {
      return .automationOff(.other(Self.detail(of: error)))
    }
  }

  /// An error that is neither the journal's nor the lineage fold's, in plain words for "Corc can't
  /// read this agent's history (…)": its own words (`plainWords`, review-f3 B6) without their last period,
  /// else `unknownError` — never `String(describing:)`, which can be an enum's case name (lane-docs6).
  static func detail(of error: any Error) -> String {
    var words = RotationCoordinator.plainWords(error)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if words.hasSuffix(".") { words.removeLast() }
    return words.isEmpty ? unknownError : words
  }

  private func rollBackOpenRotation(_ lineage: AgentLineage) async throws -> (AgentLineage, Bool) {
    guard let rotation = lineage.rotation else { return (lineage, false) }
    let event = LineageEvent(
      at: clock.now(),
      change: .rolledBack(from: rotation.predecessor, successor: rotation.successor, reason: Self.appQuitReason))
    let next = try await store.append([event], onto: lineage, commandID: commandID("rolledBack", lineage))
    return (next, true)
  }

  /// Ends every generation that is no longer active but not recorded as ended, by its saved identity.
  /// One with no saved process died with the app (its PTY closed); it is recorded as ended.
  private func endSurvivors(_ lineage: AgentLineage) async throws -> (AgentLineage, [Generation], [Generation]) {
    var current = lineage
    var ended: [Generation] = []
    var stillRunning: [Generation] = []
    for record in lineage.awaitingRetirement {
      var isGone = true
      if let process = record.process { isGone = await control.end(process: process) }
      guard isGone else {
        stillRunning.append(record.generation)
        continue
      }
      let event = LineageEvent(at: clock.now(), change: .retired(record.generation))
      current = try await store.append([event], onto: current, commandID: commandID("retired-\(record.generation)", current))
      ended.append(record.generation)
    }
    return (current, ended, stillRunning)
  }

  /// Fixed per lineage revision, so a recovery that itself crashed and runs again replays its writes.
  private func commandID(_ step: String, _ lineage: AgentLineage) -> UUID {
    RotationRun.stableID("commandos|recovery|\(step)|\(lineage.revision)")
  }
}
