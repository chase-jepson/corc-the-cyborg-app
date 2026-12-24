import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionMessaging
import XCTest

@testable import OrchestrationCore

/// Core-three F2 #2, #5: what the signals tell the ledger, and the restart search over the spool.
final class MessagingEvidenceTests: XCTestCase {
  private let agent = MessagingFixtures.recipient

  private func prompt(isOwner: Bool, generation: UInt64 = 1, markers: [String] = []) -> PanePrompt {
    PanePrompt(generation: generation, at: Date(), markers: markers, promptID: "p1", source: .hook, isOwnerProven: isOwner)
  }

  /// ⟲ (A13) Only a prompt the keystroke tap proved the owner's is `.owner`: only it starts the loop
  /// guard over. Anything else is `.other`.
  func testOnlyAProvenOwnerPromptIsTheOwners() {
    XCTAssertEqual(MessagingEvidence.recordedPrompt(prompt(isOwner: true), of: agent).origin, .owner)
    XCTAssertEqual(MessagingEvidence.recordedPrompt(prompt(isOwner: false), of: agent).origin, .other)
  }

  /// ⟲ The record names the generation that made it, so a delivery is matched to the generation it was
  /// typed into (I3).
  func testTheRecordKeepsItsGenerationAndMarkers() {
    let recorded = MessagingEvidence.recordedPrompt(prompt(isOwner: false, generation: 2, markers: ["aaaabbbbccccdddd"]), of: agent)
    XCTAssertEqual(recorded.recipient, AgentRef(agentID: agent.agentID, generation: Generation(rawValue: 2)!))
    XCTAssertEqual(recorded.markers, ["aaaabbbbccccdddd"])
  }

  // MARK: The spool search (restart recovery, Retry)

  private let wire = MessageWireID("1a2b3c4d5e6f7a8b")!
  private let nonce = BodyNonce("0000beef0000beef")!

  private static let transcriptPath = "/private/tmp/commandos-f2-transcript.jsonl"

  private func line(event: String, gen: UInt64 = 1, at: Date, markers: [String] = []) -> Data {
    let stdin = try! JSONSerialization.data(withJSONObject: [
      "hook_event_name": event, "session_id": "s1", "prompt_id": "p1", "prompt": markers.joined(separator: " "),
      "transcript_path": Self.transcriptPath,
    ])
    return ClaudeHookProjection.line(stdin: stdin, event: event, agent: agent.agentID.description, generation: gen, at: at)
  }

  /// A Claude transcript user record.
  private func userRecord(_ text: String, at: Date) -> Data {
    let record: [String: Any] = [
      "type": "user", "promptId": "p1", "timestamp": ISO8601DateFormatter().string(from: at),
      "message": ["role": "user", "content": text],
    ]
    return try! JSONSerialization.data(withJSONObject: record) + Data([0x0A])
  }

  /// The generation's session start, well before the attempt: the spool covers it.
  private func started(_ since: Date) -> Data { line(event: "SessionStart", at: since.addingTimeInterval(-60)) }

  private func search(_ lines: [Data], since: Date, transcript: Data? = Data()) -> PromptSearchResult {
    search(lines, since: since) { path, eachLine in
      guard path == Self.transcriptPath, let transcript else { return false }
      for line in transcript.split(separator: 0x0A) where !line.isEmpty {
        guard eachLine(Data(line)) else { break }
      }
      return true
    }
  }

  private func search(
    _ lines: [Data], since: Date, readTranscript: SpoolPromptSearch.TranscriptReader
  ) -> PromptSearchResult {
    SpoolPromptSearch.search(
      for: DeliveryMarkers(wireID: wire, bodyNonce: nonce), recordedBy: agent, since: since, in: [lines.reduce(Data(), +)],
      readTranscript: readTranscript)
  }

  /// ⟲ The wire id with the body nonce is found; the wire id alone means the body never arrived.
  func testTheSearchTellsAWholeRecordFromThePrefaceAlone() {
    let since = Date()
    let after = since.addingTimeInterval(1)
    let whole = line(event: "UserPromptSubmit", at: after, markers: [wire.rawValue, nonce.rawValue])
    let preface = line(event: "UserPromptSubmit", at: after, markers: [wire.rawValue])
    guard case .found = search([started(since), whole], since: since) else { return XCTFail("not found") }
    guard case .prefaceOnly = search([started(since), preface], since: since) else { return XCTFail("preface only") }
  }

  /// ⟲ A record from before the typing record, or of another generation, never counts: with the spool
  /// covering the attempt and the transcript read, that is "not found".
  func testOlderRecordsAndOtherGenerationsDontCount() {
    let since = Date()
    let before = line(event: "UserPromptSubmit", at: since.addingTimeInterval(-5), markers: [wire.rawValue, nonce.rawValue])
    let otherGeneration = line(
      event: "UserPromptSubmit", gen: 2, at: since.addingTimeInterval(1), markers: [wire.rawValue, nonce.rawValue])
    XCTAssertEqual(search([started(since), before, otherGeneration], since: since), .notFound)
  }

