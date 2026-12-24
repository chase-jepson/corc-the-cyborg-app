import Foundation
import SessionAllocation
import XCTest

@testable import AgentStateCore

/// Builders for lineage events at whole-second times.
enum Lineage {
  static func generation(_ value: UInt64) -> Generation { Generation(rawValue: value)! }

  static func conversation(_ value: String) -> ConversationID { ConversationID(value)! }

  static func time(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_000_000 + seconds) }

  static func started(
    _ value: UInt64, _ reason: GenerationReason, conversation id: String? = nil, account: Subscription = .claudePersonal,
    at seconds: TimeInterval = 0
  ) -> LineageEvent {
    let start = GenerationStart(
      generation: generation(value), reason: reason, account: account, model: "opus", conversation: id.map(conversation))
    return LineageEvent(at: time(seconds), change: .generationStarted(start))
  }

  static func event(_ change: LineageChange, at seconds: TimeInterval = 0) -> LineageEvent {
    LineageEvent(at: time(seconds), change: change)
  }

  /// One agent: launched as generation 1, then a rotation to 2 up to (not including) its cutover.
  static let rotationUnderWay: [LineageEvent] = [
    started(1, .launch, conversation: "conversation-one"),
    event(.processAttached(generation(1), AgentProcessIdentity(pid: 101, startMicroseconds: 5))),
    event(.rotationPhase(phase: "requestingHandoff", successor: nil), at: 10),
    started(2, .rotation, at: 20),
    event(.processAttached(generation(2), AgentProcessIdentity(pid: 202, startMicroseconds: 6)), at: 21),
    event(.rotationPhase(phase: "awaitingReady", successor: generation(2)), at: 22),
  ]

  static func fold(_ events: [LineageEvent]) throws -> AgentLineage {
    try events.reduce(AgentLineage.empty) { try $0.applying($1) }
  }
}

/// S0 #5: the lineage fold.
final class AgentLineageTests: XCTestCase {
  private typealias L = Lineage

  /// ⟲ Launch → rotation → won cutover → retire: the successor is active with its own conversation
  /// (A23), the predecessor is superseded and waits to be ended by its saved process until retired.
  func testRotationFoldsToTheSuccessorWithItsConversation() throws {
    let cutover = L.event(.cutoverWon(from: L.generation(1), to: L.generation(2), conversation: L.conversation("conversation-two")), at: 30)
    let past = try L.fold(L.rotationUnderWay + [cutover])

    XCTAssertEqual(past.activeGeneration, L.generation(2))
    XCTAssertNil(past.rotation)
    XCTAssertEqual(past.active?.conversation, L.conversation("conversation-two"))
    XCTAssertEqual(past.active?.predecessor, L.generation(1))
    XCTAssertEqual(past.active?.start.reason, .rotation)
    XCTAssertEqual(past.record(of: L.generation(1))?.status, .superseded)
    XCTAssertEqual(past.record(of: L.generation(1))?.conversation, L.conversation("conversation-one"))
    XCTAssertEqual(past.awaitingRetirement.map(\.generation), [L.generation(1)])
    XCTAssertEqual(past.awaitingRetirement.first?.process, AgentProcessIdentity(pid: 101, startMicroseconds: 5))
    XCTAssertEqual(past.revision, 7)

    let retired = try past.applying(L.event(.retired(L.generation(1)), at: 31))
    XCTAssertEqual(retired.awaitingRetirement, [])
    XCTAssertEqual(retired.record(of: L.generation(1))?.retiredAt, L.time(31))
    XCTAssertEqual(try retired.nextGeneration(), L.generation(3))
  }

  /// ⟲ Before cutover the predecessor is still the active generation, and the rotation shows its
  /// successor and last phase.
  func testBeforeCutoverThePredecessorStaysActive() throws {
    let underWay = try L.fold(L.rotationUnderWay)
    XCTAssertEqual(underWay.activeGeneration, L.generation(1))
    XCTAssertEqual(underWay.record(of: L.generation(2))?.status, .candidate)
    XCTAssertEqual(
      underWay.rotation,
      RotationInFlight(predecessor: L.generation(1), successor: L.generation(2), phase: "awaitingReady", since: L.time(10)))
  }

