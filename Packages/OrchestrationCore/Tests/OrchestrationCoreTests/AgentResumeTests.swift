import CommandOSShell
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

// MARK: Resolver — conversation flags (contracts verified 2026-09-24 against claude 2.1.281 and
// codex-cli 0.156.1 `--help`: `claude --session-id <uuid>`, `claude --resume <id>`,
// `codex resume [SESSION_ID]`; codex has no launch-time session id flag. Re-verified 2026-09-27
// against codex-cli 0.157.1: still no id flag; `--no-daemon` on both `codex` and `codex resume`.)

final class AgentLaunchResolverConversationTests: XCTestCase {
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"])
  private let sessionID = UUID(uuidString: "5F0C1D7E-0000-4000-8000-000000000001")!

  private func arguments(
    _ subscription: Subscription, _ conversation: AgentConversationLaunch, codexWithoutDaemon: Bool = false
  ) throws -> [String] {
    try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: subscription, model: "haiku", projectDirectory: "/private/tmp/project",
      conversation: conversation, codexWithoutDaemon: codexWithoutDaemon, banners: .untouched, automation: nil
    ).arguments
  }

  func testNewClaudeConversationPassesItsSessionIDLowercased() throws {
    XCTAssertEqual(
      try arguments(.claudePersonal, .new(sessionID: sessionID)),
      ["--session-id", "5f0c1d7e-0000-4000-8000-000000000001", "--model", "haiku", "--settings", #"{"env":{"CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN":"0","CLAUDE_CODE_NO_FLICKER":"1"},"theme":"auto"}"#])
  }

  func testResumedClaudeConversationUsesResume() throws {
    XCTAssertEqual(
      try arguments(.claudePersonal, .resume(sessionID: "abc-123")),
      ["--resume", "abc-123", "--model", "haiku", "--settings", #"{"env":{"CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN":"0","CLAUDE_CODE_NO_FLICKER":"1"},"theme":"auto"}"#])
  }

  func testNewCodexConversationHasNoSessionFlag() throws {
    XCTAssertEqual(
      try arguments(.codexPersonal, .new(sessionID: sessionID)), ["-m", "haiku", "-c", "check_for_update_on_startup=false"])
  }

  func testResumedCodexConversationUsesResumeSubcommand() throws {
    XCTAssertEqual(
      try arguments(.codexPersonal, .resume(sessionID: "01a0d3ee-8ee7-7000-8000-000000000012")),
      ["resume", "01a0d3ee-8ee7-7000-8000-000000000012", "-m", "haiku", "-c", "check_for_update_on_startup=false"])
  }

  /// codex 0.157 runs a conversation in a shared background process unless told `--no-daemon`; only
  /// the pane's own process writing the rollout lets CommandOS bind the pane to its conversation.
  func testNewCodexConversationWithoutDaemonPassesNoDaemon() throws {
    XCTAssertEqual(
      try arguments(.codexPersonal, .new(sessionID: sessionID), codexWithoutDaemon: true),
      ["--no-daemon", "-m", "haiku", "-c", "check_for_update_on_startup=false"])
  }

  func testResumedCodexConversationWithoutDaemonPassesNoDaemonToResume() throws {
    XCTAssertEqual(
      try arguments(
        .codexPersonal, .resume(sessionID: "01a0d3ee-8ee7-7000-8000-000000000012"), codexWithoutDaemon: true),
      ["resume", "01a0d3ee-8ee7-7000-8000-000000000012", "--no-daemon", "-m", "haiku", "-c", "check_for_update_on_startup=false"])
  }

  func testClaudeIgnoresCodexWithoutDaemon() throws {
    XCTAssertEqual(
      try arguments(.claudePersonal, .resume(sessionID: "abc-123"), codexWithoutDaemon: true),
      ["--resume", "abc-123", "--model", "haiku", "--settings", #"{"env":{"CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN":"0","CLAUDE_CODE_NO_FLICKER":"1"},"theme":"auto"}"#])
  }
}

// MARK: codex --help — does this CLI take `--no-daemon`?

final class CodexCLIHelpTests: XCTestCase {
  func testHelpListingTheFlagOffersNoDaemon() {
    let help = """
          --no-alt-screen
              Disable alternate screen mode

          --no-daemon
              Run without the shared background server, even if it is already running
      """
    XCTAssertTrue(CodexCLIHelp.offersNoDaemon(helpText: help))
  }

  /// codex-cli 0.156.1 had no daemon and no flag; passing it there fails the launch.
  func testHelpWithoutTheFlagDoesNotOfferIt() {
    XCTAssertFalse(CodexCLIHelp.offersNoDaemon(helpText: "      --no-alt-screen\n          Disable alternate screen"))
  }

  /// Only the option itself counts — not a mention inside some other option's text.
  func testAMentionInsideProseDoesNotCount() {
    XCTAssertFalse(
      CodexCLIHelp.offersNoDaemon(helpText: "      --remote <ADDR>\n          Cannot be combined with --no-daemonize"))
    XCTAssertFalse(CodexCLIHelp.offersNoDaemon(helpText: ""))
  }
}

// MARK: Resume planner

final class AgentResumePlannerTests: XCTestCase {
  private let planner = AgentResumePlanner()
  private let start = Date(timeIntervalSince1970: 1_000_000)
  private let project = "/private/tmp/project"

  private func meta(
    _ id: String, cwd: String = "/private/tmp/project", offset: TimeInterval = 10, source: String? = "cli",
    thread: String? = "user"
  ) -> CodexSessionMeta {
    CodexSessionMeta(id: id, cwd: cwd, startedAt: start.addingTimeInterval(offset), source: source, threadSource: thread)
  }

  private func plan(
    _ provider: Provider, _ conversation: AgentConversation?, endedAfter: TimeInterval = 600,
    transcripts: Set<String> = [], metas: [CodexSessionMeta] = [], claims: CodexClaims = .empty
  ) throws -> String {
    try planner.resumeSessionID(
      provider: provider, conversation: conversation, projectDirectory: project,
      endedAt: start.addingTimeInterval(endedAfter), liveConversationIDs: [],
      claudeTranscriptExists: { transcripts.contains($0) }, codexClaims: { claims }, codexMetas: { metas })
  }

  func testNoConversationRecordedFailsVisibly() {
    XCTAssertThrowsError(try plan(.claude, nil)) { error in
      XCTAssertEqual(error as? AgentResumeError, .noConversationRecorded)
    }
  }

  func testClaudeResumesItsKnownSessionWhenTheTranscriptExists() throws {
    XCTAssertEqual(
      try plan(.claude, AgentConversation(sessionID: "c-1", startedAt: start), transcripts: ["c-1"]), "c-1")
  }

  func testClaudeWithoutASavedTranscriptFailsInsteadOfStartingFresh() {
    XCTAssertThrowsError(try plan(.claude, AgentConversation(sessionID: "c-1", startedAt: start))) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationNotFound(.claude))
    }
  }

  func testCodexWithAKnownIdResumesItWithoutSearching() throws {
    XCTAssertEqual(
      try plan(.codex, AgentConversation(sessionID: "x-9", startedAt: start), metas: [meta("other")]), "x-9")
  }

  func testCodexFindsTheOneInteractiveSessionInTheFolderAndWindow() throws {
    let metas = [
      meta("mine"),
      meta("other-folder", cwd: "/private/tmp/elsewhere"),
      meta("exec-run", source: "exec"),
      meta("subagent", thread: "subagent"),
      meta("too-early", offset: -60),
      meta("after-exit", offset: 700),
    ]
    XCTAssertEqual(try plan(.codex, AgentConversation(sessionID: nil, startedAt: start), metas: metas), "mine")
  }

  func testCodexAcceptsASessionStampedSlightlyBeforeLaunch() throws {
    XCTAssertEqual(
      try plan(.codex, AgentConversation(sessionID: nil, startedAt: start), metas: [meta("mine", offset: -2)]),
      "mine")
  }

  func testCodexWithNoCandidateFailsVisibly() {
    XCTAssertThrowsError(try plan(.codex, AgentConversation(sessionID: nil, startedAt: start))) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationNotFound(.codex))
    }
  }

  func testCodexWithTwoCandidatesIsAmbiguousNeverAGuess() {
    let metas = [meta("a", offset: 10), meta("b", offset: 20)]
    XCTAssertThrowsError(
      try plan(.codex, AgentConversation(sessionID: nil, startedAt: start), metas: metas)
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .ambiguousConversation(.codex))
    }
  }

  func testMatchTreatsTrailingSlashFoldersAsTheSameFolder() {
    XCTAssertEqual(
      CodexConversationLocator.match(
        [meta("mine", cwd: "/private/tmp/project/")], projectDirectory: "/private/tmp/project",
        from: start, until: start.addingTimeInterval(60), claims: .empty),
      .found("mine"))
  }

  // C1: pane A's Relaunch must never resume pane B's conversation, even when B's is the only one in
  // A's window.
  func testCodexNeverResumesAConversationAnotherSessionHolds() {
    let claims = CodexClaims(claimedIDs: ["b"], competingWindows: [])
    XCTAssertThrowsError(
      try plan(.codex, AgentConversation(sessionID: nil, startedAt: start), metas: [meta("b")], claims: claims)
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationNotFound(.codex))
    }
  }

  func testCodexPicksTheOneConversationNobodyHolds() throws {
    let claims = CodexClaims(claimedIDs: ["b"], competingWindows: [])
    XCTAssertEqual(
      try plan(
        .codex, AgentConversation(sessionID: nil, startedAt: start), metas: [meta("a"), meta("b", offset: 20)],
        claims: claims),
      "a")
  }

  func testCodexConversationInsideAnotherUnidentifiedSessionsWindowIsAmbiguous() {
    // Another Codex session in this folder has no conversation yet and was running when "a" started —
    // "a" could be either one's.
    let other = DateInterval(start: start.addingTimeInterval(5), end: start.addingTimeInterval(300))
    let claims = CodexClaims(claimedIDs: [], competingWindows: [other])
    XCTAssertThrowsError(
      try plan(.codex, AgentConversation(sessionID: nil, startedAt: start), metas: [meta("a", offset: 30)], claims: claims)
    ) { error in
      XCTAssertEqual(error as? AgentResumeError, .ambiguousConversation(.codex))
    }
  }

  func testCodexConversationOutsideOtherSessionsWindowsIsStillFound() throws {
    let other = DateInterval(start: start.addingTimeInterval(100), end: start.addingTimeInterval(300))
    let claims = CodexClaims(claimedIDs: [], competingWindows: [other])
    XCTAssertEqual(
      try plan(.codex, AgentConversation(sessionID: nil, startedAt: start), metas: [meta("a", offset: 30)], claims: claims),
      "a")
  }

  func testCodexClaimsThatCannotBeReadFailInsteadOfGuessing() {
    struct Unreadable: Error {}
    XCTAssertThrowsError(
      try planner.resumeSessionID(
        provider: .codex, conversation: AgentConversation(sessionID: nil, startedAt: start),
        projectDirectory: project, endedAt: start.addingTimeInterval(600), liveConversationIDs: [],
        claudeTranscriptExists: { _ in false },
        codexClaims: { throw Unreadable() }, codexMetas: { [self.meta("a")] })
    ) { error in
      XCTAssertTrue(error is Unreadable)
    }
  }
}