  /// ⟲ (MF3) A record only in the generation's transcript — the hook dropped its line — is found, so
  /// Retry never types it again.
  func testARecordOnlyInTheTranscriptIsFound() {
    let since = Date()
    let transcript = userRecord("Corc message \(wire.display) from x.\n\(MessagingFixtures.framedBody(nonce: nonce.rawValue))", at: since.addingTimeInterval(1))
    guard case .found = search([started(since)], since: since, transcript: transcript) else {
      return XCTFail("the transcript's record was missed")
    }
  }

  /// ⟲ (review-f2 N3) The transcript is read from its file a chunk at a time, never whole: a record that
  /// two reads split — at any chunk size, the byte after the record's start included — is still found.
  func testATranscriptRecordSplitAcrossReadsIsFound() throws {
    let since = Date()
    let filler = userRecord("an earlier prompt of the owner's", at: since.addingTimeInterval(-30))
    let record = userRecord(
      "Corc message \(wire.display) from x.\n\(MessagingFixtures.framedBody(nonce: nonce.rawValue))", at: since.addingTimeInterval(1))
    let after = userRecord("a later prompt", at: since.addingTimeInterval(9))
    let file = URL(fileURLWithPath: "/private/tmp/commandos-n3-\(UUID().uuidString).jsonl")
    try (filler + filler + record + after).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let recordStart = 2 * filler.count

    for chunk in [1, 2, 3, 7, 64, recordStart + 1, recordStart + record.count / 2, recordStart + record.count, 1 << 20] {
      let result = search([started(since)], since: since) { path, eachLine in
        path == Self.transcriptPath && SpoolPromptSearch.readTranscript(file.path, chunkBytes: chunk, eachLine)
      }
      guard case .found = result else { return XCTFail("chunk \(chunk): \(result)") }
    }
  }

  /// ⟲ (review-cx S1) A transcript read that fails part-way (a later line over 64 MB, growth past 512 MB,
  /// a read error) proves nothing: a preface-only record it handed on before the failure never makes the
  /// result "preface only" — Retry would type the message again though the whole record may come later.
  func testAPartialTranscriptReadIsUnavailableNotPrefaceOnly() {
    let since = Date()
    let prefaceOnly = userRecord("Corc message \(wire.display) from x.", at: since.addingTimeInterval(1))
    let result = search([started(since)], since: since) { path, eachLine in
      guard path == Self.transcriptPath else { return false }
      _ = eachLine(prefaceOnly.dropLast())
      return false
    }
    guard case .unavailable = result else { return XCTFail("a partial read concluded \(result)") }
    let whole = search([started(since)], since: since) { _, eachLine in
      _ = eachLine(prefaceOnly.dropLast())
      return true
    }
    guard case .prefaceOnly = whole else { return XCTFail("a whole read lost the preface: \(whole)") }
  }

  /// ⟲ (review-cx S1b, corc1's ruling) A preface in the spool with a transcript that can't be read is
  /// "unavailable", never "preface only": the transcript may hold the whole record (the hook drops a line
  /// that stalls), so Retry never types it again on a guess.
  func testASpoolPrefaceWithAnUnreadableTranscriptIsUnavailable() {
    let since = Date()
    let preface = line(event: "UserPromptSubmit", at: since.addingTimeInterval(1), markers: [wire.rawValue])
    guard case .unavailable = search([started(since), preface], since: since, transcript: nil) else {
      return XCTFail("a spool preface with an unread transcript read as preface only")
    }
    guard case .prefaceOnly = search([started(since), preface], since: since) else {
      return XCTFail("a spool preface with a read transcript lost its preface")
    }
  }

  /// ⟲ (MF3) The spool's oldest line of the generation is newer than the attempt (older ones rolled
  /// away): "unavailable", never "not found".
  func testASpoolRolledPastTheAttemptIsUnavailable() {
    let since = Date()
    let late = line(event: "Stop", at: since.addingTimeInterval(5))
    guard case .unavailable = search([late], since: since) else { return XCTFail("a rolled-away spool read as not found") }
  }

  /// ⟲ (MF3) A transcript that can't be read leaves the search "unavailable".
  func testAnUnreadableTranscriptIsUnavailable() {
    let since = Date()
    guard case .unavailable = search([started(since)], since: since, transcript: nil) else {
      return XCTFail("an unread transcript read as not found")
    }
  }

  /// No spool to read is "unavailable", never "not found": nothing is typed again on a guess.
  func testNoSpoolIsUnavailable() async throws {
    let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-f2-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let search = SpoolPromptSearch(layout: try AgentDataLayout(dataFolder: folder))
    let result = await search.search(for: DeliveryMarkers(wireID: wire, bodyNonce: nonce), recordedBy: agent, since: Date())
    guard case .unavailable = result else { return XCTFail("\(result)") }
  }
}
