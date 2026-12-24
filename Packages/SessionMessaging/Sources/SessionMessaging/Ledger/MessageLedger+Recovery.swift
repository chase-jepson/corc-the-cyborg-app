import AgentStateCore
import Foundation

extension MessageLedger {
  // MARK: Retry

  /// Retry of a not-confirmed message: search the recipient's records for its last attempt first; found
  /// whole → delivered, nothing typed. Not found, or the preface alone → it waits to be typed again
  /// (Chase's choice), with a new body nonce. Records that can't be searched change nothing unless
  /// `evenIfUnchecked`.
  public func retry(
    _ id: UUID, search: any RecordedPromptSearching, now: Date, evenIfUnchecked: Bool = false
  ) async throws -> RetryOutcome {
    guard let message = state(of: id) else { throw DeliveryRefusal.unknownMessage }
    guard message.state == .uncertain, let attempt = message.lastAttempt else {
      throw DeliveryRefusal.wrongState(message.state)
    }
    let result = await search.search(for: attempt.markers(of: message.wireID), recordedBy: attempt.recipient, since: attempt.at)
    if case .unavailable(let reason) = result, !evenIfUnchecked { return .notChecked(reason) }
    let after = try await change(at: now) { state in
      guard let current = state.message(id) else { throw DeliveryRefusal.unknownMessage }
      guard current.state == .uncertain else { throw DeliveryRefusal.wrongState(current.state) }
      if case .found = result { return [.delivered(id, .search)] }
      return [.requeued(id)]
    }
    guard let updated = after.message(id) else { throw DeliveryRefusal.unknownMessage }
    return updated.state == .delivered ? .delivered(updated) : .requeued(updated)
  }

  // MARK: Launch recovery and cutover

  /// At launch, before any delivery: each message whose typing record has no outcome is searched for
  /// in its recipient's records. Found whole → delivered; the preface alone → not confirmed (`bodyLost`);
  /// otherwise not confirmed (`restarted`). None is typed again (I11).
  public func recoverAfterRestart(search: any RecordedPromptSearching, now: Date) async throws -> RecoveryReport {
    let typing = snapshot.messages.filter { $0.state == .typing }
    var results: [UUID: PromptSearchResult] = [:]
    for message in typing {
      guard let attempt = message.lastAttempt else { continue }
      results[message.id] = await search.search(
        for: attempt.markers(of: message.wireID), recordedBy: attempt.recipient, since: attempt.at)
    }
    let searched = Dictionary(uniqueKeysWithValues: typing.map { ($0.id, $0.lastAttempt) })
    let ids = Set(searched.keys)
    let after = try await change(at: now) { state in
      state.messages.filter { $0.state == .typing && searched[$0.id] == $0.lastAttempt }.map { message in
        switch results[message.id] {
        case .found: .delivered(message.id, .search)
        case .prefaceOnly: .uncertain(message.id, .bodyLost)
        default: .uncertain(message.id, .restarted)
        }
      }
    }
    let settled = after.messages.filter { ids.contains($0.id) }
    return RecoveryReport(
      delivered: settled.filter { $0.state == .delivered && $0.evidence == .search },
      uncertain: settled.filter { $0.state == .uncertain })
  }

  /// A won cutover of `agent` to `successor` (I2). It records the successor's generation as the agent's
  /// floor: nothing is typed into an older generation again (I3, A3). Waiting messages stay waiting and go
  /// to the successor (the planner stamps its generation). Delivered and not-confirmed ones come back for the kickoff and
  /// `read_messages`; they are never typed again. One being typed into the predecessor is not confirmed.
  public func cutover(_ agent: AgentID, to successor: AgentRef, now: Date) async throws -> CutoverMessages {
    var interrupted: [UUID] = []
    let after = try await change(at: now) { state in
      interrupted = state.messages(to: agent)
        .filter { $0.state == .typing && $0.lastAttempt?.recipient != successor }
        .map(\.id)
      let isNewFloor = state.floor(of: agent).map { $0 < successor.generation } ?? true
      return interrupted.map { .uncertain($0, .rotated) } + (isNewFloor ? [.generationFloor(agent, successor.generation)] : [])
    }
    let messages = after.messages(to: agent)
    return CutoverMessages(
      unconfirmed: messages.filter { $0.state == .delivered || $0.state == .uncertain },
      waiting: messages.filter { $0.state == .queued },
      interrupted: interrupted.compactMap { after.message($0) })
  }

  // MARK: Owner actions and sweeps

  /// Cancel: a waiting or not-confirmed message is dropped. One being typed or already delivered can't be.
  public func cancel(_ id: UUID, now: Date) async throws {
    try await change(at: now) { state in
      guard let message = state.message(id) else { throw DeliveryRefusal.unknownMessage }
      guard message.state == .queued || message.state == .uncertain else { throw DeliveryRefusal.wrongState(message.state) }
      return [.cancelled(id)]
    }
  }

  /// Keep Delivering: the agent's run of message turns starts over (A13).
  public func keepDelivering(_ agent: AgentID, now: Date) async throws {
    try await change(at: now) { _ in [.keepDelivering(agent)] }
  }

  /// The recipient is gone for good (its pane closed, its project closed): its waiting messages fail.
  @discardableResult
  public func recipientGone(_ agent: AgentID, reason: FailureReason, now: Date) async throws -> [UUID] {
    var failed: [UUID] = []
    try await change(at: now) { state in
      failed = state.messages(to: agent).filter { $0.state == .queued }.map(\.id)
      return failed.map { .failed($0, reason) }
    }
    return failed
  }

  /// Waiting messages past their expiry expire. Returns them.
  @discardableResult
  public func expireDue(now: Date) async throws -> [UUID] {
    var expired: [UUID] = []
    try await change(at: now) { state in
      expired = state.messages.filter { $0.state == .queued && $0.message.expiresAt <= now }.map(\.id)
      return expired.map { .expired($0) }
    }
    return expired
  }
}
