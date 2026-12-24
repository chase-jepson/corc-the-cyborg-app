import AgentSignalsCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// review-cx D1: every launch whose final arguments carry no `commandos` server, though it could be
/// written to, gets a no-tools note — Messages off at launch, a Codex config with its own server (B11), or
/// Codex's background server running it (C0b delta 11) — so the delivery loop holds its messages with the
/// true reason. A Claude launch whose tools are only not pre-approved keeps its server: no hold.
final class MessageToolsNoteTests: XCTestCase {
  private func parts(messages: Bool, writes: Bool = true, preApproves: Bool = true) -> AutomationLaunchArguments.Parts {
    AutomationLaunchArguments.Parts(
      hooks: false, statusLine: false, messages: messages, writes: writes, codexNotices: false, preApprovesTools: preApproves)
  }

  private func note(
    _ provider: Provider, messagesEnabled: Bool = true, check: UserServerCheck = .none,
    parts: AutomationLaunchArguments.Parts, throughCodexDaemon: Bool = false
  ) -> MessageToolsNote? {
    MessageToolsNote.forLaunch(
      provider: provider, messagesEnabled: messagesEnabled, serverCheck: check, parts: parts,
      throughCodexDaemon: throughCodexDaemon)
  }

  /// ⟲ Messages off at launch: no server, so a note — for Claude and Codex alike. Turning Messages on
  /// later gives that session no tools; its messages wait.
  func testALaunchWithMessagesOffGetsANote() {
    for provider in Provider.allCases {
      XCTAssertEqual(
        note(provider, messagesEnabled: false, parts: parts(messages: false)), .startedWithoutTools(.messagesOff), "\(provider)")
    }
  }

  /// ⟲ Codex's background server runs it: reads only, and the note names that reason first.
  func testADaemonRoutedCodexLaunchGetsANote() {
    XCTAssertEqual(
      note(.codex, parts: parts(messages: false, writes: false), throughCodexDaemon: true), .startedWithoutTools(.codexDaemon))
    XCTAssertEqual(
      note(.codex, messagesEnabled: false, parts: parts(messages: false, writes: false), throughCodexDaemon: true),
      .startedWithoutTools(.codexDaemon))
  }

  /// B11 keeps its own note; a server with its tools pre-approved gets none; Claude's tools not
  /// pre-approved keep their note, which holds nothing; a launch with no writes (its automation use holds
  /// every write) gets none.
  func testTheOtherNotes() {
    XCTAssertEqual(note(.codex, check: .defined, parts: parts(messages: false)), .codexWithoutTools(.defined))
    XCTAssertEqual(note(.codex, check: .unchecked, parts: parts(messages: false)), .codexWithoutTools(.unchecked))
    XCTAssertNil(note(.codex, parts: parts(messages: true)))
    XCTAssertNil(note(.claude, parts: parts(messages: true)))
    XCTAssertEqual(note(.claude, check: .defined, parts: parts(messages: true, preApproves: false)), .notPreApproved(.defined))
    XCTAssertNil(note(.claude, parts: parts(messages: true, writes: false)))
  }

  /// ⟲ The holds the `✉` hover names for the new notes, and the Messages tab's notices.
  func testTheNewNotesHoldWithTheirReason() {
    XCTAssertEqual(
      MessagingText.noMessageToolsHold(.startedWithoutTools(.messagesOff)),
      "This session started while Messages was off, so it has no Corc message tools — relaunch it to get them.")
    XCTAssertEqual(
      MessagingText.noMessageToolsHold(.startedWithoutTools(.codexDaemon)),
      "This Codex session runs through Codex's background server, so Corc only reads it: no message tools, nothing typed.")
    XCTAssertEqual(
      MessagingText.messageToolsNotices([.startedWithoutTools(.codexDaemon), .startedWithoutTools(.messagesOff)]),
      [MessagingText.startedWhileMessagesOff, MessagingText.codexThroughDaemon])
    XCTAssertTrue(MessagingText.codexThroughDaemon.hasSuffix("Messages to it wait."))
  }
}
