import Foundation
import XCTest

@testable import AgentStateCore

/// S0 #5 with the journal: load (A23), checked appends, and the cutover CAS (I1) on both journals.
final class LineageStoreTests: XCTestCase {
  private typealias L = Lineage
  private var scratch: Scratch!
  private var opened: [FileEventJournal] = []

  override func setUpWithError() throws {
    scratch = try Scratch()
  }

  override func tearDown() {
    opened.forEach { $0.close() }
    scratch?.remove()
    super.tearDown()
  }

  /// One in-memory journal and one file journal, for tests that must hold on both.
  private func journals() throws -> [any EventJournal] {
    let layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    let file = try layout.openAgentJournal(AgentID())
    opened.append(file)
    return [InMemoryEventJournal(), file]
  }

  @discardableResult
  private func stored(_ events: [LineageEvent], in journal: any EventJournal) async throws -> AgentLineage {
    try await LineageStore(journal: journal).append(events, onto: .empty, commandID: UUID())
  }

  func testAppendedEventsLoadBackAsTheSameLineage() async throws {
    for journal in try journals() {
      let store = LineageStore(journal: journal)
      let before = await store.load()
      XCTAssertEqual(before, .empty)
      let written = try await stored(L.rotationUnderWay, in: journal)
      XCTAssertEqual(written, try L.fold(L.rotationUnderWay))
      let loaded = await store.load()
      let head = try await journal.head(of: .lineage)
      XCTAssertEqual(loaded, .loaded(written))
      XCTAssertEqual(written.revision, head)
    }
  }

  /// ⟲ I1 at the journal: a cutover and a rollback race from one revision — exactly one is written,
  /// and the loser's lineage is stale (it reloads and sees the winner).
  func testACutoverAndARollbackRacingFromOneRevisionHaveOneWinner() async throws {
    for journal in try journals() {
      let underWay = try await stored(L.rotationUnderWay, in: journal)
      let store = LineageStore(journal: journal)
      let cutover = L.event(.cutoverWon(from: L.generation(1), to: L.generation(2), conversation: L.conversation("two")))
      let rollback = L.event(.rolledBack(from: L.generation(1), successor: L.generation(2), reason: "no handoff in 10 min"))

      async let left = Self.outcome { try await store.append([cutover], onto: underWay, commandID: UUID()) }
      async let right = Self.outcome { try await store.append([rollback], onto: underWay, commandID: UUID()) }
      let outcomes = await [left, right]

      XCTAssertEqual(outcomes.compactMap(\.lineage).count, 1, "\(outcomes)")
      XCTAssertEqual(outcomes.compactMap(\.conflict), [.revisionConflict(expected: underWay.revision, actual: underWay.revision + 1)])
      let winner = try XCTUnwrap(outcomes.compactMap(\.lineage).first)
      let loaded = await store.load()
      XCTAssertEqual(loaded, .loaded(winner))
    }
  }

  /// ⟲ An event the fold would refuse is never written: the journal stays as it was.
  func testAnEventTheFoldRefusesIsNeverWritten() async throws {
    for journal in try journals() {
      let launched = try await stored([L.started(1, .launch)], in: journal)
      let store = LineageStore(journal: journal)
      do {
        _ = try await store.append([L.event(.retired(L.generation(1)))], onto: launched, commandID: UUID())
        XCTFail("an inconsistent event was written")
      } catch let error as LineageError {
        guard case .inconsistent(revision: 2, _) = error else { return XCTFail("\(error)") }
      }
      let head = try await journal.head(of: .lineage)
      XCTAssertEqual(head, 1)
    }
  }

  /// A replayed append (same commandID, after a crash) writes nothing and returns the journal's lineage.
  func testAReplayedAppendReturnsTheJournalsLineage() async throws {
    for journal in try journals() {
      let store = LineageStore(journal: journal)
      let command = UUID()
      let first = try await store.append([L.started(1, .launch)], onto: .empty, commandID: command)
      let later = try await store.append([L.started(2, .relaunch)], onto: first, commandID: UUID())

      let replayed = try await store.append([L.started(1, .launch)], onto: .empty, commandID: command)
      XCTAssertEqual(replayed, later)
      let head = try await journal.head(of: .lineage)
      XCTAssertEqual(head, 2)
    }
  }

  /// ⟲ The crash case: the cutover landed, the caller reloads and retries the same command. The events
  /// no longer fit the reloaded lineage, but the journal holds the command: the answer is the journal's
  /// lineage, not a refusal a coordinator could read as a lost cutover.
  func testAReplayAfterAReloadReturnsTheJournalsLineage() async throws {
    for journal in try journals() {
      let store = LineageStore(journal: journal)
      let underWay = try await stored(L.rotationUnderWay, in: journal)
      let command = UUID()
      let cutover = L.event(.cutoverWon(from: L.generation(1), to: L.generation(2), conversation: L.conversation("two")))
      let won = try await store.append([cutover], onto: underWay, commandID: command)
      let reloaded = await store.load()
      XCTAssertEqual(reloaded, .loaded(won))

      let replayed = try await store.append([cutover], onto: won, commandID: command)
      XCTAssertEqual(replayed, won)
      do {
        _ = try await store.append([cutover], onto: won, commandID: UUID())
        XCTFail("a new cutover onto a finished rotation was accepted")
      } catch let error as LineageError {
        guard case .inconsistent = error else { return XCTFail("\(error)") }
      }
    }
  }