  func testRollbackKeepsThePredecessorAndTheNextTryTakesANewNumber() throws {
    let rolledBack = try L.fold(
      L.rotationUnderWay + [L.event(.rolledBack(from: L.generation(1), successor: L.generation(2), reason: "no handoff in 10 min"))])
    XCTAssertEqual(rolledBack.activeGeneration, L.generation(1))
    XCTAssertNil(rolledBack.rotation)
    XCTAssertEqual(rolledBack.record(of: L.generation(2))?.status, .rolledBack)
    XCTAssertEqual(rolledBack.awaitingRetirement.map(\.generation), [L.generation(2)])
    XCTAssertEqual(try rolledBack.nextGeneration(), L.generation(3))
    XCTAssertNoThrow(try rolledBack.applying(L.started(3, .failover, account: .codexPersonal)))
    XCTAssertThrowsError(try rolledBack.applying(L.started(2, .rotation)))
  }

  func testRelaunchSupersedesTheActiveGenerationAndKeepsTheConversation() throws {
    let lineage = try L.fold([L.started(1, .launch, conversation: "same"), L.started(2, .relaunch, conversation: "same")])
    XCTAssertEqual(lineage.activeGeneration, L.generation(2))
    XCTAssertEqual(lineage.active?.conversation, L.conversation("same"))
    XCTAssertEqual(lineage.record(of: L.generation(1))?.status, .superseded)
    XCTAssertEqual(lineage.awaitingRetirement.map(\.generation), [L.generation(1)])
  }

  /// An agent saved before descriptor v5 is adopted at its generation, by a launch or a relaunch.
  func testAnAgentSavedBeforeTheJournalIsAdoptedAtItsGeneration() throws {
    XCTAssertEqual(try L.fold([L.started(1, .relaunch)]).activeGeneration, L.generation(1))
    XCTAssertEqual(try L.fold([L.started(4, .launch)]).activeGeneration, L.generation(4))
  }

  /// A Codex generation binds its conversation after start; a superseded one can no longer.
  func testAConversationIsBoundAfterStart() throws {
    let lineage = try L.fold([L.started(1, .launch), L.event(.conversationBound(L.generation(1), L.conversation("rollout-1")))])
    XCTAssertEqual(lineage.active?.conversation, L.conversation("rollout-1"))
    let moved = try lineage.applying(L.started(2, .relaunch))
    XCTAssertThrowsError(try moved.applying(L.event(.conversationBound(L.generation(1), L.conversation("rollout-x")))))
  }

  /// ⟲ Events that cannot follow are refused, each with its revision.
  func testEventsThatCannotFollowAreRefused() throws {
    let launched = try L.fold([L.started(1, .launch)])
    let underWay = try L.fold(L.rotationUnderWay)
    let refusals: [(AgentLineage, LineageEvent, String)] = [
      (.empty, L.started(1, .rotation), "a first rotation"),
      (launched, L.started(1, .launch), "a second launch"),
      (launched, L.started(3, .relaunch), "a skipped number"),
      (launched, L.event(.cutoverWon(from: L.generation(1), to: L.generation(2), conversation: L.conversation("c"))), "a cutover with no rotation"),
      (underWay, L.event(.cutoverWon(from: L.generation(1), to: L.generation(3), conversation: L.conversation("c"))), "a cutover to a stranger"),
      (underWay, L.event(.cutoverWon(from: L.generation(2), to: L.generation(2), conversation: L.conversation("c"))), "a cutover from the successor"),
      (underWay, L.started(3, .failover), "a second successor"),
      (underWay, L.started(3, .relaunch), "a relaunch during a rotation"),
      (underWay, L.event(.retired(L.generation(1))), "retiring the active generation"),
      (underWay, L.event(.retired(L.generation(2))), "retiring a candidate"),
      (underWay, L.event(.processAttached(L.generation(2), AgentProcessIdentity(pid: 9, startMicroseconds: 9))), "a second process"),
      (underWay, L.event(.rolledBack(from: L.generation(1), successor: nil, reason: "x")), "a rollback that drops the successor"),
      (launched, L.event(.rolledBack(from: L.generation(1), successor: nil, reason: "x")), "a rollback with no rotation"),
      (launched, L.event(.rotationPhase(phase: "", successor: nil)), "an empty phase"),
      (launched, L.event(.retired(L.generation(7))), "retiring a stranger"),
    ]
    for (lineage, event, name) in refusals {
      XCTAssertThrowsError(try lineage.applying(event), name) { error in
        guard case .inconsistent(let revision, _)? = error as? LineageError else {
          return XCTFail("\(name): \(error)")
        }
        XCTAssertEqual(revision, lineage.revision + 1, name)
      }
    }
  }

