import Foundation
import SessionAllocation

/// Conversations a relaunch has chosen to resume but whose new session is not recorded yet. Choosing
/// and starting are far apart — a Codex folder scan, then (for an Own copy) two git calls to move the
/// copy's lock — so without a reservation two relaunches of one conversation (e.g. the grid tile and
/// the Previous-sessions row) could both pass the "already running?" check and both start: two
/// writers on one transcript. `claim` reserves atomically; everything that treats a conversation as
/// taken (the live check, Codex claims and binding) also honors `ids`.
public final class ConversationReservations: @unchecked Sendable {
  private let lock = NSLock()
  private var reserved: Set<String> = []

  public init() {}

  /// Every conversation reserved right now.
  public var ids: Set<String> {
    lock.withLock { reserved }
  }

  /// Runs `choose` (the resume lookup), then reserves its answer — refused with
  /// `.conversationStillRunning` when it is already running or already reserved. Pass the result to
  /// `launch`, which releases it.
  public func claim(
    _ provider: Provider, alreadyRunning: Set<String>, choose: () throws -> String
  ) throws -> String {
    let sessionID = try choose()
    let isFree = lock.withLock { () -> Bool in
      guard !alreadyRunning.contains(sessionID), !reserved.contains(sessionID) else { return false }
      reserved.insert(sessionID)
      return true
    }
    guard isFree else { throw AgentResumeError.conversationStillRunning(provider) }
    return sessionID
  }

  /// Runs the start of a claimed conversation, then releases the reservation — success or failure.
  /// On success the new session is recorded by then, so it counts as running from here on.
  public func launch<T>(_ sessionID: String, _ body: () async throws -> T) async rethrows -> T {
    defer { release(sessionID) }
    return try await body()
  }

  private func release(_ sessionID: String) {
    _ = lock.withLock { reserved.remove(sessionID) }
  }
}
