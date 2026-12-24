import Foundation

/// What the owner may have left unsent in a pane's prompt (`DraftTracker`, lane-cx3 S3).
public enum UnsentInput: Sendable, Equatable {
  /// Text typed and not sent — or input Corc can't tell from it (fail safe).
  case draft
  /// Only an Enter no prompt record took, with nothing typed after it: a `/` command such as Codex's
  /// `/compact` (which records no prompt), or an Enter that took a completion. Corc can't see what
  /// went in, so it holds like a draft until the next prompt, or on Codex until its idle main box has
  /// stood a while (`AgentInputStateMachine.isAnswered`). A Codex `/goal` is no such Enter: its
  /// `user.goal` item takes it, as a submission does (C0b3 G1).
  case unseenEnter
}

/// What the user may have left in a pane's prompt (§3.4 rule 5, Review Focus 1; review-s1 #1 and
/// delta B). Keys, pastes and drops are draft input. A typed Enter may send the draft — but only a
/// prompt submission proves it did, so each submission consumes the OLDEST pending Enter, first in
/// first out, and only one that is still fresh:
///
/// - an Enter at an idle prompt must be followed by a submission within `matchSeconds`;
/// - an Enter during a turn stays fresh until `matchSeconds` after the next turn end. Claude 2.1.295
///   submits such a prompt at once — its `UserPromptSubmit` comes about 25 ms after the Enter, and the
///   prompt is folded into the running turn (V1i N(b)) — so that submission takes it; a CLI that runs
///   its queue at the turn end takes it then.
///
/// An Enter no submission took in time is a dud: it sent something no prompt record shows — a `/`
/// command such as Codex's `/compact` — or it accepted an `@`-file or slash-menu completion, or
/// added a line, and the text is still there. It still holds, as draft input; kept apart from typed text
/// (`pending(asOf:)`), it says so in its own words (lane-cx3 S3). A submission that finds no fresh Enter
/// (a cron prompt, a queued prompt whose Enter lapsed) consumes nothing, but waits `matchSeconds` for an
/// Enter the keystroke tap reports late; one that finds a fresh Enter takes it, whoever sent it. So a turn
/// Claude starts on its own — a background task's `<task-notification>` (V1h V2) — never comes here: the
/// machine applies it as work, not as a submission (review-i1b B13). A Claude prompt that only its transcript
/// record can tell apart — a cron fire looks typed (V1j delta 1) — can `hold` the Enter it would take
/// instead: no other submission takes it and it never lapses until the hold ends, taken or given back. An
/// Enter that answered a dialog sends nothing: one recorded at or after a dialog signal that arrives late
/// is dropped.
struct DraftTracker: Sendable, Equatable {
  static let matchSeconds: TimeInterval = 2
  static let keyLimit = 32
  /// How long after the newest key a look at Claude's input box must begin to show what that key did (lane-rsafe):
  /// an idle Claude echoes a typed key in 1.3–26 ms (2026-09-30, 2.1.285), so a second is about 40 times that.
  /// Every stamp here is wall-clock time (`Date`): a forward step of the Mac's clock between a key and a look
  /// shortens it. Rare, and accepted (review-rsafe LOW-1).
  static let boxSettleSeconds: TimeInterval = 1

  /// The newest typed input: keys, pastes, drops.
  private var lastTypedAt: Date?
  /// The newest key that is not a text edit: Esc, an arrow, Tab, a control or function key, a key the tap can't
  /// place (lane-rsafe, review-rsafe MUST-1). It may have done what no input box shows.
  private var lastOtherKeyAt: Date?
  /// The same, for a key that went to a Codex `/side` conversation's box, read from the screen as it went in. What it did stays in that conversation.
  private var lastSideBoxKeyAt: Date?
  /// The newest dud Enter.
  private var lastDudAt: Date?
  /// The newest Enter a submission consumed: it sent everything typed before it.
  private var sentThrough: Date?
  /// Enters no submission has consumed yet, oldest first.
  private var keys: [Key] = []
  /// Submissions that found no Enter yet, oldest first.
  private var unmatched: [Date] = []
  /// An unseen Enter at or before this was answered: a turn Corc typed ran to its end (`answerEnter`, CX8d).
  private var answeredEnterThrough: Date?
  /// Any input at or before this was answered: a settled look read Codex's idle main box, so nothing is left in it (`answer`, CX8d, CX8g).
  private var answeredThrough: Date?

  private struct Key: Sendable, Equatable {
    let at: Date
    let wasMidTurn: Bool
    var turnEndAfter: Date?
    /// The submission that holds this Enter until it is known whose it is (`hold`); nil for a free one.
    var heldFor: Date?

    /// Past this, no submission can have been this Enter's. A held one has none.
    var deadline: Date? {
      guard heldFor == nil else { return nil }
      let base = wasMidTurn ? turnEndAfter : at
      return base?.addingTimeInterval(DraftTracker.matchSeconds)
    }

    func isLapsed(asOf time: Date) -> Bool { deadline.map { $0 < time } ?? false }
  }

