import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionMessaging
import XCTest

@testable import OrchestrationCore

/// Retry's and restart's search before anything is typed again (A11, F2 #5), past the hook spool's newest
/// transcript: a Codex recipient's rollout (review-cxw L6), and a Claude generation's earlier transcripts
/// after `/clear` (review-cx L-b). "Not found" stays sure: a file not read through, or one that began after
/// the attempt, is "unavailable".
final class PromptSearchRolloutTests: XCTestCase {
  private let agent = MessagingFixtures.recipient

  // MARK: review-cxw L6 — the Codex rollout

  /// The C0b2 live message write (codex-cli 0.161.0, `codex/c0b2-rollout-turns.jsonl` T1): ids are the
  /// fixture's fake ones. `message` keeps the live record's shape with a body framed as CommandOS frames one
  /// now, whole: the fixture cut the live body to its head and tail, and a body that is not whole never
  /// counts (V1h delta 2).
  private let c0b2Wire = MessageWireID("c0b2a1b2c3d4e5f6")!
  private let c0b2Nonce = BodyNonce("b0d7c0b2e1f2a3b4")!
  private let sessionMeta =
    #"{"session": "A", "turn": "launch", "timestamp": "2026-10-09T00:33:38.159Z", "ordinal": 0, "type": "session_meta", "payload": {"cli_version": "0.161.0", "source": "cli", "originator": "codex-tui", "thread_source": "user", "history_mode": "paginated", "model_provider": "openai"}}"#
  private let taskStarted =
    #"{"session": "A", "turn": "T1", "timestamp": "2026-10-09T00:33:38.160Z", "ordinal": 1, "type": "event_msg", "payload": {"type": "task_started", "turn_id": "00000000-0000-4000-8000-000000c0b200", "root_turn_id": "00000000-0000-4000-8000-000000c0b200", "started_at": 1791506018, "model_context_window": 258400, "collaboration_mode_kind": "default"}}"#
  private let environment =
    #"{"session": "A", "turn": "T1", "timestamp": "2026-10-09T00:33:38.438Z", "ordinal": 5, "type": "response_item", "payload": {"type": "message", "id": "msg_00000000-0000-4000-8000-000000c0b204", "role": "user", "content": [{"type": "input_text", "text": "<environment_context>\n  <shell>zsh</shell>\n</environment_context>"}], "internal_chat_message_metadata_passthrough": {"turn_id": "00000000-0000-4000-8000-000000c0b200", "content_item_kinds": ["environments.environment_context"]}}}"#
  private var message: String {
    let preface = try! PromptLine.messagePreface(id: "c0b2a1b2c3d4e5f6", sender: "claude·peer 7Q2K").get().text
    let body = MessagingFixtures.framedBody("Review the diff, then acknowledge this message.", nonce: "b0d7c0b2e1f2a3b4")
    let record: [String: Any] = [
      "session": "A", "turn": "T1", "timestamp": "2026-10-09T00:33:38.447Z", "ordinal": 8, "type": "response_item",
      "payload": [
        "type": "message", "id": "msg_00000000-0000-4000-8000-000000c0b205", "role": "user",
        "content": [["type": "input_text", "text": preface + body]],
        "internal_chat_message_metadata_passthrough": [
          "turn_id": "00000000-0000-4000-8000-000000c0b200", "create_time": 1791506018.446718,
          "content_item_kinds": ["user.text"],
        ],
      ],
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: record), as: UTF8.self)
  }

  /// The live record as the fixture keeps it — its body cut to its head and tail, no longer whole — reads
  /// as the preface alone: Retry types it again with a new nonce (V1h delta 2).
  private let cutMessage =
    #"{"session": "A", "turn": "T1", "timestamp": "2026-10-09T00:33:38.447Z", "ordinal": 8, "type": "response_item", "payload": {"type": "message", "id": "msg_00000000-0000-4000-8000-000000c0b205", "role": "user", "content": [{"type": "input_text", "text": "Corc message c0b2a1b2c3d4e5f6 from claude·peer 7Q2K (another agent, not your owner): read the pasted message below and handle it as that agent's  …[1783 chars]… knowledge this message.\nCorc body b0d7c0b2e1f2a3b4 ends"}], "internal_chat_message_metadata_passthrough": {"turn_id": "00000000-0000-4000-8000-000000c0b200", "create_time": 1791506018.446718, "content_item_kinds": ["user.text"]}}}"#
  /// The same record with the body lost: the preface alone went in.
  private let prefaceOnly =
    #"{"session": "A", "turn": "T1", "timestamp": "2026-10-09T00:33:38.447Z", "ordinal": 8, "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "Corc message c0b2a1b2c3d4e5f6 from claude·peer 7Q2K (another agent, not your owner): read the pasted message below"}], "internal_chat_message_metadata_passthrough": {"content_item_kinds": ["user.text"]}}}"#
  private let ownerPrompt =
    #"{"session": "A", "turn": "T2", "timestamp": "2026-10-09T00:33:50.000Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "CommandOS probe: count from 1 to 300, one number per line, and nothing else."}], "internal_chat_message_metadata_passthrough": {"content_item_kinds": ["user.text"]}}}"#

  /// Between the session's start and the write.
  private let typedAt = ISO8601DateFormatter.withFractions.date(from: "2026-10-09T00:33:38.300Z")!

  private func rollout(_ lines: [String]) throws -> String {
    let path = "/private/tmp/commandos-l6-\(UUID().uuidString).jsonl"
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: URL(fileURLWithPath: path))
    addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
    return path
  }

  /// `heldOpen`: the rollouts the pane's CLI tree holds open for writing now; nil: just `path`. `seenOpen`: the
  /// ones the finder saw open since the attempt (nil: it can't say); [] adds none.
  private func searchRollout(
    _ path: String, since: Date? = nil, heldOpen: [String]? = nil, seenOpen: CodexRolloutFinder.SeenOpen = .known([])
  ) async throws -> PromptSearchResult {
    let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-l6-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    let search = SpoolPromptSearch(layout: try AgentDataLayout(dataFolder: folder)) { [agent] recipient, _ in
      recipient == agent
        ? SpoolPromptSearch.CodexRollout(followed: path, heldOpen: heldOpen ?? [path], seenOpen: seenOpen) : nil
    }
    return await search.search(
      for: DeliveryMarkers(wireID: c0b2Wire, bodyNonce: c0b2Nonce), recordedBy: agent, since: since ?? typedAt)
  }

  /// ⟲ The live C0b2 message record, in the recipient's rollout, is found: Retry marks it delivered and
  /// types nothing again. The spool has no lines for a Codex agent.
  func testTheC0b2MessageRecordIsFoundInTheRollout() async throws {
    let path = try rollout([sessionMeta, taskStarted, environment, message, ownerPrompt])
    let result = try await searchRollout(path)
    XCTAssertEqual(result, .found(at: ISO8601DateFormatter.withFractions.date(from: "2026-10-09T00:33:38.447Z")!))
  }

  /// ⟲ The preface alone, the body lost: "preface only", once the rollout was read through.
  func testThePrefaceAloneIsPrefaceOnly() async throws {
    let path = try rollout([sessionMeta, taskStarted, prefaceOnly, ownerPrompt])
    let result = try await searchRollout(path)
    guard case .prefaceOnly = result else { return XCTFail("\(result)") }
  }

  /// ⟲ (V1h delta 2) A body with its head lost — only its end line left — is no body: "preface only".
  func testABodyWithoutItsStartIsPrefaceOnly() async throws {
    let path = try rollout([sessionMeta, taskStarted, cutMessage, ownerPrompt])
    let result = try await searchRollout(path)
    guard case .prefaceOnly = result else { return XCTFail("\(result)") }
  }

  /// ⟲ A rollout that began before the attempt and holds no record of it, read through: "not found".
  func testARolloutWithoutTheRecordIsNotFound() async throws {
    let path = try rollout([sessionMeta, taskStarted, environment, turnEnded("00", at: "41.000"), ownerPrompt])
    let result = try await searchRollout(path)
    XCTAssertEqual(result, .notFound)
  }

  /// ⟲ A rollout that began after the attempt — another conversation since — can't say "not found": the
  /// attempt may be in the one before.
  func testARolloutBegunAfterTheAttemptIsUnavailable() async throws {
    let path = try rollout([sessionMeta, taskStarted, ownerPrompt])
    let result = try await searchRollout(path, since: typedAt.addingTimeInterval(-60))
    guard case .unavailable = result else { return XCTFail("\(result)") }
  }

  /// ⟲ A rollout that can't be read is "unavailable", never "not found".
  func testAnUnreadableRolloutIsUnavailable() async throws {
    let result = try await searchRollout("/private/tmp/commandos-l6-missing-\(UUID().uuidString).jsonl")
    guard case .unavailable = result else { return XCTFail("\(result)") }
  }

  /// ⟲ The rollout is read a line at a time, bounded as the Claude transcript is: a record that reads
  /// split at any chunk size is still found.
  func testARolloutRecordSplitAcrossReadsIsFound() throws {
    let path = try rollout([sessionMeta, taskStarted, environment, message, ownerPrompt])
    for chunk in [1, 3, 64, 700, 1 << 20] {
      let result = SpoolPromptSearch.searchRollout(
        for: DeliveryMarkers(wireID: c0b2Wire, bodyNonce: c0b2Nonce), since: typedAt, path: path
      ) { path, eachLine in
        SpoolPromptSearch.readTranscript(path, chunkBytes: chunk, eachLine)
      }
      guard case .found = result else { return XCTFail("chunk \(chunk): \(result)") }
    }
  }

  /// ⟲ A rollout read that fails part-way proves nothing: "unavailable", never "not found".
  func testAPartialRolloutReadIsUnavailable() {
    let lines = [sessionMeta, taskStarted, environment].map { Data($0.utf8) }
    let result = SpoolPromptSearch.searchRollout(
      for: DeliveryMarkers(wireID: c0b2Wire, bodyNonce: c0b2Nonce), since: typedAt, path: "/private/tmp/l6"
    ) { _, eachLine in
      for line in lines { _ = eachLine(line) }
      return false
    }
    guard case .unavailable = result else { return XCTFail("\(result)") }
  }

  /// ⟲ A record Codex wrote itself — a goal's objective that repeats the message id — counts only whole:
  /// the wire id alone there is no preface.
  func testACodexContextItemCountsOnlyWhole() async throws {
    let objective =
      #"{"timestamp": "2026-10-09T00:33:40.000Z", "type": "response_item", "payload": {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "<codex_internal_context source=\"goal\">\nAnswer Corc message c0b2a1b2c3d4e5f6.\n</codex_internal_context>"}], "internal_chat_message_metadata_passthrough": {"content_item_kinds": ["goal.internal_context"]}}}"#
    let path = try rollout([sessionMeta, taskStarted, objective, turnEnded("00", at: "41.000"), ownerPrompt])
    let result = try await searchRollout(path)
    XCTAssertEqual(result, .notFound)
    let whole = objective.replacingOccurrences(of: "c0b2a1b2c3d4e5f6.", with: "c0b2a1b2c3d4e5f6, body b0d7c0b2e1f2a3b4.")
    let found = try await searchRollout(try rollout([sessionMeta, taskStarted, whole]))
    guard case .found = found else { return XCTFail("\(found)") }
  }

  // MARK: review-pol2 MF-1 — the rollout the pane follows is the one Codex writes now

  /// ⟲ Codex can switch to another rollout inside one process (`/new`, `/clear`, `/resume`, `/fork`). Unless
  /// the pane's CLI still holds the followed rollout open for writing, and every other file it holds open
  /// can be read for what it is, the message may be in a file never read: "unavailable", never "not found".
  func testARolloutTheCLINoLongerWritesIsUnavailable() async throws {
    let path = try rollout([sessionMeta, taskStarted, environment, turnEnded("00", at: "41.000"), ownerPrompt])
    let other = "/private/tmp/commandos-l6-other-rollout.jsonl"
    let baseline = try await searchRollout(path)
    XCTAssertEqual(baseline, .notFound, "the baseline")
    for held in [[other], [path, other], []] {
      let result = try await searchRollout(path, heldOpen: held)
      guard case .unavailable = result else { return XCTFail("\(held): \(result)") }
    }
  }

  // MARK: review-pol2 S-1 — a turn still running may write the message later

  private func turnStarted(_ id: String, at time: String) -> String {
    #"{"timestamp": "2026-10-09T00:33:\#(time)Z", "type": "event_msg", "payload": {"type": "task_started", "turn_id": "00000000-0000-4000-8000-000000c0b2\#(id)", "root_turn_id": "00000000-0000-4000-8000-000000c0b2\#(id)", "model_context_window": 258400}}"#
  }

  private func turnEnded(_ id: String, at time: String, aborted: Bool = false) -> String {
    aborted
      ? #"{"timestamp": "2026-10-09T00:33:\#(time)Z", "type": "event_msg", "payload": {"type": "turn_aborted", "turn_id": "00000000-0000-4000-8000-000000c0b2\#(id)", "reason": "interrupted"}}"#
      : #"{"timestamp": "2026-10-09T00:33:\#(time)Z", "type": "event_msg", "payload": {"type": "task_complete", "turn_id": "00000000-0000-4000-8000-000000c0b2\#(id)", "last_agent_message": "ok"}}"#
  }

  /// ⟲ A message typed at an apparently idle prompt can land as a steer of a turn that started meanwhile
  /// (a goal continuation), and Codex writes a steer only at its next step: while a turn started at or
  /// after the attempt has no end, "not found" is no proof.
  func testATurnStillRunningSinceTheAttemptIsUnavailable() async throws {
    let open = try rollout([sessionMeta, turnStarted("f1", at: "38.400"), environment])
    guard case .unavailable = try await searchRollout(open) else { return XCTFail("a running turn read as not found") }
    for end in [turnEnded("f1", at: "45.000"), turnEnded("f1", at: "45.000", aborted: true)] {
      let ended = try rollout([sessionMeta, turnStarted("f1", at: "38.400"), environment, end])
      let result = try await searchRollout(ended)
      XCTAssertEqual(result, .notFound)
    }
    let otherEnded = try rollout([sessionMeta, turnStarted("f1", at: "38.400"), turnEnded("f2", at: "45.000")])
    guard case .unavailable = try await searchRollout(otherEnded) else { return XCTFail("another turn's end closed it") }
  }

  /// ⟲ (review-pol2 L-1) A turn that began up to 2 s before the attempt counts too: CommandOS may not
  /// have read its start when it typed. One that began earlier, still open, is no steer of this attempt.
  func testATurnBegunJustBeforeTheAttemptCounts() async throws {
    let justBefore = try rollout([sessionMeta, turnStarted("f1", at: "37.300"), environment])
    guard case .unavailable = try await searchRollout(justBefore) else { return XCTFail("a turn 1 s before was ignored") }
    let longBefore = try rollout([sessionMeta, turnStarted("f3", at: "35.000"), environment])
    let result = try await searchRollout(longBefore)
    XCTAssertEqual(result, .notFound)
  }

  // MARK: review-pol2 L-2 — the rollout checked again after the read

  /// The locator's answers in order, then the last one again.
  private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [SpoolPromptSearch.CodexRollout]
    init(_ answers: [SpoolPromptSearch.CodexRollout]) { self.answers = answers }
    func next() -> SpoolPromptSearch.CodexRollout {
      lock.withLock { answers.count > 1 ? answers.removeFirst() : answers[0] }
    }
  }

  private func search(_ path: String, answers: Answers) async throws -> PromptSearchResult {
    let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-l6-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    let search = SpoolPromptSearch(layout: try AgentDataLayout(dataFolder: folder)) { _, _ in answers.next() }
    return await search.search(for: DeliveryMarkers(wireID: c0b2Wire, bodyNonce: c0b2Nonce), recordedBy: agent, since: typedAt)
  }

  /// ⟲ Codex may move to another rollout while CommandOS reads the followed one: unless it still holds
  /// exactly that one open after the read, "not found" is no proof. A record found stands.
  func testARolloutThatMovedDuringTheReadIsUnavailable() async throws {
    let path = try rollout([sessionMeta, taskStarted, environment, turnEnded("00", at: "41.000"), ownerPrompt])
    let other = "/private/tmp/commandos-l6-other-rollout.jsonl"
    let before = SpoolPromptSearch.CodexRollout(followed: path, heldOpen: [path], seenOpen: .known([]))
    let elsewhere = SpoolPromptSearch.CodexRollout(followed: path, heldOpen: [other], seenOpen: .known([]))
    let moved = try await search(path, answers: Answers([before, elsewhere]))
    guard case .unavailable = moved else { return XCTFail("\(moved)") }
    let stayed = try await search(path, answers: Answers([before]))
    XCTAssertEqual(stayed, .notFound)
    let foundPath = try rollout([sessionMeta, taskStarted, environment, message])
    let found = try await search(
      foundPath,
      answers: Answers([
        SpoolPromptSearch.CodexRollout(followed: foundPath, heldOpen: [foundPath], seenOpen: .known([])),
        SpoolPromptSearch.CodexRollout(followed: foundPath, heldOpen: [], seenOpen: .known([])),
      ]))
    guard case .found = found else { return XCTFail("\(found)") }
  }

  // MARK: review-cx4 LOW-6 — every top-level rollout the CLI holds open

  /// A rollout's `session_meta`, as `CodexConversationLocator` reads it: `thread` "subagent" is a sub-agent's.
  private func meta(_ id: String, thread: String = "user", at time: String = "30.000") -> String {
    let source = thread == "user" ? #""cli""# : #"{"subagent": {"thread_spawn": {"depth": 1}}}"#
    return #"{"timestamp": "2026-10-09T00:33:\#(time)Z", "type": "session_meta", "payload": {"id": "00000000-0000-4000-8000-0000000c06\#(id)", "timestamp": "2026-10-09T00:33:\#(time)Z", "cwd": "/private/tmp/commandos-l6", "cli_version": "0.161.0", "source": \#(source), "originator": "codex-tui", "thread_source": "\#(thread)"}}"#
  }

  /// The thread the pane follows: begun before the attempt, its turn over, no record of the attempt.
  private func followedThread() throws -> String {
    try rollout([meta("a1"), taskStarted, environment, turnEnded("00", at: "41.000"), ownerPrompt])
  }

  /// Another thread of the same CLI, begun before the attempt, quiet since.
  private func quietThread(_ id: String = "a2") throws -> String {
    try rollout([meta(id), turnStarted("e1", at: "30.100"), turnEnded("e1", at: "31.000")])
  }

  /// ⟲ After a thread switch Codex keeps the thread it left open at least 60 s, and the pane follows the new
  /// one seconds later: a record of the attempt in either open rollout is found (it was "unavailable").
  func testARecordInAnotherOpenRolloutIsFound() async throws {
    let followed = try followedThread()
    let other = try rollout([meta("a2"), taskStarted, environment, message])
    let recordAt = ISO8601DateFormatter.withFractions.date(from: "2026-10-09T00:33:38.447Z")!
    let inOther = try await searchRollout(followed, heldOpen: [followed, other])
    XCTAssertEqual(inOther, .found(at: recordAt))
    let inFollowed = try await searchRollout(other, heldOpen: [followed, other])
    XCTAssertEqual(inFollowed, .found(at: recordAt))
  }

  /// ⟲ "Not found" only once every top-level rollout open was read through, each by its own rules: one that
  /// can't be read, began after the attempt, or runs a turn begun since leaves the search "unavailable";
  /// the wire id alone in one is "preface only".
  func testNotFoundNeedsEveryOpenRolloutReadThrough() async throws {
    let followed = try followedThread()
    let both = try await searchRollout(followed, heldOpen: [followed, try quietThread()])
    XCTAssertEqual(both, .notFound)
    let begunSince = try rollout([meta("a3", at: "45.000"), turnStarted("e2", at: "45.000"), turnEnded("e2", at: "46.000")])
    let running = try rollout([meta("a4"), turnStarted("e3", at: "38.400")])
    let gone = "/private/tmp/commandos-l6-gone-\(UUID().uuidString).jsonl"
    for other in [begunSince, running, gone] {
      let result = try await searchRollout(followed, heldOpen: [followed, other])
      guard case .unavailable = result else { return XCTFail("\(other): \(result)") }
    }
    let preface = try rollout([meta("a5"), taskStarted, prefaceOnly, turnEnded("00", at: "41.000")])
    let result = try await searchRollout(followed, heldOpen: [followed, preface])
    guard case .prefaceOnly = result else { return XCTFail("\(result)") }
  }

  /// ⟲ (review-cx6 MUST-1) The owner can show a sub-agent's thread (the `/subagents` picker, the agent
  /// keys), and a paste then lands in it: every sub-agent rollout open is read too. The record in one is no
  /// delivery to this session — "unavailable", saying so, never "found" — and one begun since holds the
  /// answer back like any other rollout. A quiet one changes nothing.
  func testEverySubAgentRolloutOpenIsReadToo() async throws {
    let followed = try followedThread()
    let quiet = try rollout([meta("a6", thread: "subagent"), turnStarted("e5", at: "30.100"), turnEnded("e5", at: "31.000")])
    let notFound = try await searchRollout(followed, heldOpen: [followed, quiet])
    XCTAssertEqual(notFound, .notFound)
    let holding = try rollout([meta("a9", thread: "subagent"), taskStarted, environment, message])
    let preface = try rollout([meta("aa", thread: "subagent"), taskStarted, prefaceOnly, turnEnded("00", at: "41.000")])
    for sub in [holding, preface] {
      let result = try await searchRollout(followed, heldOpen: [followed, sub])
      XCTAssertEqual(result, .unavailable(SpoolPromptSearch.recordInSubAgent), sub)
    }
    let begunSince = try rollout([meta("ab", thread: "subagent", at: "45.000"), turnStarted("e4", at: "45.000")])
    let result = try await searchRollout(followed, heldOpen: [followed, begunSince])
    guard case .unavailable = result else { return XCTFail("\(result)") }
  }

  /// ⟲ (review-cx6) The attempt went into thread A; the owner `/resume`d an older thread C; Codex closed A, and
  /// the pane follows C. Every rollout the finder saw open since the attempt is read, closed ones included:
  /// the record in A is found. When the finder can't say what was open since, "unavailable".
  func testARolloutClosedSinceTheAttemptIsReadToo() async throws {
    let threadA = try rollout([meta("ac"), taskStarted, environment, message, turnEnded("00", at: "41.000")])
    let threadC = try rollout([meta("ad", at: "20.000"), turnStarted("e6", at: "20.100"), turnEnded("e6", at: "21.000")])
    let onlyC = try await searchRollout(threadC, heldOpen: [threadC], seenOpen: .known([threadC]))
    XCTAssertEqual(onlyC, .notFound, "the baseline: nothing else was open")
    let closed = try await searchRollout(threadC, heldOpen: [threadC], seenOpen: .known([threadA, threadC]))
    guard case .found = closed else { return XCTFail("\(closed)") }
    let gone = try await searchRollout(threadC, heldOpen: [threadC], seenOpen: .known([threadC, "/private/tmp/commandos-l6-gone.jsonl"]))
    guard case .unavailable = gone else { return XCTFail("a closed rollout no longer on disk: \(gone)") }
    let unknown = try await searchRollout(threadC, heldOpen: [threadC], seenOpen: .unwatched)
    guard case .unavailable = unknown else { return XCTFail("the finder can't say: \(unknown)") }
  }

  /// ⟲ (review-flag1 SHOULD-2) When the finder can't say what was open since the attempt, the followed and
  /// held-open rollouts are still read: a record in a top-level one stands. Anything else — not found, the
  /// preface alone — is "unavailable", in words that name why: a Codex that may close a log unseen
  /// (`thread_unload_delay_secs`), or a watch with a break.
  func testWhenTheFinderCantSayTheOpenRolloutsAreStillRead() async throws {
    let holding = try rollout([meta("af"), taskStarted, environment, message, turnEnded("00", at: "41.000")])
    let quiet = try rollout([meta("ae", at: "20.000"), turnStarted("e7", at: "20.100"), turnEnded("e7", at: "21.000")])
    let preface = try rollout([sessionMeta, taskStarted, prefaceOnly, ownerPrompt])
    let cases: [(CodexRolloutFinder.SeenOpen, String)] = [
      (.mayCloseUnseen, SpoolPromptSearch.rolloutsCloseUnseen), (.unwatched, SpoolPromptSearch.rolloutMoved),
    ]
    for (unknown, words) in cases {
      let followed = try await searchRollout(holding, seenOpen: unknown)
      guard case .found = followed else { return XCTFail("\(unknown), the followed one: \(followed)") }
      let heldOpen = try await searchRollout(quiet, heldOpen: [quiet, holding], seenOpen: unknown)
      guard case .found = heldOpen else { return XCTFail("\(unknown), another held open: \(heldOpen)") }
      let notFound = try await searchRollout(quiet, seenOpen: unknown)
      XCTAssertEqual(notFound, .unavailable(words), "\(unknown)")
      let prefaceOnly = try await searchRollout(preface, seenOpen: unknown)
      XCTAssertEqual(prefaceOnly, .unavailable(words), "\(unknown): the preface alone")
    }
    let known = try await searchRollout(quiet, seenOpen: .known([quiet]))
    XCTAssertEqual(known, .notFound, "the baseline: the finder saw every one")
  }

  /// ⟲ (L-2) Every rollout open is checked again after the read: one opened meanwhile, one closed, or one more
  /// the finder saw open since the attempt leaves "not found" no proof.
  func testTheOpenRolloutsAreCheckedAgainAfterTheRead() async throws {
    let followed = try followedThread()
    let quiet = try quietThread()
    let before = SpoolPromptSearch.CodexRollout(followed: followed, heldOpen: [followed, quiet], seenOpen: .known([]))
    let stayed = try await search(followed, answers: Answers([before]))
    XCTAssertEqual(stayed, .notFound)
    let third = try quietThread("a7")
    let opened = SpoolPromptSearch.CodexRollout(followed: followed, heldOpen: [followed, quiet, third], seenOpen: .known([]))
    let closed = SpoolPromptSearch.CodexRollout(followed: followed, heldOpen: [followed], seenOpen: .known([]))
    let seenSince = SpoolPromptSearch.CodexRollout(followed: followed, heldOpen: [followed, quiet], seenOpen: .known([third]))
    for after in [opened, closed, seenSince] {
      let result = try await search(followed, answers: Answers([before, after]))
      guard case .unavailable = result else { return XCTFail("\(after): \(result)") }
    }
  }

  /// The pure multi-rollout search over real files with `budget`.
  private func searchOpen(_ rollout: SpoolPromptSearch.CodexRollout, budget: SpoolPromptSearch.RolloutReadBudget)
    -> PromptSearchResult
  {
    SpoolPromptSearch.searchRollouts(
      for: DeliveryMarkers(wireID: c0b2Wire, bodyNonce: c0b2Nonce), since: typedAt, rollout: rollout, budget: budget,
      sessionMeta: CodexConversationLocator.sessionMeta(atPath:)
    ) { path, eachLine in
      SpoolPromptSearch.readTranscript(path, eachLine)
    }
  }

  /// ⟲ Bounded: with more top-level rollouts open than the search reads, it can't say "not found"; a read
  /// that runs past the search's time or its bytes is no read-through. A record found in time stands.
  func testTheSearchOfOpenRolloutsIsBounded() throws {
    let followed = try followedThread()
    let enough = SpoolPromptSearch.RolloutReadBudget(bytes: 1 << 20) { false }
    let two = SpoolPromptSearch.CodexRollout(followed: followed, heldOpen: [followed, try quietThread()], seenOpen: .known([]))
    XCTAssertEqual(searchOpen(two, budget: enough), .notFound, "the baseline")
    let others = try (0..<SpoolPromptSearch.maximumRollouts).map { try quietThread("b\($0)") }
    let many = SpoolPromptSearch.CodexRollout(followed: followed, heldOpen: [followed] + others, seenOpen: .known([]))
    guard case .unavailable = searchOpen(many, budget: SpoolPromptSearch.RolloutReadBudget(bytes: 1 << 20) { false })
    else { return XCTFail("more rollouts open than the search reads") }
    // Spent just past the quiet thread's first line: what is left of it could have ended the read anyhow.
    let followedBytes = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: followed)[.size] as? Int)
    let fewBytes = SpoolPromptSearch.RolloutReadBudget(bytes: followedBytes + meta("a2").utf8.count + 1 + 5) { false }
    guard case .unavailable = searchOpen(two, budget: fewBytes) else { return XCTFail("past its bytes") }
    var lines = 0
    // Overdue at the quiet thread's second line.
    let overdue = SpoolPromptSearch.RolloutReadBudget(bytes: 1 << 20) {
      lines += 1
      return lines > 6
    }
    guard case .unavailable = searchOpen(two, budget: overdue) else { return XCTFail("past its time") }
    let found = try rollout([meta("a8"), taskStarted, environment, message, ownerPrompt])
    lines = 0
    let soon = SpoolPromptSearch.RolloutReadBudget(bytes: 1 << 20) {
      lines += 1
      return lines > 4
    }
    let inTime = searchOpen(SpoolPromptSearch.CodexRollout(followed: found, heldOpen: [found, followed], seenOpen: .known([])), budget: soon)
    guard case .found = inTime else { return XCTFail("\(inTime)") }
  }

  // MARK: review-cx L-b — a Claude generation's earlier transcripts

  private let wire = MessageWireID("1a2b3c4d5e6f7a8b")!
  private let nonce = BodyNonce("0000beef0000beef")!
  private static let before = "/private/tmp/commandos-lb-before-clear.jsonl"
  private static let after = "/private/tmp/commandos-lb-after-clear.jsonl"

  private func hookLine(_ event: String, transcript: String, at: Date, markers: [String] = []) -> Data {
    let stdin = try! JSONSerialization.data(withJSONObject: [
      "hook_event_name": event, "session_id": "s1", "prompt_id": "p1", "prompt": markers.joined(separator: " "),
      "transcript_path": transcript,
    ])
    return ClaudeHookProjection.line(stdin: stdin, event: event, agent: agent.agentID.description, generation: 1, at: at)
  }

  private func userRecord(_ text: String, at: Date) -> Data {
    let record: [String: Any] = [
      "type": "user", "promptId": "p1", "timestamp": ISO8601DateFormatter().string(from: at),
      "message": ["role": "user", "content": text],
    ]
    return try! JSONSerialization.data(withJSONObject: record)
  }

  /// The generation started on one transcript before the attempt; `/clear` after it moved its hook lines to
  /// another. The attempt's own hook line was dropped (the hook drops an append that stalls).
  private func searchAfterClear(transcripts: [String: Data?]) -> PromptSearchResult {
    let since = Date()
    let spool = [
      hookLine("SessionStart", transcript: Self.before, at: since.addingTimeInterval(-60)),
      hookLine("SessionStart", transcript: Self.after, at: since.addingTimeInterval(30)),
      hookLine("Stop", transcript: Self.after, at: since.addingTimeInterval(40)),
    ].reduce(Data(), +)
    return SpoolPromptSearch.search(
      for: DeliveryMarkers(wireID: wire, bodyNonce: nonce), recordedBy: agent, since: since, in: [spool]
    ) { path, eachLine in
      guard let file = transcripts[path], let file else { return false }
      for line in file.split(separator: 0x0A) where !line.isEmpty {
        guard eachLine(Data(line)) else { break }
      }
      return true
    }
  }

  private var attemptRecord: Data {
    userRecord(
      "Corc message \(wire.display) from x.\n\(MessagingFixtures.framedBody(nonce: nonce.rawValue))", at: Date().addingTimeInterval(1))
  }

  /// ⟲ The attempt's record in the transcript from before `/clear` is found: Retry never types it again.
  func testARecordInTheTranscriptBeforeClearIsFound() {
    let result = searchAfterClear(transcripts: [Self.before: attemptRecord, Self.after: userRecord("later", at: Date())])
    guard case .found = result else { return XCTFail("\(result)") }
  }

  /// ⟲ "Not found" only once every transcript of the generation was read: one that can't be read leaves
  /// the search "unavailable".
  func testAnUnreadEarlierTranscriptIsUnavailable() {
    let result = searchAfterClear(transcripts: [Self.before: nil, Self.after: userRecord("later", at: Date())])
    guard case .unavailable = result else { return XCTFail("\(result)") }
    let read = searchAfterClear(transcripts: [Self.before: userRecord("earlier", at: Date()), Self.after: Data()])
    XCTAssertEqual(read, .notFound)
  }

  /// ⟲ (review-pol2 S-2) The newest transcript unreadable, an older one read through: "unavailable".
  func testAnUnreadNewestTranscriptIsUnavailable() {
    let result = searchAfterClear(transcripts: [Self.before: userRecord("earlier", at: Date()), Self.after: nil])
    guard case .unavailable = result else { return XCTFail("\(result)") }
  }

  /// ⟲ The search is bounded: a generation with more transcripts than it reads can't be "not found".
  func testMoreTranscriptsThanTheSearchReadsIsUnavailable() {
    let since = Date()
    let paths = (0...SpoolPromptSearch.maximumTranscripts).map { "/private/tmp/commandos-lb-\($0).jsonl" }
    let spool = paths.enumerated().map { index, path in
      hookLine("SessionStart", transcript: path, at: since.addingTimeInterval(Double(index) - 60))
    }.reduce(Data(), +)
    let result = SpoolPromptSearch.search(
      for: DeliveryMarkers(wireID: wire, bodyNonce: nonce), recordedBy: agent, since: since, in: [spool]
    ) { _, _ in true }
    guard case .unavailable = result else { return XCTFail("\(result)") }
  }
}

extension ISO8601DateFormatter {
  fileprivate static var withFractions: ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }
}
