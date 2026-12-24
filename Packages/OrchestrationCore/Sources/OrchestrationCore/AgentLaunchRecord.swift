import AgentStateCore
import CryptoKit
import Foundation

/// The journal side of one launch (core-three plan §3.2; SessionRotation's "Load after the launch
/// record"): the generation's start — with its CLI process, saved at spawn so launch recovery can end a
/// survivor by its identity (I8) — written as ONE append, then the lineage loaded back. Until this lands
/// the agent's lineage reads empty, which is automation off.
///
/// The journal blocks on disk (`F_FULLFSYNC`): call this off the main actor.
public enum AgentLaunchRecord {
  /// Appends `start` (and `process`, when it was read at spawn) onto the agent's lineage and returns the
  /// lineage that follows. Never throws: a journal that can't be read, or that refuses the start (a
  /// generation that does not follow, another writer first), comes back `.unusable` with the reason —
  /// automation off for this agent, the agent itself kept (A23). `expectingHistory`: the agent was saved
  /// with a journal before, so an empty one was lost. The write's command id is fixed by the agent and
  /// generation, so recording the same launch twice writes it once.
  public static func record(
    _ start: GenerationStart, of agent: AgentID, process: AgentProcessIdentity?, store: LineageStore,
    expectingHistory: Bool, at date: Date
  ) async -> LineageLoad {
    let base: AgentLineage
    switch await store.load(expectingHistory: expectingHistory) {
    case .unusable(let problem): return .unusable(problem)
    case .empty: base = .empty
    case .loaded(let lineage): base = lineage
    }
    var changes = [LineageChange.generationStarted(start)]
    if let process { changes.append(.processAttached(start.generation, process)) }
    do {
      _ = try await store.append(
        changes.map { LineageEvent(at: date, change: $0) }, onto: base,
        commandID: commandID(agent: agent, generation: start.generation))
    } catch let error as JournalError {
      return .unusable(.journal(error))
    } catch let error as LineageError {
      return .unusable(.lineage(error))
    } catch {
      return .unusable(.other(String(describing: error)))
    }
    return await store.load(expectingHistory: true)
  }

  /// Whether `generation`'s start is in the lineage a record brought back — what lets the saved entry
  /// name that generation (review-i1a LOW-1).
  public static func landed(_ generation: Generation, in load: LineageLoad) -> Bool {
    load.lineage?.record(of: generation) != nil
  }

  /// A UUID fixed by the agent and generation: the first 16 bytes of a SHA-256, stamped version 5.
  static func commandID(agent: AgentID, generation: Generation) -> UUID {
    let digest = SHA256.hash(data: Data("commandos|launch|\(agent)|\(generation)".utf8))
    var bytes = Array(digest.prefix(16))
    bytes[6] = (bytes[6] & 0x0F) | 0x50
    bytes[8] = (bytes[8] & 0x3F) | 0x80
    return UUID(uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
  }
}
