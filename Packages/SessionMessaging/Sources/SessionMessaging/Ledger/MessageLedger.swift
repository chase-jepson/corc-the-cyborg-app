import AgentStateCore
import Foundation

/// One project's message ledger (plan §3.7, §3.9): the `ledger` stream of the project's journal under
/// `messages/<project-key>/`, folded into `MessageLedgerState`. Every change is checked against the
/// state first, then appended at the state's revision (the journal's CAS), then kept.
///
/// - **Stored before anything else.** A send is durable (`queued`) before any delivery starts, and the
///   delivery loop — never the sender's retry — moves it on.
/// - **Write-ahead.** `typing` is written before the first byte reaches the recipient's pane; after a
///   crash it reads as "maybe typed": launch recovery searches the recipient's own records, and a miss
///   is `uncertain`, never typed again on its own (I11, Review Focus 3).
/// - **Delivered means recorded** (A11): only the recipient's own record of the prompt holding the wire
///   id, a search that finds one, or the recipient's acknowledgement.
/// - **One command id per write, never reused.** A write that lost the CAS is planned again on the state
///   the journal holds, under a new id; a write whose outcome is unknown (an I/O error) is settled by
///   reading the journal back and looking for its id. No command id ever comes back with other events,
///   so the journal's `commandReused` refusal can't come from here, and every change is idempotent by
///   state (a resent request, a second record of one prompt, a second ack change nothing).
///
/// Changes run one at a time, in call order; a change that waits on a search does the search first and
/// re-checks the state after. One Corc writes a project's ledger (the journal's writer lock); a
/// second one reads it, and every change there throws `JournalError.readOnly` (Review Focus 5). A journal
/// that stopped writing (its lock or its file changed outside Corc) is never written again until it
/// is opened again: `access` says so, and messages are off for the project.
///
/// Threads: the file journal blocks on `fsync`. Every journal call runs on this actor, never on the main
/// actor.
///
/// Memory: the journal keeps every payload, and this state keeps every message, for the ledger's life.
/// Bodies are capped (`MessageLimits.maximumBodyBytes`), but nothing compacts the ledger yet.
public actor MessageLedger {
  /// A change that lost the CAS this many times in a row throws the conflict.
  static let commitAttempts = 2

  public let project: ProjectKey
  public let limits: MessageLimits
  private let journal: any EventJournal
  private var state = MessageLedgerState.empty
  private var isChanging = false
  private var waitingChanges: [CheckedContinuation<Void, Never>] = []

  private init(project: ProjectKey, journal: any EventJournal, limits: MessageLimits) {
    self.project = project
    self.journal = journal
    self.limits = limits
  }

  /// The ledger `journal` holds for `project`. Throws `LedgerProblem` when it can't be read or folded:
  /// messaging is then off for the project, and the file is left as it is for a person to look at.
  public static func load(
    project: ProjectKey, journal: any EventJournal, limits: MessageLimits = .standard
  ) async throws -> MessageLedger {
    let ledger = MessageLedger(project: project, journal: journal, limits: limits)
    try await ledger.refresh()
    return ledger
  }

  /// The project's ledger under `layout`, keyed by `project` — an agent's `MessagingAgent.project`, the
  /// descriptor's project root (A25). Written by this process unless another Corc holds the
  /// project's ledger lock; then read-only. Open one per project per process and keep it: a second open
  /// in the same process is read-only too.
  public static func open(
    layout: AgentDataLayout, project: ProjectKey, limits: MessageLimits = .standard
  ) async throws -> MessageLedger {
    try await load(project: project, journal: try layout.openMessageJournal(project), limits: limits)
  }

  /// Whether this process writes the ledger, and if not, why.
  public var access: JournalAccess {
    (journal as? FileEventJournal)?.access ?? .writer
  }

  /// True when this process can't write the ledger: messages are off here.
  public var isReadOnly: Bool { !access.isWriter }

  /// Gives the ledger's writer lock up (at quit), after any change in progress; the ledger only reads
  /// from then on.
  public func close() async {
    await enter()
    defer { leave() }
    (journal as? FileEventJournal)?.close()
  }

  /// The folded state now.
  public var snapshot: MessageLedgerState { state }

  /// Reads what the journal holds past the state: another Corc's writes, for a read-only ledger.
  public func refresh() async throws {
    await enter()
    defer { leave() }
    state = try await caughtUp(state).state
  }

  // MARK: Changing

  /// Runs `plan` on the current state and writes the changes it returns as one append (none: nothing is
  /// written). Returns the state after. Lost the CAS → planned again on the journal's state, once.
  @discardableResult
  func change(at now: Date, _ plan: (MessageLedgerState) throws -> [LedgerChange]) async throws -> MessageLedgerState {
    await enter()
    defer { leave() }
    var attempt = 1
    while true {
      let changes = try plan(state)
      guard !changes.isEmpty else { return state }
      let events = changes.map { LedgerEvent(at: now, change: $0) }
      let next = try state.applying(events)
      let commandID = UUID()
      do {
        let written = try await journal.append(
          stream: .ledger, expectedRevision: state.revision, commandID: commandID,
          events: try events.map { try $0.encoded() })
        let isThisWrite = written.lowerBound == state.revision + 1 && written.upperBound == next.revision
        state = isThisWrite ? next : try await caughtUp(state).state
        return state
      } catch JournalError.revisionConflict(let expected, let actual) {
        state = try await caughtUp(state).state
        guard attempt < Self.commitAttempts else { throw JournalError.revisionConflict(expected: expected, actual: actual) }
        attempt += 1
      } catch {
        // The outcome is unknown (an I/O error mid-write) or the journal refused. Read it back: the write
        // landed when its id is there.
        if let (caught, landed) = try? await caughtUp(state, looking: commandID) {
          state = caught
          if landed { return state }
        }
        throw error
      }
    }
  }

  // MARK: Helpers

  /// `base` plus what the journal holds past it, and whether `commandID` is among those records.
  private func caughtUp(_ base: MessageLedgerState, looking commandID: UUID? = nil) async throws
    -> (state: MessageLedgerState, holds: Bool)
  {
    do {
      let records = try await journal.read(stream: .ledger, after: base.revision)
      let holds = commandID.map { id in records.contains { $0.commandID == id } } ?? false
      return (try base.folding(records), holds)
    } catch let error as JournalError {
      throw LedgerProblem.journal(error)
    } catch let error as LedgerError {
      throw LedgerProblem.ledger(error)
    }
  }

  /// One change at a time: a change that suspends on the journal keeps the next one waiting.
  private func enter() async {
    guard isChanging else {
      isChanging = true
      return
    }
    await withCheckedContinuation { waitingChanges.append($0) }
  }

  private func leave() {
    if waitingChanges.isEmpty {
      isChanging = false
    } else {
      waitingChanges.removeFirst().resume()
    }
  }
}

/// Why a project's ledger can't be used. Messaging is off for the project until a person looks.
public enum LedgerProblem: Error, Equatable, Sendable, CustomStringConvertible {
  case journal(JournalError)
  case ledger(LedgerError)

  public var description: String {
    let detail: String
    switch self {
    case .journal(let error): detail = error.description
    case .ledger(let error): detail = error.description
    }
    return "Corc can't read this project's messages (\(detail)). Messages are off for this project."
  }
}
