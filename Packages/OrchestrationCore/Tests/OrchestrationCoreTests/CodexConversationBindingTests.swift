import CommandOSShell
import Darwin
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

// MARK: Binding decision (pure)

final class CodexConversationBindTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000_000)
  private let project = "/private/tmp/project"

  private func meta(_ id: String, offset: TimeInterval = 10, thread: String? = "user") -> CodexSessionMeta {
    CodexSessionMeta(
      id: id, cwd: project, startedAt: start.addingTimeInterval(offset), source: "cli", threadSource: thread)
  }

  private func bind(
    open: [CodexSessionMeta], folder: [CodexSessionMeta], claims: CodexClaims? = CodexClaims.empty,
    processIsLive: Bool = true
  ) -> CodexConversationMatch {
    CodexConversationLocator.bind(
      openMetas: open, folderMetas: folder, projectDirectory: project, from: start,
      until: start.addingTimeInterval(600), claims: claims, processIsLive: processIsLive)
  }

  func testTheRolloutTheSessionHoldsOpenWinsOverAnAmbiguousFolder() {
    XCTAssertEqual(bind(open: [meta("mine")], folder: [meta("mine"), meta("theirs", offset: 20)]), .found("mine"))
  }

  func testTwoInteractiveRolloutsHeldOpenAreAmbiguousNotAFolderGuess() {
    XCTAssertEqual(
      bind(open: [meta("a"), meta("b")], folder: [meta("a")]), .ambiguous(["a", "b"]))
  }

  func testSubAgentRolloutsHeldOpenAreIgnored() {
    XCTAssertEqual(bind(open: [meta("mine"), meta("helper", thread: "subagent")], folder: []), .found("mine"))
  }

  func testAClaimedRolloutIsNeverBoundEvenIfHeldOpen() {
    let claims = CodexClaims(claimedIDs: ["theirs"], competingWindows: [])
    XCTAssertEqual(bind(open: [meta("theirs")], folder: [meta("theirs")], claims: claims), .none)
  }

  func testAfterExitTheFolderFallbackBindsTheOneUnclaimedCandidate() {
    let claims = CodexClaims(claimedIDs: ["theirs"], competingWindows: [])
    XCTAssertEqual(
      bind(open: [], folder: [meta("mine"), meta("theirs", offset: 20)], claims: claims, processIsLive: false),
      .found("mine"))
  }

  // H-A: while the pane runs and holds nothing open yet (booting, or the rollout not created), a Codex
  // conversation started OUTSIDE CommandOS in the same folder is the only folder candidate. Binding it
  // would be permanent — Relaunch would resume the wrong conversation.
  func testWhileTheProcessRunsAFolderCandidateIsNeverBound() {
    XCTAssertEqual(bind(open: [], folder: [meta("external", offset: 2)], claims: .empty), .none)
  }

  func testUnknownClaimsNeverBind() {
    XCTAssertEqual(bind(open: [meta("mine")], folder: [meta("mine")], claims: nil), .none)
  }
}

// MARK: Resume planner — the Codex search window never widens past a known exit

final class CodexResumeWindowTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000_000)

  func testAnUnidentifiedCodexSessionWithNoRecordedExitFailsInsteadOfSearchingUntilNow() {
    XCTAssertThrowsError(
      try AgentResumePlanner().resumeSessionID(
        provider: .codex, conversation: AgentConversation(sessionID: nil, startedAt: start),
        projectDirectory: "/private/tmp/project", endedAt: nil, liveConversationIDs: [],
        claudeTranscriptExists: { _ in false },
        codexClaims: { .empty },
        codexMetas: {
          [CodexSessionMeta(
            id: "a", cwd: "/private/tmp/project", startedAt: self.start.addingTimeInterval(10), source: "cli",
            threadSource: "user")]
        })
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationNotIdentified(.codex))
    }
  }

  func testAKnownCodexIdResumesEvenWithNoRecordedExit() throws {
    XCTAssertEqual(
      try AgentResumePlanner().resumeSessionID(
        provider: .codex, conversation: AgentConversation(sessionID: "x", startedAt: start),
        projectDirectory: "/private/tmp/project", endedAt: nil, liveConversationIDs: [],
        claudeTranscriptExists: { _ in false },
        codexClaims: { .empty }, codexMetas: { [] }),
      "x")
  }

  func testNotIdentifiedMessageIsPlain() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentResumeError.conversationNotIdentified(.codex)),
      "Corc couldn't tell which Codex conversation this session had, so it won't guess. "
        + "Run \"codex resume\" in a terminal to pick one.")
  }
}

// MARK: Tracker — binding a found id to its session

final class AgentSessionTrackerBindTests: XCTestCase {
  private let project = ProjectContext(name: "p", url: URL(fileURLWithPath: "/private/tmp/p"))
  private let started = Date(timeIntervalSince1970: 5)

  func testBindingWritesTheIdIntoTheRecordAndKeepsItsStart() {
    let tracker = AgentSessionTracker()
    let id = UUID()
    tracker.record(
      AgentSessionRecord(
        id: id, subscription: .codexPersonal, model: "m", project: project,
        conversation: AgentConversation(sessionID: nil, startedAt: started)))

    let bound = tracker.bindConversation(id, sessionID: "found")

    XCTAssertEqual(bound?.conversation, AgentConversation(sessionID: "found", startedAt: started))
    XCTAssertEqual(tracker.record(for: id)?.conversation?.sessionID, "found")
  }