// MARK: File lookups (temp directories only)

final class AgentConversationFileLookupTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("resume-lookup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
    super.tearDown()
  }

  func testClaudeTranscriptFoundUnderAnyProjectFolder() throws {
    let folder = root.appendingPathComponent("projects/-private-tmp-project")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{}\n".utf8).write(to: folder.appendingPathComponent("c-1.jsonl"))

    XCTAssertTrue(ClaudeConversationLocator.transcriptExists(configDirectory: root, sessionID: "c-1"))
    XCTAssertFalse(ClaudeConversationLocator.transcriptExists(configDirectory: root, sessionID: "c-2"))
  }

  func testClaudeTranscriptLookupRejectsPathLikeIds() throws {
    let folder = root.appendingPathComponent("projects/p")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("{}\n".utf8).write(to: folder.appendingPathComponent("c-1.jsonl"))
    XCTAssertFalse(ClaudeConversationLocator.transcriptExists(configDirectory: root, sessionID: "../p/c-1"))
  }

  func testReadsCodexSessionMetaFromRolloutFiles() throws {
    let day = root.appendingPathComponent("2026/09/24")
    try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
    let line = #"{"timestamp":"2026-09-24T15:00:22.000Z","type":"session_meta","payload":{"id":"01a0-mine","timestamp":"2026-09-24T15:00:21.863Z","cwd":"/private/tmp/project","originator":"codex_cli_rs","source":"cli","thread_source":"user"}}"#
    try Data((line + "\n{\"type\":\"other\"}\n").utf8).write(to: day.appendingPathComponent("rollout-2026-09-24T15-00-21-01a0-mine.jsonl"))
    try Data("not json\n".utf8).write(to: day.appendingPathComponent("rollout-broken.jsonl"))
    try Data((line + "\n").utf8).write(to: day.appendingPathComponent("notes.jsonl"))

    let metas = CodexConversationLocator.readMetas(sessionsDirectory: root, modifiedSince: .distantPast)
    XCTAssertEqual(metas.count, 1)
    XCTAssertEqual(metas.first?.id, "01a0-mine")
    XCTAssertEqual(metas.first?.cwd, "/private/tmp/project")
    XCTAssertEqual(metas.first?.source, "cli")
    XCTAssertEqual(metas.first?.threadSource, "user")
    XCTAssertEqual(metas.first?.startedAt.timeIntervalSince1970 ?? 0, 1_790_262_021.863, accuracy: 0.001)
  }

  func testCodexReadSkipsFilesModifiedBeforeTheWindow() throws {
    let file = root.appendingPathComponent("rollout-old.jsonl")
    let line = #"{"type":"session_meta","payload":{"id":"old","timestamp":"2026-09-24T15:00:21.863Z","cwd":"/private/tmp/project"}}"#
    try Data((line + "\n").utf8).write(to: file)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_000)], ofItemAtPath: file.path)
    XCTAssertEqual(
      CodexConversationLocator.readMetas(sessionsDirectory: root, modifiedSince: Date(timeIntervalSince1970: 2_000)),
      [])
  }

  func testCodexReadOfMissingDirectoryIsEmpty() {
    XCTAssertEqual(
      CodexConversationLocator.readMetas(
        sessionsDirectory: root.appendingPathComponent("absent"), modifiedSince: .distantPast),
      [])
  }
}

