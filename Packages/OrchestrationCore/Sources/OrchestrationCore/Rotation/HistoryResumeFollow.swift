import AgentStateCore
import Foundation

extension HistoryResume {
  /// The facts the open History sheet has rendered after one full read. The follow loop uses only
  /// these rows; a missing process identity cannot prove that a session ended.
  public struct FollowSnapshot {
    public let lineage: AgentLineage?
    public let endedGenerations: Set<Generation>
    public let canDisplay: Bool

    public init(lineage: AgentLineage?, endedGenerations: Set<Generation>, canDisplay: Bool = true) {
      self.lineage = lineage
      self.endedGenerations = endedGenerations
      self.canDisplay = canDisplay
    }

    fileprivate var stillEnding: [GenerationRecord] {
      lineage?.generations.filter {
        $0.status == .superseded && !$0.isRetired && !endedGenerations.contains($0.generation)
      } ?? []
    }

    fileprivate var knownIdentities: [AgentProcessIdentity] {
      canDisplay ? stillEnding.compactMap(\.process) : []
    }
  }

  /// Follow the sheet's existing short rereads, then only its saved, still-ending process identities.
  /// A live process costs one identity check at each slower tick, not a journal or transcript read.
  /// The caller owns the sheet lifetime and must reject stale results inside `reload` after its awaits.
  @MainActor
  public static func follow(
    pane: UUID,
    reload: @MainActor (UUID) async -> FollowSnapshot?,
    isCurrent: @MainActor () -> Bool,
    sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    processRuns: @MainActor (AgentProcessIdentity) -> Bool = HistoryResume.processRuns
  ) async {
    guard !Task.isCancelled, isCurrent(), var snapshot = await reload(pane), !Task.isCancelled, isCurrent() else {
      return
    }

    for _ in 0..<30 {
      guard !snapshot.stillEnding.isEmpty else { return }
      do { try await sleep(.seconds(2)) } catch { return }
      guard !Task.isCancelled, isCurrent(), let fresh = await reload(pane), !Task.isCancelled, isCurrent() else {
        return
      }
      snapshot = fresh
    }

    while !Task.isCancelled, isCurrent() {
      let identities = snapshot.knownIdentities
      guard !identities.isEmpty else { return }
      do { try await sleep(.seconds(10)) } catch { return }
      guard !Task.isCancelled, isCurrent() else { return }
      // Check only identities saved in the visible rows, including their start times. Unknown
      // identities stay uncertain. A confirmed exit triggers one full read for both row and Resume.
      guard identities.contains(where: { !processRuns($0) }) else { continue }
      guard !Task.isCancelled, isCurrent(), let fresh = await reload(pane), !Task.isCancelled, isCurrent() else {
        return
      }
      snapshot = fresh
    }
  }
}