  func testBindingNeverReplacesAnIdAlreadyKnown() {
    let tracker = AgentSessionTracker()
    let id = UUID()
    tracker.record(
      AgentSessionRecord(
        id: id, subscription: .codexPersonal, model: "m", project: project,
        conversation: AgentConversation(sessionID: "first", startedAt: started)))
    XCTAssertNil(tracker.bindConversation(id, sessionID: "second"))
    XCTAssertEqual(tracker.record(for: id)?.conversation?.sessionID, "first")
  }

  func testBindingAnUntrackedSessionDoesNothing() {
    XCTAssertNil(AgentSessionTracker().bindConversation(UUID(), sessionID: "x"))
  }
}

// MARK: Open files of a real process tree (a zsh child holding a file on fd 3)

final class ProcessOpenFilesTests: XCTestCase {
  private var root: URL!
  private var spawned: [Process] = []

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("open-files-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() {
    for process in spawned {
      for pid in ProcessOpenFiles.processTree(root: process.processIdentifier).reversed() { kill(pid, SIGKILL) }
      process.waitUntilExit()
    }
    try? FileManager.default.removeItem(at: root)
    super.tearDown()
  }

  /// zsh runs `sleep` as a CHILD (the trailing `true` stops it exec-ing), with `file` open on fd 3 —
  /// for appending (as Codex writes its rollout) or read-only.
  private func holdOpen(_ file: URL, forWrite: Bool = true) throws -> pid_t {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    let redirect = forWrite ? "3>>" : "3<"
    process.arguments = ["-f", "-c", "sleep 30 \(redirect)\"$1\"; true", "zsh", file.path]
    try process.run()
    spawned.append(process)
    return process.processIdentifier
  }

  private func eventually<T>(_ probe: () -> T?, timeout: TimeInterval = 5) -> T? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let value = probe() { return value }
      usleep(20_000)
    }
    return nil
  }

  private func rolloutLine(id: String) -> String {
    #"{"type":"session_meta","payload":{"id":"\#(id)","timestamp":"2026-09-24T15:00:21.863Z","cwd":"/private/tmp/project","source":"cli","thread_source":"user"}}"#
  }

  func testFindsAFileHeldOpenByADescendantProcess() throws {
    let file = root.appendingPathComponent("held.txt")
    try Data("x".utf8).write(to: file)
    let leader = try holdOpen(file)

    let found = eventually {
      ProcessOpenFiles.processTree(root: leader).flatMap(ProcessOpenFiles.openFiles(pid:))
        .first { $0.path.hasSuffix("/held.txt") }
    }
    XCTAssertNotNil(found, "the sleep child's fd 3 should be listed under the zsh leader's tree")
    XCTAssertEqual(found?.isOpenForWrite, true)
  }

  // L-a: a rollout only READ (e.g. Codex's /resume picker) is not the conversation being written.
  func testARolloutHeldOpenOnlyForReadingIsNotEvidence() throws {
    let file = root.appendingPathComponent("rollout-2026-09-24T15-00-21-read.jsonl")
    try Data((rolloutLine(id: "read") + "\n").utf8).write(to: file)
    let leader = try holdOpen(file, forWrite: false)

    let held = eventually {
      ProcessOpenFiles.processTree(root: leader).flatMap(ProcessOpenFiles.openFiles(pid:))
        .first { $0.path.hasSuffix("-read.jsonl") }
    }
    XCTAssertEqual(held?.isOpenForWrite, false, "the file is open, read-only")
    XCTAssertEqual(CodexConversationLocator.metasOfOpenRollouts(heldBy: leader), [])
  }

  func testRolloutIdsHeldOpenForWritingAnywhereIncludeAnotherTreesRollout() throws {
    let file = root.appendingPathComponent("rollout-2026-09-24T15-00-21-elsewhere.jsonl")
    try Data((rolloutLine(id: "elsewhere") + "\n").utf8).write(to: file)
    _ = try holdOpen(file)
    XCTAssertNotNil(eventually { CodexConversationLocator.idsOfRolloutsHeldOpenForWriting().contains("elsewhere") ? true : nil })
  }

  func testReadsTheMetaOfTheRolloutTheTreeHoldsAndNotAnotherTreesRollout() throws {
    let mine = root.appendingPathComponent("rollout-2026-09-24T15-00-21-mine.jsonl")
    let theirs = root.appendingPathComponent("rollout-2026-09-24T15-00-22-theirs.jsonl")
    try Data((rolloutLine(id: "mine") + "\n").utf8).write(to: mine)
    try Data((rolloutLine(id: "theirs") + "\n").utf8).write(to: theirs)
    let myLeader = try holdOpen(mine)
    let theirLeader = try holdOpen(theirs)
    _ = eventually { ProcessOpenFiles.processTree(root: theirLeader).count > 1 ? true : nil }

    let metas = eventually {
      let found = CodexConversationLocator.metasOfOpenRollouts(heldBy: myLeader)
      return found.isEmpty ? nil : found
    }
    XCTAssertEqual(metas?.map(\.id), ["mine"])
    // The signals service tails that same file (core-three I1b #1).
    XCTAssertEqual(CodexConversationLocator.pathsOfOpenRollouts(heldBy: myLeader).map { URL(fileURLWithPath: $0).lastPathComponent }, [mine.lastPathComponent])
  }

  func testAGoneProcessHasNoTreeAndNoOpenFiles() {
    XCTAssertEqual(ProcessOpenFiles.openFiles(pid: 999_999), [])
    XCTAssertEqual(ProcessOpenFiles.processTree(root: 999_999), [])
  }
}
