import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionRotation

/// The rotation's turn ends (core-three F3 #1, §3.8 "capture"): the handoff request's turn and a
/// successor's first turn, read from the events the signals service hands every observer. The final
/// text is `Stop.last_assistant_message` (Codex: `task_complete.last_agent_message`): the spool line holds
/// it whole up to 1 KB, and a longer reply that holds a rotation marker is in the file the line names
/// (`ReplyCapture`, R-C1b). So the wait ends at the turn's `Stop`, with no `turn_duration`. The transcript's
/// turn, after its `turn_duration` lands, is the fallback: for a reply with no kept file, or one whose file
/// can't be read whole.
///
/// Read at the `Stop` line, answered at the turn's end. A rotation reply's file is read as soon as its `Stop`
/// line is (`PaneSignalEvent.stopReply`), so nothing that happens to that `Stop` afterwards can lose the
/// bytes. The wait is answered only at the request's CONFIRMED turn end (`ClaudeStopConfirmation`: a `Stop`
/// that a Stop hook continues is no turn end; the cutover's look reads the turn as running until then), and
/// only by what that end itself says (`RotationTurnHistory.judged`, review-rot4 MUST-1):
/// - the end's own reply holds the request's handoff: that is the handoff;
/// - it holds none, and an earlier `Stop` of the prompt did: the agent went on after its handoff — for a
///   teammate's notice or message (V1n: a second `Stop` 2.8 s later, no `UserPromptSubmit`), a Stop hook, or
///   work of its own. What it learned or did since is not in that handoff, so it is NEVER taken:
///   `.wentOnAfterItsReply`, and the run goes back to the safe point as for a turn Claude started on its own;
/// - no rotation reply at all: the end's reply as it is ("handoff not received").
/// The transcript's turn goes through the same three rules. One read with no `Stop` of its prompt known (the
/// hook line was lost) counts as over only because a later turn has begun: its handoff is stale too, and is
/// never taken (review-rot4b LOW-1).
///
/// One request, one answer: a wait is answered by the first source that has the whole reply, and that
/// answer stands — what the other source brings later is never delivered, the same text or not
/// (`answers`). With both known at once, the transcript's turn answers, as it did before files were kept:
/// its own prompt record holds the request's nonce.
///
/// Fed in order and synchronously from the App's observer (`feed`, on the main thread); a waiter returns as
/// soon as its turn is found, also when that turn ended before it asked, and promptly when its task is
/// cancelled (the coordinator owns the deadlines). `feed` reads no file: a kept reply is read, checked and
/// removed on `replyQueue`, never under `lock` — which `feed` and every wait take — and set here when done.
public final class RotationTurnWatch: TurnEndSource, @unchecked Sendable {
  /// How many answers a generation keeps: a rotation asks for one turn at a time.
  static let answerLimit = 4
  /// How often kept replies no reader came for are looked for (`sweepLeftoversIfDue`): a `Stop` that never
  /// passed on leaves its file behind.
  static let sweepSeconds: TimeInterval = 600

  private let lock = NSLock()
  private var histories: [AgentRef: RotationTurnHistory] = [:]
  private var waiters: [UUID: Waiter] = [:]
  /// The answer each wait got, newest last: a second ask for the same turn gets the same one.
  private var answers: [AgentRef: [Answer]] = [:]
  private let replies: (any CapturedReplySource)?
  /// The kept replies' reads, one at a time, in the order their `Stop`s were fed.
  private let replyQueue = DispatchQueue(label: "CommandOS.rotation-replies", qos: .utility)
  private let now: @Sendable () -> Date
  /// When leftovers were last looked for; nil before the first look.
  private var sweptAt: Date?

  private typealias Resumption = (CheckedContinuation<SessionRotation.TurnEnd, Error>, SessionRotation.TurnEnd)

  private struct Waiter {
    let agent: AgentRef
    let turn: TurnSelector
    let continuation: CheckedContinuation<SessionRotation.TurnEnd, Error>
  }

