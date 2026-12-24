import AgentStateCore
import Foundation
import SessionMessaging

/// Every project's message ledger in this process (core-three F2, A25, A14).
///
/// - Writing (this process serves messages): ONE writer per project, opened the first time anything
///   asks — a tool call and its resend can ask at the same moment — and kept. `prepare` runs once on it
///   before anyone gets it: launch recovery searches the recipients' records for every message caught
///   mid-type, and due messages expire (F2 #5). A project whose `ledger.lock` another process holds
///   comes back read-only and is NOT kept, so a later call tries again (review-f2 MF1).
/// - Reading (a second Corc, or automation off): the journal is opened read-only and never takes
///   `ledger.lock`; nothing is prepared, nothing is written.
///
/// Threads: opening reads (and locks) the journal file; this actor never runs on the main actor.
public actor MessageLedgerShelf {
  public typealias Opener = @Sendable (ProjectKey) async throws -> MessageLedger
  public typealias Preparer = @Sendable (MessageLedger) async -> Void

  private let openWriter: Opener
  private let openReader: Opener
  private let prepare: Preparer
  /// Writers opened or being opened; a finished one is kept only when it really writes.
  private var writers: [ProjectKey: Task<Result<MessageLedger, OpenProblem>, Never>] = [:]
  private var readers: [ProjectKey: MessageLedger] = [:]

  public init(openWriter: @escaping Opener, openReader: @escaping Opener, prepare: @escaping Preparer = { _ in }) {
    self.openWriter = openWriter
    self.openReader = openReader
    self.prepare = prepare
  }

  /// The ledgers of `layout`'s data folder.
  public init(layout: AgentDataLayout, prepare: @escaping Preparer = { _ in }) {
    self.init(
      openWriter: { try await MessageLedger.open(layout: layout, project: $0) },
      openReader: { project in
        try await MessageLedger.load(
          project: project, journal: FileEventJournal.openReadOnly(folder: layout.messageFolder(project)))
      },
      prepare: prepare)
  }

  /// `project`'s ledger, or why it can't be read. `writing`: this process serves messages and may write
  /// the ledger; otherwise it is only read. A ledger that could not be opened for writing stays off for
  /// this run: the file is left as it is for a person to look at.
  public func ledger(for project: ProjectKey, writing: Bool) async -> Result<MessageLedger, OpenProblem> {
    if let opening = writers[project] { return await opening.value }
    guard writing else { return await reader(for: project) }
    let (open, prepare) = (openWriter, prepare)
    let opening = Task {
      do {
        let ledger = try await open(project)
        if await !ledger.isReadOnly { await prepare(ledger) }
        return Result<MessageLedger, OpenProblem>.success(ledger)
      } catch {
        return .failure(OpenProblem(description: MessageDeliveryLoop.describe(error)))
      }
    }
    writers[project] = opening
    let result = await opening.value
    if case .success(let ledger) = result, await ledger.isReadOnly { writers[project] = nil }
    return result
  }

  private func reader(for project: ProjectKey) async -> Result<MessageLedger, OpenProblem> {
    if let reader = readers[project] { return .success(reader) }
    do {
      let reader = try await openReader(project)
      readers[project] = reader
      return .success(reader)
    } catch {
      return .failure(OpenProblem(description: MessageDeliveryLoop.describe(error)))
    }
  }

  /// The writers opened so far.
  public var opened: [ProjectKey: MessageLedger] {
    get async {
      var result: [ProjectKey: MessageLedger] = [:]
      for (project, opening) in writers {
        if case .success(let ledger) = await opening.value { result[project] = ledger }
      }
      return result
    }
  }

  /// At quit: every writer gives its lock up, after any change in progress.
  public func closeAll() async {
    for ledger in await opened.values { await ledger.close() }
  }

  public struct OpenProblem: Error, Sendable, Equatable, CustomStringConvertible {
    public let description: String

    public init(description: String) {
      self.description = description
    }
  }
}