  /// The newest input that may still sit in the prompt, or nil when everything typed was sent.
  var pendingSince: Date? {
    let newest = [lastTypedAt, lastDudAt, keys.last?.at].compactMap { $0 }.max()
    guard let newest else { return nil }
    if let sentThrough, newest <= sentThrough { return nil }
    return newest
  }

  /// An unsent Enter whose window hasn't passed as of `time`: its prompt may still come.
  func hasEnterInItsWindow(asOf time: Date) -> Bool {
    keys.contains { key in !key.isLapsed(asOf: time) && (sentThrough.map { key.at > $0 } ?? true) }
  }

  /// What may still sit in the prompt as of `time`, and since when. An unseen Enter only when the newest
  /// of it is an Enter no submission took — a dud, or one whose window `time` has passed — with nothing
  /// typed after it and no other Enter still in its window. Anything else is a draft: when unsure, it is.
  func pending(asOf time: Date) -> (since: Date, kind: UnsentInput)? {
    guard let since = pendingSince else { return nil }
    let unsent = keys.filter { key in sentThrough.map { key.at > $0 } ?? true }
    guard unsent.allSatisfy({ $0.isLapsed(asOf: time) }) else { return (since, .draft) }
    let dud = ([lastDudAt] + unsent.map(\.at)).compactMap { $0 }.max()
    guard let dud, dud == since else { return (since, .draft) }
    return (since, .unseenEnter)
  }

  /// Claude's input box was seen empty by a look that began at `time` (lane-rsafe): nothing unsent is left in it.
  /// Only when everything unsent is a text edit — text typed, pasted or dropped, or a key that only erases it — and
  /// the newest of it came `settle` before the look began (`boxSettleSeconds` unless the write kind asks for more).
  /// An Enter since the last prompt went in may have sent what no record shows (a `/` command, a `!` shell line), or
  /// its prompt may still come; any other key may have picked an agent in Claude's list (← ↓), rewound (Esc Esc),
  /// toggled a mode (Shift-Tab, Tab) or stashed the prompt: the empty box says nothing of those (review-rsafe
  /// MUST-1). True when nothing is unsent.
  func isErased(seenEmptyAt time: Date, settle: TimeInterval = boxSettleSeconds) -> Bool {
    guard let since = pendingSince else { return true }
    let isUnsent = { (input: Date?) in input.map { at in self.sentThrough.map { at > $0 } ?? true } == true }
    let isOtherUnsent = !keys.isEmpty || isUnsent(lastDudAt) || isUnsent(lastOtherKeyAt) || isUnsent(lastSideBoxKeyAt)
    return !isOtherUnsent && since.addingTimeInterval(settle) <= time
  }

  /// A key went to a `/side` box, and no other key that isn't a text edit stands unsent. Any other key "may have done what no input box shows" (Plan mode by Shift-Tab, a view it
  /// switched to), so it keeps its hold.
  var isOnlySideBoxKeysUnsent: Bool {
    let isUnsent = { (input: Date?) in input.map { at in self.sentThrough.map { at > $0 } ?? true } == true }
    return isUnsent(lastSideBoxKeyAt) && !isUnsent(lastOtherKeyAt)
  }

  /// All input at or before `time` is answered, for good: no later look that can't read the box brings it back (CX8d, CX8g). It stays in `pending`: the rotation's look and the writes that stand on it ask `isAnswered`.
  mutating func answer(through time: Date) {
    answeredThrough = max(time, answeredThrough ?? time)
  }

  /// The unseen Enter at or before `time` is answered, and only that: Corc's turn took the box as it stood, and that says nothing of text (CX8d). `AgentInputStateMachine.answeredEnterKinds` ask `isEnterAnswered`.
  mutating func answerEnter(through time: Date) {
    answeredEnterThrough = max(time, answeredEnterThrough ?? time)
  }

  /// The input at `since` was answered (`answer`). Anything newer wasn't.
  func isAnswered(since: Date) -> Bool {
    answeredThrough.map { since <= $0 } ?? false
  }

  /// The unseen Enter at `since` was answered, either way. A newer one wasn't.
  func isEnterAnswered(since: Date) -> Bool {
    isAnswered(since: since) || (answeredEnterThrough.map { since <= $0 } ?? false)
  }

  /// A key, paste or drop that is no Enter. `isTextEdit`: it only typed or erased text (lane-rsafe); anything
  /// else, and anything not known to be that, is another key.
  mutating func recordDraftInput(at time: Date, isTextEdit: Bool = false, isOnSideBox: Bool = false) {
    expire(asOf: time)
    lastTypedAt = max(time, lastTypedAt ?? time)
    guard !isTextEdit else { return }
    if isOnSideBox {
      lastSideBoxKeyAt = max(time, lastSideBoxKeyAt ?? time)
    } else {
      lastOtherKeyAt = max(time, lastOtherKeyAt ?? time)
    }
  }

  /// A typed Enter that did not answer a dialog. `midTurn`: a turn was running (a queued prompt).
  mutating func recordEnter(at time: Date, midTurn: Bool) {
    expire(asOf: time)
    if let index = unmatched.firstIndex(where: { $0 >= time && $0.timeIntervalSince(time) <= Self.matchSeconds }) {
      unmatched.remove(at: index)
      sentThrough = max(time, sentThrough ?? time)
      return
    }
    keys.append(Key(at: time, wasMidTurn: midTurn, turnEndAfter: nil))
    keys.sort { $0.at < $1.at }
    while keys.count > Self.keyLimit { makeDud(keys.removeFirst()) }
  }

