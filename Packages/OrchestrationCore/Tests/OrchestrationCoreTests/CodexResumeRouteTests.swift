import Foundation
import XCTest

@testable import OrchestrationCore

/// Live facts (codex-cli 0.157.1, 2026-09-28): `codex resume <id> --no-daemon` for a conversation
/// another process still holds shows "open in another app… r retry · f fork", and `f` forks into a NEW
/// conversation. The same resume WITHOUT the flag attaches cleanly when the holder is Codex's own
/// background server, which lets go ~60 s after its last client leaves.
final class CodexResumeRouteTests: XCTestCase {
  private let daemon: pid_t = 49_227

  func testNobodyHoldingItResumesInThePanesOwnProcess() throws {
    XCTAssertEqual(try CodexResumeRoute.decide(holders: [], daemonPID: daemon), .ownProcess)
    XCTAssertEqual(try CodexResumeRoute.decide(holders: [], daemonPID: nil), .ownProcess)
  }

  func testCodexsOwnServerHoldingItResumesThroughTheServer() throws {
    XCTAssertEqual(try CodexResumeRoute.decide(holders: [daemon], daemonPID: daemon), .throughDaemon)
  }

  func testAnyOtherHolderFailsLoudly() {
    XCTAssertThrowsError(try CodexResumeRoute.decide(holders: [123], daemonPID: daemon)) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationOpenElsewhere(.codex))
    }
  }

  func testTheServerAndAnotherProcessTogetherFailLoudly() {
    XCTAssertThrowsError(try CodexResumeRoute.decide(holders: [daemon, 123], daemonPID: daemon))
  }

  /// No verified server (no pid file, or its pid now names a different process): any holder is
  /// "another process".
  func testAHolderWithNoVerifiedServerFailsLoudly() {
    XCTAssertThrowsError(try CodexResumeRoute.decide(holders: [daemon], daemonPID: nil))
  }

  /// A conversation live in another CommandOS pane says "switch to it" — never "close it in another
  /// Codex window", even though that pane's process holds it too.
  func testAConversationLiveInCommandOSIsReportedAsRunningHereFirst() {
    XCTAssertThrowsError(
      try CodexResumeRoute.decide(
        sessionID: "abc", liveConversationIDs: ["abc"], holders: [123], daemonPID: daemon)
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationStillRunning(.codex))
    }
    XCTAssertEqual(
      try CodexResumeRoute.decide(sessionID: "abc", liveConversationIDs: ["other"], holders: [], daemonPID: daemon),
      .ownProcess)
  }

  func testTheMessageSaysWhereItIsOpenAndWhatToDo() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentResumeError.conversationOpenElsewhere(.codex)),
      "This Codex conversation is open in another Codex window. Close it there, then Relaunch.")
  }
}

final class CodexConversationFileTests: XCTestCase {
  private let id = "01a0e69d-8057-7000-8000-000000000010"

  func testRolloutAndWriterLockOfTheConversationMatch() {
    XCTAssertTrue(
      CodexConversationLocator.isFile(
        "/private/tmp/h/.codex/sessions/2026/09/28/rollout-2026-09-28T00-04-36-\(id).jsonl", ofConversation: id))
    XCTAssertTrue(
      CodexConversationLocator.isFile("/private/tmp/h/.codex/thread-writer-locks/\(id).lock", ofConversation: id))
  }

  func testOtherConversationsAndOtherFilesDoNotMatch() {
    let other = "01a0e69e-2330-7000-8000-000000000011"
    XCTAssertFalse(
      CodexConversationLocator.isFile(
        "/private/tmp/h/.codex/sessions/2026/09/28/rollout-2026-09-28T00-05-18-\(other).jsonl", ofConversation: id))
    XCTAssertFalse(CodexConversationLocator.isFile("/private/tmp/h/.codex/\(id).lock", ofConversation: id))
    XCTAssertFalse(
      CodexConversationLocator.isFile("/private/tmp/h/.codex/tui-thread-reference-capabilities/\(id)", ofConversation: id))
    XCTAssertFalse(CodexConversationLocator.isFile("/private/tmp/h/notes-\(id).jsonl", ofConversation: id))
    XCTAssertFalse(CodexConversationLocator.isFile("/private/tmp/h/rollout-x-\(id).jsonl", ofConversation: ""))
  }
}

final class CodexDaemonRecordTests: XCTestCase {
  /// `<CODEX_HOME>/app-server-daemon/daemon.pid` as codex 0.157/0.158 writes it.
  private let file = Data(
    """
    {"pid":49227,"processStartTime":"Sun Sep 27 23:39:43 2026","processIdentity":{"bootId":"C053BB71",\
    "uniqueId":445469,"startSeconds":1790573983,"startMicroseconds":581281},"executableIdentity":{"digest":[220]}}
    """.utf8)

