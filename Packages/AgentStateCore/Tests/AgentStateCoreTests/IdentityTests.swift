import Foundation
import XCTest

@testable import AgentStateCore

/// S0 #1: `AgentID`, `Generation`, `AgentRef`.
final class IdentityTests: XCTestCase {
  /// ⟲ The first generation is 1, `next()` counts up, and it never wraps: at the top it throws.
  func testGenerationStartsAtOneCountsUpAndRefusesOverflow() throws {
    XCTAssertEqual(Generation.first.rawValue, 1)
    XCTAssertEqual(try Generation.first.next().rawValue, 2)
    XCTAssertNil(Generation(rawValue: 0))

    let last = try XCTUnwrap(Generation(rawValue: .max))
    XCTAssertThrowsError(try last.next()) { error in
      XCTAssertEqual(error as? AgentIdentityError, .generationOverflow)
    }
  }

  /// ⟲ A generation is a bare number in JSON, and 0 is refused on the way back in.
  func testGenerationCodableRoundTripAndZeroIsRefused() throws {
    let generation = try XCTUnwrap(Generation(rawValue: 7))
    let data = try JSONEncoder().encode(generation)
    XCTAssertEqual(text(data), "7")
    XCTAssertEqual(try JSONDecoder().decode(Generation.self, from: data), generation)

    XCTAssertThrowsError(try JSONDecoder().decode(Generation.self, from: bytes("0")))
  }

  /// ⟲ An agent id is written lowercase (its folder name too) and reads back from either case.
  func testAgentIDIsLowercaseAndRoundTrips() throws {
    let id = AgentID()
    XCTAssertEqual(id.description, id.uuid.uuidString.lowercased())
    let data = try JSONEncoder().encode(id)
    XCTAssertEqual(text(data), "\"\(id.description)\"")
    XCTAssertEqual(try JSONDecoder().decode(AgentID.self, from: data), id)
    XCTAssertEqual(AgentID(id.uuid.uuidString.uppercased()), id)
    XCTAssertThrowsError(try JSONDecoder().decode(AgentID.self, from: bytes("\"not-an-id\"")))
  }

  /// ⟲ An `AgentRef` keeps both halves through JSON.
  func testAgentRefRoundTrips() throws {
    let ref = AgentRef(agentID: AgentID(), generation: try Generation.first.next())
    let decoded = try JSONDecoder().decode(AgentRef.self, from: try JSONEncoder().encode(ref))
    XCTAssertEqual(decoded, ref)
    XCTAssertEqual(decoded.generation.rawValue, 2)
  }

  func testConversationIDRefusesEmptySpacesAndControlCharacters() throws {
    XCTAssertNotNil(ConversationID("rollout-2026-10-07T12-00-00-abc"))
    XCTAssertNil(ConversationID(""))
    XCTAssertNil(ConversationID("two words"))
    XCTAssertNil(ConversationID("line\nbreak"))
    XCTAssertNil(ConversationID(String(repeating: "a", count: ConversationID.maximumLength + 1)))
    XCTAssertThrowsError(try JSONDecoder().decode(ConversationID.self, from: bytes("\"\"")))
  }

  /// ⟲ A conversation id goes into a CLI's argv later: plain letters, digits and `. _ : -`, and never a
  /// leading `-` that would read as a flag.
  func testConversationIDIsSafeInArgv() {
    XCTAssertNotNil(ConversationID("rollout-2026-10-07T12-00-00-abc"))
    XCTAssertNotNil(ConversationID("a.b_c:d-1"))
    for bad in ["-c", "--resume", "/bin/sh", "a/b", "x;y", "$(x)", "a[1]", "é", "~"] {
      XCTAssertNil(ConversationID(bad), bad)
    }
  }

  func testJournalStreamNamesStayInsideTheirFolder() {
    XCTAssertEqual(JournalStream.lineage.fileName, "lineage.log")
    XCTAssertNotNil(JournalStream("ledger-2"))
    XCTAssertNil(JournalStream(""))
    XCTAssertNil(JournalStream("../x"))
    XCTAssertNil(JournalStream("a/b"))
    XCTAssertNil(JournalStream("Upper"))
  }
}