  private struct Answer {
    let turn: TurnSelector
    let end: SessionRotation.TurnEnd
  }

  /// `replies`: where kept replies are read; with none, a reply over 1 KB comes from the transcript only.
  /// Making a watch reads and removes nothing: a file is read when a `Stop` line names it, and leftovers go
  /// only when the owner asks (`sweepLeftoversIfDue`).
  public init(replies: (any CapturedReplySource)? = nil, now: @escaping @Sendable () -> Date = Date.init) {
    self.replies = replies
    self.now = now
  }

  /// Looks for kept replies no reader came for — what earlier runs left, and a `Stop` that never passed on —
  /// on the reply queue: at the first call, then at most every `sweepSeconds`. The caller asks only while the
  /// data folder may be used (the App: while the hub's data-folder check has passed, at every tick), so nothing
  /// is removed there before that check (review-rot4 S3).
  public func sweepLeftoversIfDue() {
    guard let replies, isSweepDue() else { return }
    replyQueue.async { replies.removeLeftovers() }
  }

  /// One drain's events of `agent`'s generation.
  public func feed(_ events: [PaneSignalEvent], of agent: AgentRef) {
    var unread: [AgentSignalsCore.TurnEnd] = []
    resume(
      lock.withLock {
        let history = history(of: agent)
        unread = history.unreadKeptReplies(in: events)
        histories[agent] = history.adding(events)
        return answerWaiters(of: agent)
      })
    guard let replies else { return }
    for end in unread {
      guard let capture = end.capture else { continue }
      replyQueue.async { [weak self] in
        // The file's bytes are the agent's text: they count only as the reply its `Stop` line describes.
        let whole = replies.take(capture, of: agent).flatMap(end.capturedReply(from:))
        self?.fill(capture, of: agent, with: whole)
      }
    }
  }

  /// Whether leftovers were never looked for, or `sweepSeconds` have passed since; if so, that is now.
  private func isSweepDue() -> Bool {
    lock.withLock {
      let time = now()
      if let sweptAt, time.timeIntervalSince(sweptAt) < Self.sweepSeconds { return false }
      sweptAt = time
      return true
    }
  }

  /// A kept reply was read whole (`reply`), or could not be (nil): its turn end reads whole now, or stays
  /// partial and waits for the transcript's turn.
  private func fill(_ capture: ReplyCapture.Reference, of agent: AgentRef, with reply: String?) {
    resume(
      lock.withLock {
        guard let history = histories[agent] else { return [] }
        histories[agent] = history.filling(capture, with: reply)
        return answerWaiters(of: agent)
      })
  }

  /// `agent`'s CLI exited: a turn still awaited never comes, so its wait fails now instead of at the
  /// coordinator's deadline (a successor killed during `awaitingReady` rolls back at once). On the reply queue,
  /// after the reads already queued: a `Stop` read in the drain that saw the exit has its reply on disk, and
  /// that read answers the wait first (review-rot4 L1).
  public func ended(_ agent: AgentRef) {
    replyQueue.async { [self] in
      let found: [CheckedContinuation<SessionRotation.TurnEnd, Error>] = lock.withLock {
        histories[agent] = history(of: agent).ending()
        let ready = waiters.filter { $0.value.agent == agent }
        for id in ready.keys { waiters[id] = nil }
        return ready.values.map(\.continuation)
      }
      for continuation in found { continuation.resume(returning: .failed(.sessionEnded)) }
    }
  }

  /// `agent`'s pane closed or retired: what it ran is no longer needed, nor the answers it got, nor the replies
  /// it left on disk. On the reply queue too, so it comes after an `ended` asked before it.
  public func forget(_ agent: AgentRef) {
    replyQueue.async { [self] in
      lock.withLock {
        histories[agent] = nil
        answers[agent] = nil
      }
      replies?.removeAll(of: agent)
    }
  }