// MARK: Tracker lookup

final class AgentSessionTrackerRecordLookupTests: XCTestCase {
  func testRecordLookupReturnsTheTrackedRecordWithItsConversation() {
    let tracker = AgentSessionTracker()
    let conversation = AgentConversation(sessionID: "c-1", startedAt: Date(timeIntervalSince1970: 5))
    let record = AgentSessionRecord(
      id: UUID(), subscription: .claudePersonal, model: "haiku",
      project: ProjectContext(name: "p", url: URL(fileURLWithPath: "/private/tmp/p")), conversation: conversation)
    tracker.record(record)
    XCTAssertEqual(tracker.record(for: record.id), record)
    XCTAssertNil(tracker.record(for: UUID()))
  }
}

// MARK: Gathering claims from this run's sessions and the saved list

final class CodexClaimsGatherTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000_000)
  private let project = "/private/tmp/project"
  private let me = UUID()

  private func source(
    _ sessionID: String?, subscription: Subscription = .codexPersonal, folder: String = "/private/tmp/project",
    startedAfter: TimeInterval = 0, endedAfter: TimeInterval? = nil
  ) -> CodexClaimSource {
    CodexClaimSource(
      paneID: UUID(), subscription: subscription, projectDirectory: folder,
      conversation: AgentConversation(sessionID: sessionID, startedAt: start.addingTimeInterval(startedAfter)),
      endedAt: endedAfter.map { start.addingTimeInterval($0) })
  }

  private func saved(_ sessionID: String?, id: UUID = UUID()) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: id, subscription: .codexPersonal, model: "m",
      project: ProjectContext(name: "p", url: URL(fileURLWithPath: project)),
      conversation: AgentConversation(sessionID: sessionID, startedAt: start))
  }

  private func gather(_ tracked: [CodexClaimSource], saved: [AgentSessionDescriptor] = []) -> CodexClaims {
    CodexClaims.gather(
      for: me, subscription: .codexPersonal, projectDirectory: project, tracked: tracked, saved: saved,
      now: start.addingTimeInterval(1_000))
  }

  func testEveryKnownConversationIdIsClaimedWhateverItsFolderOrAccount() {
    let claims = gather(
      [source("live"), source("elsewhere", folder: "/private/tmp/other"), source("claude", subscription: .claudePersonal)],
      saved: [saved("earlier-run"), saved(nil)])
    XCTAssertEqual(claims.claimedIDs, ["live", "elsewhere", "claude", "earlier-run"])
  }

  func testOtherUnidentifiedCodexSessionsInThisFolderAndAccountCompete() {
    let claims = gather([
      source(nil, startedAfter: 10, endedAfter: 50),
      source(nil, startedAfter: 20),
      source(nil, subscription: .claudePersonal),
      source(nil, folder: "/private/tmp/other"),
      source("known"),
    ])
    XCTAssertEqual(
      claims.competingWindows,
      [
        DateInterval(start: start.addingTimeInterval(10), end: start.addingTimeInterval(50)),
        DateInterval(start: start.addingTimeInterval(20), end: start.addingTimeInterval(1_000)),
      ])
  }

  func testTheSearchingSessionNeverCompetesWithItself() {
    let mine = CodexClaimSource(
      paneID: me, subscription: .codexPersonal, projectDirectory: project,
      conversation: AgentConversation(sessionID: nil, startedAt: start), endedAt: nil)
    XCTAssertEqual(gather([mine], saved: [saved(nil, id: me)]), .empty)
  }
}

