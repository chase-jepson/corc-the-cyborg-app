import AgentStateCore
import Foundation

extension RotationCoordinator {
  static let appendAttempts = 3

  /// Appends one step's lineage events through `LineageStore`: each is checked against the lineage
  /// first, so an event the fold would refuse is never written, and the write is a CAS at the
  /// lineage's revision. Another writer moved the journal (the App binding a conversation, say) →
  /// reload and try again on the fresh lineage; the fold check still refuses a second cutover (I1).
  /// The command id is fixed per run and step, and a retry after a reload sends the SAME changes under
  /// it — the plan is never redone under that id — so a retry never writes a step twice and never
  /// trips `commandReused`. Changes that no longer fit the reloaded lineage are refused by the fold and
  /// never written. Any other journal error (`changedOutside` is sticky) is never retried.
  ///
  /// Throws `RotationStop`: `lostCutover` when the fold refuses (another change to this agent came
  /// first), `journal` when the journal can't be written.
  func append(_ changes: [LineageChange], step: String) async throws {
    guard let current = run, var base = lineage else { throw RotationStop(reason: .cancelled) }
    let events = changes.map { LineageEvent(at: environment.clock.now(), change: $0) }
    let commandID = current.commandID(step)
    for attempt in 1...Self.appendAttempts {
      do {
        try checkOwnership(of: base, step: step)
        lineage = try await environment.store.append(events, onto: base, commandID: commandID)
        return
      } catch JournalError.revisionConflict(_, _) where attempt < Self.appendAttempts {
        base = try await reloadLineage()
      } catch JournalError.revisionConflict(_, _) {
        throw RotationStop(reason: .lostCutover)
      } catch let error as LineageError {
        throw RotationStop(reason: error.isRefusal ? .lostCutover : .journal(error.description))
      } catch let stop as RotationStop {
        throw stop
      } catch {
        throw RotationStop(reason: .journal(Self.plainWords(error) ?? Self.unknownError))
      }
    }
  }

  /// A run never writes onto another run's rotation: its first step needs no rotation under way, and
  /// every later step before cutover needs the rotation to be its own — its predecessor, and no
  /// successor or its own. Checked on the lineage each attempt writes onto, so a reload after a
  /// conflict is checked too. The rollback is exempt: the fold refuses one that does not fit.
  private func checkOwnership(of lineage: AgentLineage, step: String) throws {
    guard let current = run, !current.isCutoverWon, step != "rolledBack" else { return }
    if step == Self.firstStep {
      guard lineage.rotation == nil else { throw RotationStop(reason: .lostCutover) }
      return
    }
    guard let rotation = lineage.rotation, rotation.predecessor == current.predecessor.generation,
          rotation.successor == nil || rotation.successor == current.successorGeneration
    else { throw RotationStop(reason: .lostCutover) }
  }

  static let firstStep = "begin"

  func reloadLineage() async throws -> AgentLineage {
    switch await environment.store.load(expectingHistory: true) {
    case .loaded(let loaded):
      lineage = loaded
      return loaded
    case .empty:
      throw RotationStop(reason: .journal(LineageProblem.missing.description))
    case .unusable(let problem):
      throw RotationStop(reason: .journal(problem.description))
    }
  }

  /// A rollback whose record the journal refused: the lineage moved on (a lost cutover). Reload so the
  /// next decision reads the truth; a journal that can't be read turns automation off.
  func reloadAfterRefusal(_ error: any Error) async {
    do {
      _ = try await reloadLineage()
    } catch let stop as RotationStop {
      if case .journal(let detail) = stop.reason { automationOff = detail }
    } catch {
      automationOff = Self.plainWords(error) ?? Self.unknownError
    }
  }
}