  public func turnEnd(of agent: AgentRef, _ turn: TurnSelector) async throws -> SessionRotation.TurnEnd {
    let id = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        // Under the lock the cancel handler takes too: a cancel before this check is seen here, one
        // after it finds the waiter.
        let found: SessionRotation.TurnEnd?? = lock.withLock {
          if let end = end(of: turn, agent) { return .some(end) }
          if Task.isCancelled { return .some(nil) }
          waiters[id] = Waiter(agent: agent, turn: turn, continuation: continuation)
          return nil
        }
        switch found {
        case .some(.some(let end)): continuation.resume(returning: end)
        case .some(.none): continuation.resume(throwing: CancellationError())
        case .none: break
        }
      }
    } onCancel: {
      let waiter = lock.withLock { waiters.removeValue(forKey: id) }
      waiter?.continuation.resume(throwing: CancellationError())
    }
  }

  /// `agent`'s history so far. Lock held.
  private func history(of agent: AgentRef) -> RotationTurnHistory {
    histories[agent] ?? RotationTurnHistory(readsKeptReplies: replies != nil)
  }

  /// Waits for the kept-reply reads queued so far (tests).
  func waitForReplyReads() {
    replyQueue.sync {}
  }

  /// `agent`'s waits that have an answer now, each taken off the list. Lock held.
  private func answerWaiters(of agent: AgentRef) -> [Resumption] {
    var ready: [Resumption] = []
    for (id, waiter) in waiters where waiter.agent == agent {
      guard let end = end(of: waiter.turn, agent) else { continue }
      waiters[id] = nil
      ready.append((waiter.continuation, end))
    }
    return ready
  }

  /// The end of `turn`, once known: the answer already given for it, else what the history says now — which is
  /// then the answer for good. Lock held.
  private func end(of turn: TurnSelector, _ agent: AgentRef) -> SessionRotation.TurnEnd? {
    let key = Self.normalized(turn)
    if let given = answers[agent]?.last(where: { $0.turn == key }) { return given.end }
    guard let end = histories[agent]?.end(of: turn) else { return nil }
    answers[agent] = Array(((answers[agent] ?? []) + [Answer(turn: key, end: end)]).suffix(Self.answerLimit))
    return end
  }

  /// A nonce compares lowercased, as the history reads it.
  private static func normalized(_ turn: TurnSelector) -> TurnSelector {
    if case .promptHolding(let nonce) = turn { return .promptHolding(nonce.lowercased()) }
    return turn
  }

  private func resume(_ found: [Resumption]) {
    for (continuation, end) in found { continuation.resume(returning: end) }
  }
}

/// One generation's turns, as far as the rotation needs them. Pure; bounded to the newest entries.
public struct RotationTurnHistory: Sendable, Equatable {
  static let limit = 64
  /// The whole reply text the history keeps, newest first (two replies of the largest size, 4 MB each). An
  /// older reply keeps its first `TurnEnd.heldReplyBytes` and reads as partial, never as the handoff. Only a
  /// Codex reply or a Claude reply read from its kept file is long enough to be cut (a Claude line's head is
  /// 1 KB); Codex has no transcript turn to fill a reply in, so a capture that needs a cut reply fails at its
  /// deadline. The capture asks for a turn that ended just now, so it never needs an old one.
  static let wholeReplyBudget = 8 * 1024 * 1024
  /// A transcript stamp keeps whole milliseconds; a hook line's is the helper's own clock reading (as
  /// `ClaudeStopConfirmation.stampSlack`).
  static let stampSlack: TimeInterval = 0.001

  /// One `Stop`'s reply, as the history keeps it.
  struct StopReply: Sendable, Equatable {
    var promptID: String?
    /// The reply: whole, or the head its line kept.
    var text: String?
    var isWhole: Bool
    /// The file that keeps, or kept, the whole reply.
    var capture: ReplyCapture.Reference?
    /// That file is still to be read (`filling`).
    var isAwaitingRead = false
    /// The `Stop`'s own stamp.
    var at: Date
    /// The Corc ids and nonces its line found in the whole reply (`TurnEnd.replyMarkers`).
    var markers: [String] = []
    /// The whole reply's size in bytes, as its line says (`TurnEnd.replyLength`).
    var length: Int?
  }