// MARK: H2 — never a second process on a conversation that is live right now

final class AgentResumeLiveConversationTests: XCTestCase {
  private let start = Date(timeIntervalSince1970: 1_000_000)
  private let project = ProjectContext(name: "p", url: URL(fileURLWithPath: "/private/tmp/project"))

  private func plan(_ provider: Provider, sessionID: String, live: Set<String>) throws -> String {
    try AgentResumePlanner().resumeSessionID(
      provider: provider, conversation: AgentConversation(sessionID: sessionID, startedAt: start),
      projectDirectory: "/private/tmp/project", endedAt: start.addingTimeInterval(60),
      liveConversationIDs: live, claudeTranscriptExists: { _ in true }, codexClaims: { .empty },
      codexMetas: { [] })
  }

  func testClaudeConversationLiveInAnotherPaneIsRefused() {
    XCTAssertThrowsError(try plan(.claude, sessionID: "c-1", live: ["c-1"])) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationStillRunning(.claude))
    }
  }

  func testCodexConversationLiveInAnotherPaneIsRefused() {
    XCTAssertThrowsError(try plan(.codex, sessionID: "x-1", live: ["x-1"])) { error in
      XCTAssertEqual(error as? AgentResumeError, .conversationStillRunning(.codex))
    }
  }

  func testAConversationNotLiveAnywhereResumes() throws {
    XCTAssertEqual(try plan(.claude, sessionID: "c-1", live: ["c-2"]), "c-1")
  }

  func testStillRunningMessageIsPlain() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentResumeError.conversationStillRunning(.claude)),
      "This Claude conversation is already running in Corc. Switch to its session instead.")
  }

  private func descriptor(id: UUID = UUID(), sessionID: String?) -> AgentSessionDescriptor {
    AgentSessionDescriptor(
      id: id, subscription: .codexPersonal, model: "m", project: project,
      conversation: AgentConversation(sessionID: sessionID, startedAt: start))
  }

  func testASavedSessionIsLiveWhenALivePaneHoldsItsConversation() {
    XCTAssertTrue(
      AgentResumePlanner.isLive(descriptor(sessionID: "x-1"), runningAgentIDs: [], liveConversationIDs: ["x-1"]))
  }

  func testASavedSessionIsLiveWhenItIsItselfARunningPane() {
    let id = UUID()
    XCTAssertTrue(
      AgentResumePlanner.isLive(descriptor(id: id, sessionID: nil), runningAgentIDs: [id], liveConversationIDs: []))
  }

  /// ⟲ lane-nits N4: an Own-copy launch saves its session before its pane is live. While that launch
  /// runs, the saved session is live too, so the Agents sheet never offers Relaunch — a second
  /// process in the same copy. Once the launch ends, only a live pane or conversation counts. The
  /// sheet takes this answer from `OwnCopyLaunches.liveDescriptorIDs` as is (review-nits L3).
  func testASavedSessionIsLiveWhileItsOwnCopyLaunchIsInProgress() async {
    let launches = OwnCopyLaunches()
    let (id, other) = (UUID(), UUID())
    let saved = [descriptor(id: id, sessionID: "c-1"), descriptor(id: other, sessionID: "c-2")]
    func live() -> Set<UUID> { launches.liveDescriptorIDs(saved, live: { [] }, liveConversationIDs: []) }

    let duringLaunch = await launches.during(id) { live() }

    XCTAssertEqual(duringLaunch, [id])
    XCTAssertEqual(live(), [])
    XCTAssertEqual(launches.liveDescriptorIDs(saved, live: { [other] }, liveConversationIDs: ["c-1"]), [id, other])
  }

  func testASavedSessionIsNotLiveOtherwise() {
    XCTAssertFalse(
      AgentResumePlanner.isLive(descriptor(sessionID: "x-1"), runningAgentIDs: [UUID()], liveConversationIDs: ["x-2"]))
    XCTAssertFalse(
      AgentResumePlanner.isLive(descriptor(sessionID: nil), runningAgentIDs: [], liveConversationIDs: ["x-2"]))
  }
}
