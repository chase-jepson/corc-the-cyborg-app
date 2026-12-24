import AgentStateCore
import Foundation
import SessionMessaging
import XCTest

@testable import OrchestrationCore

/// Core-three F2 (A14, review-f2 MF1): two CommandOS processes on one data folder. Each shelf here is one
/// process's: a journal file's `flock` refuses a second open descriptor as it refuses another process.
final class MessageLedgerShelfTests: XCTestCase {
  private var folder: URL!
  private var layout: AgentDataLayout!
  private let project = ProjectKey(projectRoot: MessagingFixtures.projectRoot)

  override func setUpWithError() throws {
    folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-f2-shelf-\(UUID().uuidString)")
    layout = try AgentDataLayout(dataFolder: folder)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: folder)
    super.tearDown()
  }

  private actor Count {
    private(set) var value = 0
    func add() { value += 1 }
  }

  /// ⟲ A read-only shelf (a second CommandOS) never takes `ledger.lock` and prepares nothing: the
  /// serving process, opening after it, still gets the writer and sees what it writes.
  func testAReadOnlyShelfNeverTakesTheLedgerLock() async throws {
    let prepared = Count()
    let second = MessageLedgerShelf(layout: layout) { _ in await prepared.add() }
    let serving = MessageLedgerShelf(layout: layout)

    let reader = try await second.ledger(for: project, writing: false).get()
    let writer = try await serving.ledger(for: project, writing: true).get()

    let readerIsReadOnly = await reader.isReadOnly
    let writerIsReadOnly = await writer.isReadOnly
    XCTAssertTrue(readerIsReadOnly)
    XCTAssertFalse(writerIsReadOnly, "the read-only shelf took the ledger's lock")
    let preparedCount = await prepared.value
    XCTAssertEqual(preparedCount, 0)
    try await MessagingFixtures.send("hello", in: writer)
    try await reader.refresh()
    let seen = await reader.snapshot.messages.count
    XCTAssertEqual(seen, 1)
    await serving.closeAll()
  }

  /// ⟲ A writer shelf that finds the lock held gets a read-only ledger it does NOT keep: once the lock is
  /// free, asking again makes it the writer.
  func testAWriterShelfNeverKeepsAReadOnlyLedger() async throws {
    let other = MessageLedgerShelf(layout: layout)
    let shelf = MessageLedgerShelf(layout: layout)
    _ = try await other.ledger(for: project, writing: true).get()

    let first = try await shelf.ledger(for: project, writing: true).get()
    let firstIsReadOnly = await first.isReadOnly
    XCTAssertTrue(firstIsReadOnly)
    await other.closeAll()
    let again = try await shelf.ledger(for: project, writing: true).get()

    let againIsReadOnly = await again.isReadOnly
    XCTAssertFalse(againIsReadOnly, "the shelf kept the read-only ledger")
    await shelf.closeAll()
  }
}