  enum Entry: Sendable, Equatable {
    case prompt(id: String?, markers: [String])
    /// A turn Claude started on its own: a background task finished (V1h V2).
    case automaticPrompt(id: String?)
    /// A prompt folded into the running turn (V1i N(b)): its `UserPromptSubmit` with that turn's prompt id
    /// (V1j delta 2), or the transcript's record of it.
    case absorbed
    /// A Claude `Stop` line whose reply holds a rotation marker, as it was read: before its turn's end was
    /// confirmed, and whether or not that `Stop` was ever passed on (`PaneSignalEvent.stopReply`). No turn end.
    case replied(StopReply)
    /// A clean turn end, confirmed.
    case ended(StopReply)
    case failed(SessionRotation.TurnFailure)
    /// A Claude transcript turn, closed by a `turn_duration` stamped `endedAt`. `absorbsInput`: it took in a
    /// prompt while it ran.
    case transcript(promptID: String?, markers: [String], finalText: String, absorbsInput: Bool, endedAt: Date?)
  }

  private(set) var entries: [Entry] = []
  /// The CLI exited: a turn not found by now never ends.
  private(set) var hasEnded = false
  /// Entries dropped off the front; a `.first` turn that was dropped is never guessed.
  private(set) var dropped = 0
  /// Kept replies are read and filled in (`filling`); without it a reply in a file stays partial.
  let readsKeptReplies: Bool

  public init(readsKeptReplies: Bool = true) {
    self.readsKeptReplies = readsKeptReplies
  }

  func ending() -> RotationTurnHistory {
    var next = self
    next.hasEnded = true
    return next
  }

  public func adding(_ events: [PaneSignalEvent]) -> RotationTurnHistory {
    var next = self
    for event in events {
      guard let entry = next.entry(event) else { continue }
      next.entries.append(entry)
    }
    if next.entries.count > Self.limit {
      let extra = next.entries.count - Self.limit
      next.entries.removeFirst(extra)
      next.dropped += extra
    }
    next.entries = Self.boundingOlderReplies(next.entries)
    return next
  }

  /// `entries` with the whole replies past `wholeReplyBudget` (counted from the newest) cut to a head.
  static func boundingOlderReplies(_ entries: [Entry]) -> [Entry] {
    var kept = 0
    var result = entries
    for index in result.indices.reversed() {
      guard let reply = result[index].stopReply, let text = reply.text else { continue }
      let size = text.utf8.count
      if kept + size <= wholeReplyBudget || size <= TurnEnd.heldReplyBytes {
        kept += size
        continue
      }
      var cut = reply
      (cut.text, cut.isWhole, cut.isAwaitingRead) = (TurnEnd.heldHead(of: text), false, false)
      result[index] = result[index].with(cut)
    }
    return result
  }

  func entry(_ event: PaneSignalEvent) -> Entry? {
    switch event {
    case .signal(let signal):
      switch signal.kind {
      case .promptSubmitted(let id, let markers): return .prompt(id: id, markers: markers)
      case .promptRecorded(let markers): return .prompt(id: nil, markers: markers)
      case .automaticPrompt(let id), .automaticPromptRecorded(let id): return .automaticPrompt(id: id)
      // A prompt with the running turn's own id came mid-turn (V1j delta 2): that turn's `Stop` may answer it.
      case .promptAbsorbed, .midTurnPrompt: return .absorbed
      case .turnEnded(let end):
        // A Codex turn that ended with no reply — a manual `/compact` (C0b2 delta 5) — is no turn the
        // rotation waits for: never the handoff or a successor's first reply, never in their way.
        if end.turnID != nil, end.replyHead == nil { return nil }
        return .ended(stopReply(end, at: signal.at))
      case .turnFailed(let failure): return .failed(Self.failure(failure))
      default: return nil
      }
    case .stopReply(let end, let at):
      return .replied(stopReply(end, at: at))
    case .turn(let turn):
      return .transcript(
        promptID: turn.promptID, markers: turn.prompt?.markers ?? [], finalText: turn.finalText,
        absorbsInput: turn.absorbedInputs > 0, endedAt: turn.endedAt)
    case .prompt, .statusLine, .codexThreadSwitched, .codexRolloutReset, .codexGoalTurnStarted, .processExited:
      return nil
    }
  }