  /// ⟲ A retry after a crash stamps a new time. It is still a replay — on the lineage it was built on
  /// and on one reloaded since — because the changes match; nothing is written twice.
  func testARetryWithANewTimeIsStillAReplay() async throws {
    for journal in try journals() {
      let store = LineageStore(journal: journal)
      let underWay = try await stored(L.rotationUnderWay, in: journal)
      let command = UUID()
      let change = LineageChange.cutoverWon(from: L.generation(1), to: L.generation(2), conversation: L.conversation("two"))
      let won = try await store.append([L.event(change, at: 30)], onto: underWay, commandID: command)

      let retried = try await store.append([L.event(change, at: 45)], onto: underWay, commandID: command)
      let afterReload = try await store.append([L.event(change, at: 60)], onto: won, commandID: command)
      let head = try await journal.head(of: .lineage)
      XCTAssertEqual(retried, won)
      XCTAssertEqual(afterReload, won)
      XCTAssertEqual(head, won.revision)
    }
  }

  /// ⟲ A reused command id with other changes is refused — whether or not the changes fit the lineage —
  /// and nothing is written.
  func testAReusedCommandWithOtherChangesIsRefused() async throws {
    for journal in try journals() {
      let store = LineageStore(journal: journal)
      let command = UUID()
      let underWay = try await store.append(L.rotationUnderWay, onto: .empty, commandID: command)
      let cutover = L.event(.cutoverWon(from: L.generation(1), to: L.generation(2), conversation: L.conversation("two")))
      for base in [underWay, AgentLineage.empty] {
        do {
          _ = try await store.append([cutover], onto: base, commandID: command)
          XCTFail("a reused command id with other changes was accepted")
        } catch let error as JournalError {
          XCTAssertEqual(error, .commandReused)
        }
      }
      let head = try await journal.head(of: .lineage)
      XCTAssertEqual(head, underWay.revision)
    }
  }

  /// ⟲ A23: an agent saved with a journal whose journal is now empty loads as missing — automation
  /// off, agent kept — not as a fresh start.
  func testAnEmptyJournalForAnAgentThatHadOneIsMissing() async throws {
    let store = LineageStore(journal: InMemoryEventJournal())
    let fresh = await store.load()
    let expected = await store.load(expectingHistory: true)
    XCTAssertEqual(fresh, .empty)
    XCTAssertEqual(expected, .unusable(.missing))
    XCTAssertTrue(LineageProblem.missing.description.contains("automation is off"))
  }

  /// ⟲ A23: a journal that can't be read or folded loads as "automation off for this agent" with a
  /// reason — never as an error that would drop the agent, and never as an empty history.
  func testACorruptOrNewerJournalMeansAutomationOffNotNoAgent() async throws {
    let layout = try AgentDataLayout(dataFolder: scratch.folder("data"))
    let agent = AgentID()
    let journal = try layout.openAgentJournal(agent)
    opened.append(journal)
    try await stored([L.started(1, .launch)], in: journal)
    journal.close()
    try appendRaw(bytes("damaged line\n"), to: layout.lineageFile(agent))

    let damaged = await LineageStore(journal: FileEventJournal.openReadOnly(folder: layout.journalFolder(agent))).load()
    guard case .unusable(let problem) = damaged else { return XCTFail("\(damaged)") }
    XCTAssertEqual(problem, .journal(.corrupt(stream: "lineage", line: 2, reason: "it is not a journal line")))
    XCTAssertTrue(problem.description.contains("automation is off"), problem.description)

    let newer = InMemoryEventJournal()
    try await newer.append(stream: .lineage, expectedRevision: 0, commandID: UUID(), events: [bytes("{\"v\":9}")])
    let newerLoad = await LineageStore(journal: newer).load()
    XCTAssertEqual(newerLoad, .unusable(.lineage(.unsupportedVersion(revision: 1, version: 9))))
  }

  private enum Outcome {
    case lineage(AgentLineage)
    case conflict(JournalError)
    case failed(String)

    var lineage: AgentLineage? {
      if case .lineage(let lineage) = self { return lineage }
      return nil
    }

    var conflict: JournalError? {
      if case .conflict(let error) = self { return error }
      return nil
    }
  }

  private static func outcome(_ body: () async throws -> AgentLineage) async -> Outcome {
    do {
      return .lineage(try await body())
    } catch let error as JournalError {
      return .conflict(error)
    } catch {
      return .failed(String(describing: error))
    }
  }
}
