import XCTest
import SessionAllocation
import SessionPaneCore
import TerminalCore
@testable import OrchestrationCore

/// Launch failures shown to Chase in the launch views. Before this, both views printed
/// `String(describing: error)` — e.g. `unsupportedSubscription(SessionAllocation.Subscription(...))`.
/// These pin the short plain-English text each known failure maps to.
final class AgentLaunchMessageTests: XCTestCase {
  private struct UnknownError: Error {}

  private struct DescribedError: LocalizedError {
    var errorDescription: String? { "Disk is full." }
  }

  // MARK: AgentLaunchError

  func testMissingClaudeBinarySaysClaudeIsNotInstalled() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentLaunchError.missingExecutablePath(.claude)),
      "Claude isn't installed on this Mac.")
  }

  func testMissingCodexBinarySaysCodexIsNotInstalled() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentLaunchError.missingExecutablePath(.codex)),
      "Codex isn't installed on this Mac.")
  }

  func testUnsupportedSubscriptionNamesTheAccountThatIsNotSetUp() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentLaunchError.unsupportedSubscription(.claudeWork)),
      "The Claude Work account isn't set up on this Mac.")
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentLaunchError.unsupportedSubscription(.codexPersonal)),
      "The Codex Personal account isn't set up on this Mac.")
  }

  func testEmptyModelAsksForAModelName() {
    XCTAssertEqual(AgentLaunchMessage.text(for: AgentLaunchError.emptyModel), "Enter a model name.")
  }

  func testEmptyProjectDirectoryAsksToOpenAProject() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentLaunchError.emptyProjectDirectory), "Open a project folder first.")
  }

  // MARK: Launcher + saved-session errors

  func testUnusableConfiguredExecutableNamesThePath() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: SessionLauncherError.configuredExecutableUnusable("/private/tmp/bin/claude")),
      "The program at /private/tmp/bin/claude can't be run.")
  }

  func testMissingProjectFolderNamesTheFolder() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: SessionLauncherError.projectDirectoryMissing("/private/tmp/gone")),
      "The folder /private/tmp/gone no longer exists.")
  }

  func testResumeErrorsArePlainSentencesThatNeverPromiseAFreshStart() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentResumeError.noConversationRecorded),
      "This session was saved by an older version of Corc, so its conversation can't be resumed. Launch a new session instead.")
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentResumeError.conversationNotFound(.claude)),
      "Claude has no saved conversation for this session. It may have closed before you sent a message.")
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentResumeError.conversationNotFound(.codex)),
      "Codex has no saved conversation for this session. It may have closed before you sent a message.")
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentResumeError.ambiguousConversation(.codex)),
      "More than one Codex conversation started in this folder while this session ran. Run \"codex resume\" in a terminal to pick one.")
  }

  func testCommandNotOnPathNamesTheCommand() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: SessionLauncherError.executableNotFoundOnPath("fish")),
      "Couldn't find \"fish\" on this Mac.")
  }

  private let savedSessionsFile = "~/Library/Application Support/CommandOS/agent-sessions.json"

  func testCorruptSavedSessionsNamesTheFileThatCouldNotBeRead() {
    XCTAssertEqual(
      AgentLaunchMessage.text(
        for: AgentSessionDescriptorStoreError.corruptData("truncated"), savedSessionsFile: savedSessionsFile),
      "The saved sessions file couldn't be read (\(savedSessionsFile)).")
  }

  func testCorruptSavedSessionsWithoutAKnownFileStillSaysItCouldNotBeRead() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: AgentSessionDescriptorStoreError.corruptData("truncated")),
      "The saved sessions file couldn't be read.")
  }

  func testNewerSchemaSavedSessionsNamesTheFileAndSaysItIsFromANewerVersion() {
    XCTAssertEqual(
      AgentLaunchMessage.text(
        for: AgentSessionDescriptorStoreError.unsupportedSchemaVersion(2), savedSessionsFile: savedSessionsFile),
      "The saved sessions file (\(savedSessionsFile)) is from a newer version of Corc.")
  }

  // MARK: Home abbreviation

  func testAbbreviatesAPathUnderHomeWithATilde() {
    XCTAssertEqual(
      AgentLaunchMessage.abbreviatingHome(
        "/private/tmp/home/Library/agent-sessions.json", home: "/private/tmp/home"),
      "~/Library/agent-sessions.json")
  }

  func testLeavesAPathOutsideHomeUnchanged() {
    XCTAssertEqual(
      AgentLaunchMessage.abbreviatingHome("/private/tmp/homer/file.json", home: "/private/tmp/home"),
      "/private/tmp/homer/file.json")
  }

  // MARK: Terminal + process-tree errors

  func testSpawnFailureGivesThePlainErrnoReason() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: PTYSessionError.posixSpawnFailed(EACCES)),
      "Couldn't start the program (permission denied).")
    XCTAssertEqual(
      AgentLaunchMessage.text(for: PTYSessionError.posixSpawnFailed(ENOENT)),
      "Couldn't start the program (no such file or directory).")
  }

  func testTerminalOpenFailuresSayTheTerminalCouldNotOpen() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: PTYSessionError.openptyFailed(EAGAIN)),
      "Couldn't open a terminal for the program (resource temporarily unavailable).")
    XCTAssertEqual(
      AgentLaunchMessage.text(for: PTYSessionError.forkptyFailed(EAGAIN)),
      "Couldn't open a terminal for the program (resource temporarily unavailable).")
  }

  func testEveryOtherTerminalErrorIsAPlainSentence() {
    let cases: [(PTYSessionError, String)] = [
      (.notStarted, "The session isn't running."),
      (.alreadyStarted, "The session is already running."),
      (.resizeFailed(EINVAL), "Couldn't resize the terminal (invalid argument)."),
      (.reapFailed, "Couldn't confirm how the program exited."),
      (.identityMismatch, "The session's process changed unexpectedly, so it was left alone."),
      (.writeFailed(EPIPE), "Couldn't send input to the program (broken pipe)."),
    ]
    for (error, expected) in cases {
      XCTAssertEqual(AgentLaunchMessage.text(for: error), expected, "\(error)")
    }
  }

  func testProcessTreeIdentityFailureSaysTheProgramExitedTooSoon() {
    XCTAssertEqual(
      AgentLaunchMessage.text(for: ProcessTreeControllerError.leaderIdentityUnavailable(42)),
      "The program exited before it could be tracked.")
  }

  // MARK: Pass-through

  func testLocalizedErrorPassesThroughItsDescription() {
    XCTAssertEqual(AgentLaunchMessage.text(for: DescribedError()), "Disk is full.")
  }

  func testUnknownErrorFallsBackToItsLocalizedDescriptionNotATypeDump() {
    let text = AgentLaunchMessage.text(for: UnknownError())
    XCTAssertEqual(text, (UnknownError() as Error).localizedDescription)
    XCTAssertNotEqual(text, String(describing: UnknownError()))
  }
}