  /// `end`'s reply as the history keeps it. A reply in a kept file that an entry already names — its `Stop`
  /// line, read before this end was confirmed — takes what that read gave: a file is read once.
  private func stopReply(_ end: AgentSignalsCore.TurnEnd, at: Date) -> StopReply {
    let isWhole = end.replyHead != nil && end.replyLength == end.replyHead?.utf8.count
    var reply = StopReply(
      promptID: end.promptID, text: end.replyHead, isWhole: isWhole, at: at, markers: end.replyMarkers, length: end.replyLength)
    guard !isWhole, let capture = end.capture else { return reply }
    reply.capture = capture
    if let known = keptReply(capture) {
      (reply.text, reply.isWhole, reply.isAwaitingRead) = (known.text, known.isWhole, known.isAwaitingRead)
    } else {
      reply.isAwaitingRead = readsKeptReplies
    }
    return reply
  }

  /// The reply of the entry that names the kept file `capture`, if one does.
  private func keptReply(_ capture: ReplyCapture.Reference) -> StopReply? {
    entries.lazy.compactMap(\.stopReply).first { $0.capture == capture }
  }

  /// The Claude `Stop`s in `events` whose kept reply this history has not asked for yet, each file once.
  func unreadKeptReplies(in events: [PaneSignalEvent]) -> [AgentSignalsCore.TurnEnd] {
    guard readsKeptReplies else { return [] }
    var asked: [ReplyCapture.Reference] = []
    return events.compactMap { event in
      let end: AgentSignalsCore.TurnEnd
      switch event {
      case .stopReply(let found, _): end = found
      case .signal(let signal):
        guard case .turnEnded(let found) = signal.kind else { return nil }
        end = found
      default: return nil
      }
      guard let capture = end.capture, keptReply(capture) == nil, !asked.contains(capture) else { return nil }
      asked.append(capture)
      return end
    }
  }

  /// The kept reply `capture` names was read: every entry of that `Stop` has its whole reply now. With none
  /// (`text` nil) they stay partial for good, and the transcript's turn decides.
  func filling(_ capture: ReplyCapture.Reference, with text: String?) -> RotationTurnHistory {
    var next = self
    for index in entries.indices {
      guard var reply = entries[index].stopReply, reply.capture == capture else { continue }
      if let text { (reply.text, reply.isWhole) = (text, true) }
      reply.isAwaitingRead = false
      next.entries[index] = entries[index].with(reply)
    }
    next.entries = Self.boundingOlderReplies(next.entries)
    return next
  }

  static func failure(_ failure: AgentSignalsCore.TurnFailure) -> SessionRotation.TurnFailure {
    switch failure.kind {
    case .usageLimit: .usageLimit
    case .contextExhausted: .contextFull
    case .other: .other(failure.error)
    }
  }

  /// The turn's end once it is known: its whole final text, or how it failed.
  func end(of turn: TurnSelector) -> SessionRotation.TurnEnd? {
    let found: SessionRotation.TurnEnd? =
      switch turn {
      case .first: firstTurnEnd()
      case .promptHolding(let nonce): requestTurnEnd(nonce.lowercased(), nonce: nonce)
      }
    return found ?? (hasEnded ? .failed(.sessionEnded) : nil)
  }