  func testParsesPidAndStartTime() throws {
    let record = try XCTUnwrap(CodexDaemonRecord.parse(file))
    XCTAssertEqual(record, CodexDaemonRecord(pid: 49_227, startSeconds: 1_790_573_983, startMicroseconds: 581_281))
  }

  /// The pid only counts while it is the same process — started at exactly the recorded time.
  func testIdentifiesOnlyTheProcessStartedAtTheRecordedTime() throws {
    let record = try XCTUnwrap(CodexDaemonRecord.parse(file))
    XCTAssertTrue(record.identifies(startSeconds: 1_790_573_983, startMicroseconds: 581_281))
    XCTAssertFalse(record.identifies(startSeconds: 1_790_573_983, startMicroseconds: 581_282))
    XCTAssertFalse(record.identifies(startSeconds: 1_790_600_000, startMicroseconds: 581_281))
  }

  func testUnreadableRecordsAreNil() {
    XCTAssertNil(CodexDaemonRecord.parse(Data("not json".utf8)))
    XCTAssertNil(CodexDaemonRecord.parse(Data(#"{"pid":49227}"#.utf8)))
    XCTAssertNil(CodexDaemonRecord.parse(Data(#"{"pid":0,"processIdentity":{"startSeconds":1,"startMicroseconds":1}}"#.utf8)))
  }
}

final class AgentNoticeCategoryTests: XCTestCase {
  /// macOS hides notifications while CommandOS is frontmost unless the app says otherwise; only the
  /// fork alarm is shown then. Waiting alerts keep their own rule (posted only when not frontmost).
  func testOnlyAgentNoticesShowWhileTheAppIsFrontmost() {
    XCTAssertTrue(AgentNoticeCategory.showsWhileFrontmost(AgentNoticeCategory.identifier))
    XCTAssertFalse(AgentNoticeCategory.showsWhileFrontmost(""))
    XCTAssertFalse(AgentNoticeCategory.showsWhileFrontmost("waiting"))
  }
}

final class CodexResumeCheckTests: XCTestCase {
  private let id = "01a0e69d-8057-7000-8000-000000000010"
  private let fork = "01a0e69e-2330-7000-8000-000000000011"

  /// Codex opens the resumed rollout at once (live: held within 2 s, before any message).
  func testHoldingTheResumedConversationConfirms() {
    XCTAssertEqual(CodexResumeCheck.verdict(expectedID: id, heldIDs: [id]), .confirmed)
  }

  /// While Codex's "open in another app" prompt is up, the pane holds nothing yet.
  func testHoldingNothingIsStillPending() {
    XCTAssertEqual(CodexResumeCheck.verdict(expectedID: id, heldIDs: []), .pending)
  }

  /// Live: pressing `f` at that prompt made the pane hold a new id at once.
  func testHoldingOnlyAnotherConversationIsAFork() {
    XCTAssertEqual(CodexResumeCheck.verdict(expectedID: id, heldIDs: [fork]), .differentConversation)
  }

  func testHoldingTheResumedOneAmongOthersStillConfirms() {
    XCTAssertEqual(CodexResumeCheck.verdict(expectedID: id, heldIDs: [id, fork]), .confirmed)
  }

  /// Daemon route: the pane holds nothing, so a fork is seen as a NEW rollout that says it was
  /// forked from the resumed conversation (`forked_from_id`, live on 0.157.1) and started after the
  /// launch.
  func testANewRolloutForkedFromTheResumedOneAfterLaunchIsAFork() {
    let launched = Date(timeIntervalSince1970: 1_000_000)
    func meta(_ id: String, from: String?, at offset: TimeInterval) -> CodexSessionMeta {
      CodexSessionMeta(
        id: id, cwd: "/private/tmp/p", startedAt: launched.addingTimeInterval(offset), source: "cli",
        threadSource: "user", forkedFromID: from)
    }
    let metas = [
      meta(fork, from: id, at: 3),
      meta("older-fork", from: id, at: -30),
      meta("unrelated", from: nil, at: 5),
      meta("fork-of-other", from: "other", at: 5),
    ]
    XCTAssertEqual(CodexResumeCheck.forks(of: id, launchedAt: launched, in: metas), [fork])
    XCTAssertEqual(CodexResumeCheck.forks(of: id, launchedAt: launched, in: [metas[1], metas[2]]), [])
  }

  func testTheForkWarningIsPlain() {
    XCTAssertEqual(
      CodexResumeCheck.differentConversationWarning,
      "Codex opened a different conversation (a fork?). This pane is no longer the saved one.")
  }
}
