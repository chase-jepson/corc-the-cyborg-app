import AgentStateCore
import Foundation
import SessionPaneCore

/// Launch recovery's saved entries at app start (I8, review-f3 B7). Each saved agent's journal is read
/// first as a second process reads it — no lock, no folder made, nothing kept open — and only an entry
/// whose journal holds work goes on to the registry, which opens the journal as its writer: an open
/// rotation to roll back, a generation awaiting retirement to end, or a won cutover the entry is behind.
/// Every other saved agent's journal opens only when its pane launches or relaunches.
public enum SavedSessionRebuild {
  /// `agent`'s lineage, read without a lock and without making anything; `.empty` when its journal
  /// folder is not there (an entry saved before descriptor v5). Off the caller's actor: journal reads
  /// block.
  @concurrent
  public static func peek(_ agent: AgentID, layout: AgentDataLayout, expectingHistory: Bool) async -> LineageLoad {
    let folder = layout.journalFolder(agent)
    guard FileManager.default.fileExists(atPath: folder.path) else { return .empty }
    return await LineageStore(journal: FileEventJournal.openReadOnly(folder: folder)).load(expectingHistory: expectingHistory)
  }

  /// Whether `saved` needs its journal opened as the writer now. A journal that can't be read never
  /// does: recovery could not use it either, and the agent's own first read says why.
  public static func needsWriter(_ saved: AgentSessionDescriptor, peek: LineageLoad) -> Bool {
    guard case .loaded(let lineage) = peek else { return false }
    return lineage.rotation != nil || !lineage.awaitingRetirement.isEmpty
      || RecoveredDescriptor.rebuilt(saved, from: lineage) != nil
  }
}