  /// A successor's first turn — its kickoff, whose reply carries the readiness nonce — read as the handoff
  /// request's turn is (lane-cl2, V1i N(b)): its first end, never a `Stop` that may answer another prompt.
  /// After another `UserPromptSubmit` or a turn Claude started on its own, or with a prompt folded in
  /// anywhere (its record can be read after the `Stop`), the transcript's turn decides: it knows what it
  /// took in. One that took a prompt in is no reply at all, and that turn is over (the transcript's turn is
  /// read at its `turn_duration`): `.tookInAnotherPrompt`, so the run rolls back at once — A9 never
  /// watches a successor, and no later reply could confirm the handoff (lane-cl3a).
  private func firstTurnEnd() -> SessionRotation.TurnEnd? {
    guard dropped == 0 else { return nil }
    let isAbsorbing = entries.contains(.absorbed)
    var kickoffID: String?
    var isAfterAnotherPrompt = false
    for (index, entry) in entries.enumerated() {
      switch entry {
      case .failed(let failure): return .failed(failure)
      case .transcript(_, _, let text, let absorbsInput, _): return Self.firstReply(text, absorbsInput: absorbsInput)
      case .ended(let end):
        if let kickoffID, let promptID = end.promptID, promptID != kickoffID {
          isAfterAnotherPrompt = true  // another prompt's turn ended: its `UserPromptSubmit` went unread
          continue
        }
        if end.isWhole, let reply = end.text, !isAbsorbing, !isAfterAnotherPrompt { return .finished(reply) }
        return transcriptTurn(after: index, promptID: kickoffID ?? end.promptID).map {
          Self.firstReply($0.text, absorbsInput: $0.absorbsInput)
        }
      case .prompt(let id?, _):
        if kickoffID == nil { kickoffID = id } else if id != kickoffID { isAfterAnotherPrompt = true }
      case .automaticPrompt:
        isAfterAnotherPrompt = true
      case .prompt, .absorbed, .replied: continue
      }
    }
    return nil
  }

  /// A successor's first transcript turn as its readiness reply: refused for good when it took a prompt in.
  private static func firstReply(_ text: String, absorbsInput: Bool) -> SessionRotation.TurnEnd {
    absorbsInput ? .tookInAnotherPrompt : .finished(text)
  }

  /// The handoff request's turn end. `marker`: its nonce as markers compare (lowercased); `nonce`: as it was
  /// asked for, which is how the handoff's own lines spell it.
  private func requestTurnEnd(_ marker: String, nonce: String) -> SessionRotation.TurnEnd? {
    let start = entries.firstIndex {
      if case .prompt(_, let markers) = $0 { return markers.contains(marker) }
      return false
    }
    // A turn that took in another prompt (V1i N(b)) is no answer: its final reply may answer that one.
    if let transcript = requestTranscript(marker, after: start), !transcript.absorbsInput {
      return judged(transcript.text, atEnd: transcript.end, promptID: transcript.promptID, marker: marker, nonce: nonce)
    }
    guard let start, case .prompt(let promptID, _) = entries[start] else { return nil }
    // A prompt folded into the request's turn has no `Stop` of its own (V1i N(b)): the turn's one `Stop`
    // may answer it. Its transcript record can be read after that `Stop`, so one anywhere after the
    // request rules the `Stop` out; the transcript's turn, which knows what it took in, decides.
    if entries[(start + 1)...].contains(.absorbed) { return nil }
    for index in entries.indices where index > start {
      switch entries[index] {
      case .failed(let failure): return .failed(failure)
      case .ended(let end):
        if let promptID, let endedID = end.promptID, promptID != endedID { continue }
        return ownEnd(end, at: index, promptID: promptID ?? end.promptID, marker: marker, nonce: nonce)
      case .automaticPrompt, .absorbed:
        // A turn Claude started on its own before the request's end was read (its `Stop` line lost, or a
        // completion that came during it, V1h V2): every end after this may be that turn's. Its reply is
        // never the handoff — only the transcript's turn for the request's own prompt is.
        return nil
      case .prompt(let id?, _) where id != promptID:
        // Another turn's `UserPromptSubmit` before the request's end (a prompt typed while it works comes
        // with the request's own id, as `.absorbed`, V1j delta 2): the `Stop` after it may answer that
        // prompt, not the request.
        return nil
      // A `Stop` line read (`.replied`) never answers: the wait ends at a confirmed turn end only.
      case .prompt, .transcript, .replied: continue
      }
    }
    return nil
  }

