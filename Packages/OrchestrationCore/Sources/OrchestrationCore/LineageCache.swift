import AgentStateCore
import Foundation

/// The App registry's cached lineage per agent (review-f1 B9). The registry is an actor: while one load
/// awaits the disk, another can start and finish, so loads end in any order. A loaded lineage older
/// than the cached one (a lower journal revision) is dropped, and so is an empty read over a loaded one
/// (a read made before the first write, review-f3 P5: a journal never empties); an unusable read is the
/// journal's current word and replaces it.
public enum LineageCache {
  public static func keeps(_ load: LineageLoad, over cached: LineageLoad?) -> Bool {
    guard case .loaded(let old)? = cached else { return true }
    switch load {
    case .loaded(let new): return new.revision >= old.revision
    case .empty: return false
    case .unusable: return true
    }
  }
}

/// Writes Codex conversations found after launch onto their generations (A23, review-f1 B9). The base
/// lineage can be behind the journal — another writer (a rotation's coordinator) appended since — so
/// one revision conflict reloads the journal and writes again onto what it holds now. A binding the
/// journal already holds is not written twice.
public enum ConversationBinder {
  public struct Outcome: Sendable, Equatable {
    /// The journal's lineage after the write, or what loading it found.
    public let load: LineageLoad
    /// Bindings that were not recorded, and why; empty when every one was.
    public let dropped: [PendingConversations.Binding]
    public let problem: String?
  }

  public static func bind(
    _ bindings: [PendingConversations.Binding], onto lineage: AgentLineage, store: LineageStore, at time: Date,
    commandID: () -> UUID = UUID.init
  ) async -> Outcome {
    do {
      return try await write(bindings, onto: lineage, store: store, at: time, commandID: commandID())
    } catch JournalError.revisionConflict {
      guard case .loaded(let current) = await store.load(expectingHistory: true) else {
        return Outcome(load: await store.load(expectingHistory: true), dropped: bindings, problem: "the journal can't be read")
      }
      do {
        return try await write(bindings, onto: current, store: store, at: time, commandID: commandID())
      } catch {
        return Outcome(load: await store.load(expectingHistory: true), dropped: bindings, problem: String(describing: error))
      }
    } catch {
      return Outcome(load: await store.load(expectingHistory: true), dropped: bindings, problem: String(describing: error))
    }
  }

  private static func write(
    _ bindings: [PendingConversations.Binding], onto lineage: AgentLineage, store: LineageStore, at time: Date,
    commandID: UUID
  ) async throws -> Outcome {
    let missing = bindings.filter { lineage.record(of: $0.generation)?.conversation != $0.conversation }
    guard !missing.isEmpty else { return Outcome(load: .loaded(lineage), dropped: [], problem: nil) }
    let events = missing.map { LineageEvent(at: time, change: .conversationBound($0.generation, $0.conversation)) }
    let written = try await store.append(events, onto: lineage, commandID: commandID)
    return Outcome(load: .loaded(written), dropped: [], problem: nil)
  }
}
