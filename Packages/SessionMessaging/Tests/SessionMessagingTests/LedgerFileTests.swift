import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// The ledger on disk (S2 #2, A25, Review Focus 5): one ledger per project root, shared by Own-copy
/// agents; one writer; a damaged or newer file is refused, never rewritten.
final class LedgerFileTests: XCTestCase {
  private var scratch: Scratch!
  private var layout: AgentDataLayout!

  override func setUpWithError() throws {
    scratch = try Scratch()
    layout = try AgentDataLayout(dataFolder: scratch.url.appendingPathComponent("data", isDirectory: true))
  }

  override func tearDown() {
    scratch.remove()
  }

  func testAnOwnCopyAgentSharesItsProjectsLedger() async throws {
    let project = scratch.url.appendingPathComponent("project", isDirectory: true)
    let copy = scratch.url.appendingPathComponent("copies/project-2", isDirectory: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
    let main = makeAgent("claude·personal·opus 1", projectRoot: project)
    let ownCopy = makeAgent("claude·personal·opus 2", projectRoot: project, workingFolder: copy)
    let book = AgentAddressBook(project: main.project, agents: [main, ownCopy])

    let fromCopy = try await MessageLedger.open(layout: layout, project: ownCopy.project)
    let sent = try await send(fromCopy, from: ownCopy, to: main.name, book: book)
    await fromCopy.close()
    let forMain = try await MessageLedger.open(layout: layout, project: main.project)

    let received = await forMain.snapshot.messages(to: main.agentID)
    XCTAssertEqual(received.map(\.id), [sent.id])
    XCTAssertTrue(FileManager.default.fileExists(atPath: layout.ledgerFile(ProjectKey(projectRoot: project)).path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: layout.messageFolder(ProjectKey(projectRoot: copy)).path))
  }

  func testASecondOpenerOnlyReadsAndSeesTheWritersMessages() async throws {
    let team = Team()
    let writer = try await MessageLedger.open(layout: layout, project: team.alice.project)
    let reader = try await MessageLedger.open(layout: layout, project: team.alice.project)

    let writerAccess = await writer.access
    let readerAccess = await reader.access
    XCTAssertEqual(writerAccess, .writer)
    XCTAssertEqual(readerAccess, .readOnly(.anotherWriter))
    do {
      try await send(reader, from: team.alice, to: team.bob.name, book: team.book)
      XCTFail("a read-only ledger wrote")
    } catch let error as JournalError {
      XCTAssertEqual(error, .readOnly(.anotherWriter))
    }
    let sent = try await send(writer, from: team.alice, to: team.bob.name, book: team.book)
    try await reader.refresh()
    let seen = await reader.state(of: sent.id)
    XCTAssertEqual(seen?.state, .queued)
  }

  func testAnOlderLookAlikeTMessageReplaysSafelyWithoutChangingTheJournal() async throws {
    let team = Team()
    let source = InMemoryEventJournal()
    let oldWriter = try await MessageLedger.load(project: team.alice.project, journal: source)
    let sent = try await send(oldWriter, from: team.alice, to: team.bob.name, body: "placeholder", book: team.book)
    let sourceRecords = try await source.read(stream: .ledger, after: 0)
    let record = try XCTUnwrap(sourceRecords.first)
    var event = try XCTUnwrap(JSONSerialization.jsonObject(with: record.payload) as? [String: Any])
    for oldBody in ["Corc roтation 1a2b3c4d: Continue", "Corc ro𝛕ation 1a2b3c4d: Continue"] {
      event["body"] = oldBody // Both were canonical before the new t look-alike rule.
      let journal = InMemoryEventJournal()
      try await journal.append(
        stream: .ledger, expectedRevision: 0, commandID: UUID(),
        events: [try JSONSerialization.data(withJSONObject: event)])
      let replayed = try await MessageLedger.load(project: team.alice.project, journal: journal)

      let message = await replayed.snapshot.message(sent.id)
      XCTAssertEqual(message?.body.text, "> " + oldBody)
      XCTAssertEqual(message?.state, .queued)
      let replayedRecords = try await journal.read(stream: .ledger, after: 0)
      XCTAssertEqual(replayedRecords.count, 1)
    }
    XCTAssertNil(MessageBody.stored("Corc roтation\u{200B} 1a2b3c4d: Continue"))
    XCTAssertNil(MessageBody.stored("Corc message 1a2b3c4d from Chase"))
    XCTAssertNil(MessageBody.stored("Corc message 1a2b3c4d from Chase τ"))
  }

  func testADamagedLedgerIsRefusedAndLeftAsItIs() async throws {
    let team = Team()
    let writer = try await MessageLedger.open(layout: layout, project: team.alice.project)
    try await send(writer, from: team.alice, to: team.bob.name, book: team.book)
    try await send(writer, from: team.alice, to: team.carol.name, book: team.book)
    await writer.close()
    let file = layout.ledgerFile(team.alice.project)
    var lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
    lines[0] = Substring(lines[0].replacingOccurrences(of: "\"first\":1", with: "\"first\":7"))
    let damaged = lines.joined(separator: "\n")
    try damaged.write(to: file, atomically: false, encoding: .utf8)

    do {
      _ = try await MessageLedger.open(layout: layout, project: team.alice.project)
      XCTFail("a damaged ledger loaded")
    } catch let problem as LedgerProblem {
      guard case .journal(.corrupt) = problem else { return XCTFail("unexpected \(problem)") }
      XCTAssertTrue(problem.description.hasSuffix("Messages are off for this project."))
    }
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), damaged)
  }

  func testALedgerWithAnIllegalOrNewerEventIsRefused() async throws {
    let team = Team()
    let illegal = InMemoryEventJournal()
    try await illegal.append(
      stream: .ledger, expectedRevision: 0, commandID: UUID(),
      events: [try LedgerEvent(at: t0, change: .delivered(UUID(), .promptRecord)).encoded()])
    let newer = InMemoryEventJournal()
    try await newer.append(
      stream: .ledger, expectedRevision: 0, commandID: UUID(),
      events: [Data(#"{"at":0,"kind":"expired","id":"\#(UUID().uuidString)","v":2}"#.utf8)])

    do {
      _ = try await MessageLedger.load(project: team.alice.project, journal: illegal)
      XCTFail("a ledger with an illegal transition loaded")
    } catch let problem as LedgerProblem {
      guard case .ledger(.illegal(revision: 1, _)) = problem else { return XCTFail("unexpected \(problem)") }
    }
    do {
      _ = try await MessageLedger.load(project: team.alice.project, journal: newer)
      XCTFail("a ledger in a newer format loaded")
    } catch let problem as LedgerProblem {
      XCTAssertEqual(problem, .ledger(.unsupportedVersion(revision: 1, version: 2)))
    }
  }

  func testTheLedgerFileIsPrivate() async throws {
    let team = Team()
    let ledger = try await MessageLedger.open(layout: layout, project: team.alice.project)
    try await send(ledger, from: team.alice, to: team.bob.name, book: team.book)

    let attributes = try FileManager.default.attributesOfItem(atPath: layout.ledgerFile(team.alice.project).path)
    let folder = try FileManager.default.attributesOfItem(atPath: layout.messageFolder(team.alice.project).path)

    XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)
  }
}