  /// What the request's confirmed turn end `end` says, from its own reply; nil while that is not known whole
  /// (its kept file is still being read, or only the transcript has the reply).
  private func ownEnd(
    _ end: StopReply, at index: Int, promptID: String?, marker: String, nonce: String
  ) -> SessionRotation.TurnEnd? {
    if end.isWhole, let text = end.text {
      return judged(text, atEnd: index, promptID: promptID, marker: marker, nonce: nonce)
    }
    if end.isAwaitingRead { return nil }
    // A reply the line cut, with no file. The helper scans every reply up to its cap and keeps one that holds a
    // rotation marker (`ReplyCapture.kept`): with no file, this one holds none — so no handoff — whatever else
    // it holds, a hex run or not (review-rot4 L-A). Two replies stay unknown, and only the transcript has them:
    // one over the cap, which the helper never scanned, and one whose line names this request (its file could not
    // be kept).
    let isPlain = end.capture == nil && end.length.map { $0 <= ReplyCapture.maximumBytes } == true
      && !end.markers.contains(marker)
    if isPlain, hasEarlierRotationReply(of: promptID, holding: marker, beforeEnd: index) { return .wentOnAfterItsReply }
    return nil
  }

  /// The one decision for both sources — the confirmed end's own reply and the transcript's turn — on `text`,
  /// the reply of the request's turn as of its confirmed end `entries[end]` (nil: no `Stop` of the prompt is known;
  /// its hook line was lost) (review-rot4 MUST-1, corc's ruling):
  /// (i) it holds the request's handoff: that is the answer — unless no `Stop` of the prompt is known. Then the
  ///     turn counts as over only because a later turn has begun (`confirmedEnd`): the agent went on after this
  ///     handoff, and the cutover's look can't place its end — it would take a later end that repeats the nonce
  ///     for it (review-rot4b LOW-1). As (ii): never taken;
  /// (ii) it holds none, and an earlier `Stop` line of the prompt was a rotation reply of this request: the agent
  ///      went on after its handoff. That handoff is stale and is never taken, whatever the turn did since;
  /// (iii) no rotation reply at all: the reply as it is — the coordinator finds no handoff in it.
  private func judged(
    _ text: String, atEnd end: Int?, promptID: String?, marker: String, nonce: String
  ) -> SessionRotation.TurnEnd {
    if HandoffCapture.extract(from: text, nonce: nonce) != nil { return end == nil ? .wentOnAfterItsReply : .finished(text) }
    if hasEarlierRotationReply(of: promptID, holding: marker, beforeEnd: end) { return .wentOnAfterItsReply }
    return .finished(text)
  }

  /// Whether a `Stop` line of prompt `promptID`, read before the confirmed end `entries[end]` and not that end's
  /// own line, was a rotation reply of the request `marker`: its line named the nonce among the reply's markers
  /// (a line too long to keep its markers counts). Keyed on the line having been read, not on its file: a handoff
  /// of 1 KB or less has no file, and a file that could not be read still was a handoff written.
  private func hasEarlierRotationReply(of promptID: String?, holding marker: String, beforeEnd end: Int?) -> Bool {
    guard let promptID else { return false }
    let ended = end.flatMap { entries[$0].stopReply }
    return entries.prefix(end ?? entries.count).contains { entry in
      guard case .replied(let reply) = entry, reply.promptID == promptID else { return false }
      guard reply.markers.contains(marker) || reply.markers.isEmpty else { return false }
      // The end's own `Stop`, as its line was read: the same stamp, the same file, the same text.
      if let ended, reply.at == ended.at, reply.capture == ended.capture, reply.text == ended.text { return false }
      return true
    }
  }