  /// A prompt submission: it consumes the oldest fresh Enter at or before it, if any, and returns that
  /// Enter's time (the owner's prompt proof, I1b). A held Enter is no one else's to take.
  @discardableResult
  mutating func submission(at time: Date) -> Date? {
    expire(asOf: time)
    if let index = freeKeyIndex(atOrBefore: time) {
      let key = keys.remove(at: index)
      sentThrough = max(key.at, sentThrough ?? key.at)
      return key.at
    }
    unmatched.append(time)
    return nil
  }

  /// The Enter a submission at `time` would take, left where it is: its time, and whether it was typed
  /// during a turn (its prompt may go in only at that turn's end).
  func match(forSubmissionAt time: Date) -> (at: Date, wasMidTurn: Bool)? {
    var probe = self
    probe.expire(asOf: time)
    return probe.freeKeyIndex(atOrBefore: time).map { (probe.keys[$0].at, probe.keys[$0].wasMidTurn) }
  }

  /// The submission at `time` holds the Enter it would take, until `endHold(of:isTaken:)`: no other
  /// submission takes it meanwhile, and it never lapses. Returns that Enter's time; nil when there is none
  /// (the submission then waits for a late one, as `submission(at:)` does).
  @discardableResult
  mutating func hold(forSubmissionAt time: Date) -> Date? {
    expire(asOf: time)
    guard let index = freeKeyIndex(atOrBefore: time) else {
      unmatched.append(time)
      return nil
    }
    keys[index].heldFor = time
    return keys[index].at
  }

  /// Ends the hold of the submission at `time`. `isTaken`: the Enter was its own, and goes as
  /// `submission(at:)` takes one; returns its time. Else it is given back, as if no submission had found it:
  /// a submission that came meanwhile and found no Enter takes it now, or it waits for one, or lapses.
  @discardableResult
  mutating func endHold(of time: Date, isTaken: Bool) -> Date? {
    guard let index = keys.firstIndex(where: { $0.heldFor == time }) else { return nil }
    guard isTaken else {
      let key = keys.remove(at: index)
      recordEnter(at: key.at, midTurn: key.wasMidTurn)
      if let back = keys.firstIndex(where: { $0.at == key.at && $0.heldFor == nil }) {
        keys[back].turnEndAfter = key.turnEndAfter
      }
      return nil
    }
    let key = keys.remove(at: index)
    sentThrough = max(key.at, sentThrough ?? key.at)
    return key.at
  }

  /// The oldest Enter at or before `time` that no submission holds.
  private func freeKeyIndex(atOrBefore time: Date) -> Int? {
    keys.firstIndex { $0.heldFor == nil && $0.at <= time }
  }

  /// A command's own record — Codex's `user.goal` item (C0b3 G1): it took the NEWEST Enter in the
  /// `matchSeconds` before it, and that Enter sent the whole box. Never an older one: a mid-turn Enter
  /// stays fresh until its turn ends, and a goal item with no Enter of its own (a status change, another
  /// client) would take it (review-pol2 MF-G). With none, it waits `matchSeconds` for an Enter the tap
  /// reports late, as a submission does. The Enters before the one it took go too: their box was sent
  /// or emptied before the command was typed, so none is left for the next prompt record to take
  /// first in first out in place of its own (review-pol2 MF-G).
  mutating func commandTaken(at time: Date) {
    expire(asOf: time)
    let earliest = time.addingTimeInterval(-Self.matchSeconds)
    guard let index = keys.lastIndex(where: { $0.at <= time && $0.at >= earliest }) else {
      unmatched.append(time)
      return
    }
    let key = keys.remove(at: index)
    let through = max(key.at, sentThrough ?? key.at)
    sentThrough = through
    keys.removeAll { $0.at <= through }
  }

  /// A turn end: queued Enters typed during the turn have `matchSeconds` from now to be consumed.
  mutating func turnEnded(at time: Date) {
    for index in keys.indices where keys[index].wasMidTurn && keys[index].turnEndAfter == nil && keys[index].at <= time {
      keys[index].turnEndAfter = time
    }
  }

  /// A dialog shows from `time`: an Enter at or after it answered the dialog, not the draft.
  mutating func dialogShown(at time: Date) {
    keys.removeAll { $0.at >= time }
  }

  /// Enters past their deadline become duds; submissions older than the match window stop waiting.
  private mutating func expire(asOf time: Date) {
    let isStale = { (key: Key) in key.deadline.map { $0 < time } ?? false }
    keys.filter(isStale).forEach { makeDud($0) }
    keys.removeAll(where: isStale)
    unmatched.removeAll { time.timeIntervalSince($0) > Self.matchSeconds }
  }

  private mutating func makeDud(_ key: Key) {
    lastDudAt = max(key.at, lastDudAt ?? key.at)
  }
}