  /// ⟲ An event in a version this build does not know refuses the fold, before anything else in it is
  /// read.
  func testAnUnknownEventVersionRefusesTheFold() throws {
    let known = try L.started(1, .launch).encoded()
    let newer = bytes("{\"v\":2,\"kind\":\"somethingNew\",\"at\":0}")
    let records = [known, newer].enumerated().map { offset, payload in
      EventRecord(stream: .lineage, revision: UInt64(offset + 1), commandID: UUID(), payload: payload)
    }
    XCTAssertThrowsError(try AgentLineage.fold(records)) { error in
      XCTAssertEqual(error as? LineageError, .unsupportedVersion(revision: 2, version: 2))
    }
    let unknown = LineageEvent(version: 2, at: L.time(0), change: .retired(L.generation(1)))
    XCTAssertThrowsError(try AgentLineage.empty.applying(unknown)) { error in
      XCTAssertEqual(error as? LineageError, .unsupportedVersion(revision: 1, version: 2))
    }
  }

  /// ⟲ A model name goes into a CLI's argv later: `opus[1m]` and `gpt-6-sol` start a generation, a
  /// leading `-` or a path does not.
  func testAModelNameMustBeSafeInArgv() throws {
    func start(model: String) -> LineageEvent {
      let start = GenerationStart(generation: .first, reason: .launch, account: .claudePersonal, model: model, conversation: nil)
      return L.event(.generationStarted(start))
    }
    for good in ["opus[1m]", "gpt-6-sol", "claude-opus-5-5"] {
      XCTAssertNoThrow(try AgentLineage.empty.applying(start(model: good)), good)
    }
    for bad in ["-m", "--model", "/usr/bin/x", "opus 1m", "opus;rm", ""] {
      XCTAssertThrowsError(try AgentLineage.empty.applying(start(model: bad)), bad)
    }
  }

  func testUnreadableEventsAndOutOfOrderRecordsAreRefused() throws {
    let garbage = EventRecord(stream: .lineage, revision: 1, commandID: UUID(), payload: bytes("{}"))
    XCTAssertThrowsError(try AgentLineage.fold([garbage])) {
      XCTAssertEqual($0 as? LineageError, .unreadable(revision: 1, reason: "it is not a lineage event"))
    }
    let skipped = EventRecord(stream: .lineage, revision: 2, commandID: UUID(), payload: try L.started(1, .launch).encoded())
    XCTAssertThrowsError(try AgentLineage.fold([skipped])) {
      XCTAssertEqual($0 as? LineageError, .outOfOrder(expected: 1, found: 2))
    }
  }

  /// Every change survives its JSON, and the JSON is flat and readable.
  func testEveryChangeRoundTripsThroughItsJSON() throws {
    let process = AgentProcessIdentity(pid: 4242, startMicroseconds: 1_700_000_000_123_456)
    let changes: [LineageChange] = [
      .generationStarted(
        GenerationStart(
          generation: L.generation(1), reason: .launch, account: .codexPersonal, model: "gpt-6-sol",
          conversation: L.conversation("c-1"))),
      .generationStarted(
        GenerationStart(generation: L.generation(2), reason: .failover, account: .claudePersonal, model: "opus", conversation: nil)),
      .processAttached(L.generation(1), process),
      .conversationBound(L.generation(1), L.conversation("rollout-9")),
      .rotationPhase(phase: "spinningUp", successor: L.generation(2)),
      .rotationPhase(phase: "pending", successor: nil),
      .cutoverWon(from: L.generation(1), to: L.generation(2), conversation: L.conversation("c-2")),
      .rolledBack(from: L.generation(1), successor: nil, reason: "the fresh session didn't start"),
      .retired(L.generation(1)),
    ]
    for change in changes {
      let event = LineageEvent(at: Date(timeIntervalSince1970: 1_759_857_300.1239), change: change)
      XCTAssertEqual(try LineageEvent.decode(try event.encoded(), revision: 1), event)
    }
    let started = L.started(2, .rotation, conversation: "c-2")
    XCTAssertEqual(
      text(try started.encoded()),
      #"{"account":{"provider":"claude","workspace":"personal"},"at":1000000000,"conversation":"c-2","generation":2,"#
        + #""kind":"generationStarted","model":"opus","reason":"rotation","v":1}"#)
  }

  func testFoldingKeepsUpWithNewRecords() throws {
    let records = try L.rotationUnderWay.enumerated().map { offset, event in
      EventRecord(stream: .lineage, revision: UInt64(offset + 1), commandID: UUID(), payload: try event.encoded())
    }
    let firstPart = try AgentLineage.fold(Array(records.prefix(2)))
    XCTAssertEqual(try firstPart.folding(Array(records.dropFirst(2))), try AgentLineage.fold(records))
    XCTAssertThrowsError(try firstPart.folding(Array(records.dropFirst(3))))
  }
}