  /// The transcript's turn for the request `marker` — the first one whose prompt holds it and that is that
  /// prompt's own turn end (`confirmedEnd`): its final text, whether it took in another prompt, and the
  /// confirmed end it follows (its place in `entries`; nil when no `Stop` of the prompt is known).
  private func requestTranscript(
    _ marker: String, after start: Int?
  ) -> (text: String, absorbsInput: Bool, promptID: String?, end: Int?)? {
    for entry in entries {
      guard case .transcript(let turnID, let markers, let text, let absorbsInput, let endedAt) = entry,
        markers.contains(marker), let end = confirmedEnd(of: turnID, turnEndedAt: endedAt, after: start)
      else { continue }
      return (text, absorbsInput, turnID, end.index)
    }
    return nil
  }

  /// Whether a transcript turn of prompt `turnID`, closed by a `turn_duration` stamped `endedAt`, is that
  /// prompt's own turn end — and the confirmed `Stop` it follows. Claude holds a `turn_duration` back while
  /// teammates run and appends it when the last one stops, stamped then (review-install row 14): it closes
  /// whatever turn is open at that moment, with its text so far. So the record must come at or after a
  /// CONFIRMED end of the prompt — never a `Stop` line that was only read: that `Stop` may be dropped because
  /// the turn goes on (review-rot4 hole 2). With no `Stop` of the prompt known at all — its hook line was lost
  /// — a later turn must have begun since the request: then the request's turn is over (review-cl1b), and a
  /// handoff in it is stale (`judged`). Until one of the two shows, the turn is not taken.
  private func confirmedEnd(of turnID: String?, turnEndedAt endedAt: Date?, after start: Int?) -> FollowedEnd? {
    var ends: [(index: Int, at: Date)] = []
    var hasStopLine = false
    for (index, entry) in entries.enumerated() {
      guard let stop = entry.stopReply, let turnID, stop.promptID == turnID else { continue }
      if case .ended = entry { ends.append((index, stop.at)) } else { hasStopLine = true }
    }
    if !ends.isEmpty {
      guard let endedAt else { return nil }
      let limit = endedAt.addingTimeInterval(Self.stampSlack)
      return ends.last { $0.at <= limit }.map { FollowedEnd(index: $0.index) }
    }
    guard !hasStopLine else { return nil }
    let hasLaterTurn = entries.dropFirst((start ?? -1) + 1).contains { entry in
      switch entry {
      case .automaticPrompt: true
      case .prompt(let id?, _): id != turnID
      default: false
      }
    }
    return hasLaterTurn ? FollowedEnd(index: nil) : nil
  }

  /// The turn end a transcript turn follows: a confirmed `Stop`'s place in `entries`, or none known (its hook
  /// line was lost).
  private struct FollowedEnd {
    let index: Int?
  }

  /// The first transcript turn after `index` for the prompt with `promptID` (any when nil): its final text,
  /// and whether it took in another prompt.
  private func transcriptTurn(after index: Int, promptID: String?) -> (text: String, absorbsInput: Bool)? {
    for entry in entries.dropFirst(index + 1) {
      guard case .transcript(let turnID, _, let text, let absorbsInput, _) = entry else { continue }
      if promptID == nil || turnID == nil || turnID == promptID { return (text, absorbsInput) }
    }
    return nil
  }
}

extension RotationTurnHistory.Entry {
  /// The `Stop` reply this entry holds, read at its line or at its confirmed end.
  var stopReply: RotationTurnHistory.StopReply? {
    switch self {
    case .replied(let reply), .ended(let reply): reply
    default: nil
    }
  }

  /// This entry with `reply` in place of its own; an entry that holds no reply as it is.
  func with(_ reply: RotationTurnHistory.StopReply) -> RotationTurnHistory.Entry {
    switch self {
    case .replied: .replied(reply)
    case .ended: .ended(reply)
    default: self
    }
  }
}
