import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// Loading a ledger grows with its size, not its square (review-s2 H5). The fold copied the whole state
/// for every event, so 4,000 messages (20,000 events) took 4.4 s in a debug build, 15 times the time of a
/// quarter of them. Timed on the same machine in the same run, so the ratio holds under load.
final class LedgerScaleTests: XCTestCase {
  /// Linear growth is 4×; the old square growth was about 15×.
  static let maximumGrowth = 8.0

  func testLoadingFourTimesTheMessagesTakesAboutFourTimesAsLong() throws {
    let team = Team()
    let small = try records(messages: 1_000, team: team)
    let large = try records(messages: 4_000, team: team)

    let smallTime = try bestFoldTime(small)
    let largeTime = try bestFoldTime(large)

    let growth = largeTime / smallTime
    print("LedgerScale: 5k events \(String(format: "%.3f", smallTime)) s, 20k events \(String(format: "%.3f", largeTime)) s, growth \(String(format: "%.1f", growth))×")
    XCTAssertLessThan(growth, Self.maximumGrowth, "loading the ledger grows faster than its size")
    XCTAssertEqual(try MessageLedgerState.fold(large).revision, UInt64(large.count))
  }

  /// The best of three folds: one slow run under load says little.
  private func bestFoldTime(_ records: [EventRecord]) throws -> TimeInterval {
    var best = TimeInterval.infinity
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      _ = try MessageLedgerState.fold(records)
      best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
    }
    return best
  }

  /// Five events per message — sent, typed, delivered, acknowledged, an owner prompt — between two agents.
  private func records(messages count: Int, team: Team) throws -> [EventRecord] {
    let body = try MessageBody.make(String(repeating: "x", count: 200)).get()
    var events: [LedgerEvent] = []
    for index in 0..<count {
      let id = UUID()
      let (sender, recipient) = index.isMultiple(of: 2) ? (team.alice, team.bob) : (team.bob, team.alice)
      let queued = QueuedMessage(
        id: id, wireID: MessageWireID.make(for: id, avoiding: []), requestID: UUID(), sender: sender.ref,
        senderName: sender.name, recipient: recipient.agentID, recipientName: recipient.name, body: body, hop: 1,
        expiresAt: t0.addingTimeInterval(86_400))
      events += [
        LedgerEvent(at: t0, change: .queued(queued)),
        LedgerEvent(at: t0, change: .typing(id, into: recipient.ref, bodyNonce: .fresh())),
        LedgerEvent(at: t0, change: .delivered(id, .promptRecord)),
        LedgerEvent(at: t0, change: .acknowledged(id, by: recipient.ref)),
        LedgerEvent(at: t0, change: .ownerPrompted(recipient.agentID)),
      ]
    }
    return try events.enumerated().map { offset, event in
      EventRecord(stream: .ledger, revision: UInt64(offset + 1), commandID: UUID(), payload: try event.encoded())
    }
  }
}
