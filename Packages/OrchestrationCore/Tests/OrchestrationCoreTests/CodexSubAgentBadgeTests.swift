import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionMessaging
import XCTest
@testable import OrchestrationCore

/// CT-122: a message to a Codex session that shows a sub-agent's conversation waits, and the `✉` badge
/// says why; so does one CommandOS can't tell about. With Codex writes off, the writes-off words still
/// come first: nothing changes today.
final class CodexSubAgentBadgeTests: XCTestCase {
  /// The settled 65-column `/side` frame: a reply remains above the input box, while the status row is cut in the main thread's title.
  private func narrowSideScreen(words: String = "Ask a follow-up question", hint: String = "Side from main thread · ⌃/ to switch  ⚠ 1 warning · f2 to view") -> PaneScreen {
    var rows = Array(repeating: "", count: 40)
    rows[1] = "› S1-SIDE a question"
    rows[4] = "• S1-REPLY"
    rows[36] = "› \(words)"
    rows[38] = "  GPT-6-Luna low · /private/tmp/corc-cx/gaps/repo · Run sleep co…"
    rows[39] = "  \(hint)"
    return PaneScreen(rows: rows, cursorRow: 36, cursorColumn: words == "x" ? 3 : 2, isCursorVisible: true, isAlternateScreen: true)
  }

  /// The fixed-size raw PTY replay has a two-row status, with the footer in its final row.
  private func current65SideScreen() -> PaneScreen {
    var rows = Array(repeating: "", count: 28)
    rows[23] = "› sample draft"
    rows[25] = "  GPT-6-Sol default Fast · /private/tmp/corc89w-CHpj85/work ·"
    rows[26] = "  Initial sample title · Agent"
    rows[27] = "  Side from main thread · ⌃/ to switch · ⌃c to close"
    return PaneScreen(rows: rows, cursorRow: 23, cursorColumn: 14, isCursorVisible: true, isAlternateScreen: true)
  }

  func testNarrowSideBoxUsesTheExistingConversationWordsWithoutChangingTheHold() {
    let cut = InjectionHold.codexScreenUnclear(.statusLineCut)
    let side = narrowSideScreen()
    let reason = DeliveryHold.other("Codex shows a sub-agent's conversation")
    XCTAssertEqual(MessageReadiness.hold(for: [cut], screen: side), reason)
    let agent = AgentRef(agentID: AgentID(), generation: .first)
    let recipient = MessageRecipient.shown(
      pane: UUID(), agent: agent, provider: .codex, holds: [cut], automationHold: nil, tools: nil, screen: side)
    XCTAssertEqual(recipient.holds, [cut], "the injection verdict stays cut-row uncertain")
    XCTAssertEqual(recipient.status.readiness, .hold(reason), "the badge and message row use the presentation reason")
    XCTAssertEqual(DeliverNowCheck.of(recipient: recipient, messageHolds: [cut]), .refused("Can't deliver now: \(MessagingText.deliverNowHold(reason))."))
  }

  func testOnlyTheAnchoredFooterExplainsACutRow() {
    let cut = InjectionHold.codexScreenUnclear(.statusLineCut)
    let reason = DeliveryHold.other("Codex shows a sub-agent's conversation")
    XCTAssertEqual(MessageReadiness.hold(for: [cut], screen: narrowSideScreen(words: "x")), reason, "the visible hint identifies a side box with a draft")
    XCTAssertEqual(MessageReadiness.hold(for: [cut], screen: narrowSideScreen(hint: "tab to queue message")),
                   .other("Corc can't tell which Codex conversation shows: the pane is too narrow for Codex's status line"),
                   "the placeholder is no display proof without the footer")
    XCTAssertEqual(MessageReadiness.hold(for: [cut], screen: narrowSideScreen(words: "Ask a follow-up question about my draft", hint: "? for shortcuts")),
                   .other("Corc can't tell which Codex conversation shows: the pane is too narrow for Codex's status line"),
                   "main draft text, even with the caret at its start, is no side evidence")
  }

  func testCurrentTwoRowSideStatusChangesOnlyTheMessageWords() {
    let hold = InjectionHold.codexScreenUnclear(.inputBoxHidden)
    let shown = current65SideScreen()
    let reason = DeliveryHold.other("Codex shows a sub-agent's conversation")
    XCTAssertEqual(MessageReadiness.hold(for: [hold], screen: shown), reason)
    let agent = AgentRef(agentID: AgentID(), generation: .first)
    let recipient = MessageRecipient.shown(pane: UUID(), agent: agent, provider: .codex, holds: [hold], automationHold: nil, tools: nil, screen: shown)
    XCTAssertEqual(recipient.holds, [hold])
    XCTAssertEqual(recipient.status.readiness, .hold(reason))
    XCTAssertEqual(DeliverNowCheck.of(recipient: recipient, messageHolds: [hold]), .refused("Can't deliver now: \(MessagingText.deliverNowHold(reason))."))
  }

  /// CodexBoxWatch escalates inputBoxHidden to inputBoxNotFound after a minute at an idle prompt.
  func testTheSideReasonSurvivesTheMissingBoxTimeout() {
    let aged = InjectionHold.codexScreenUnclear(.inputBoxNotFound)
    let reason = DeliveryHold.other("Codex shows a sub-agent's conversation")
    let recipient = MessageRecipient.shown(
      pane: UUID(), agent: AgentRef(agentID: AgentID(), generation: .first), provider: .codex,
      holds: [aged], automationHold: nil, tools: nil, screen: current65SideScreen())
    XCTAssertEqual(recipient.holds, [aged])
    XCTAssertEqual(recipient.status.readiness, .hold(reason))
    XCTAssertEqual(DeliverNowCheck.of(recipient: recipient, messageHolds: [aged]),
                   .refused("Can't deliver now: \(MessagingText.deliverNowHold(reason))."))
    XCTAssertEqual(MessageReadiness.hold(for: [aged], screen: narrowSideScreen(hint: "? for shortcuts")), .other(aged.text))
  }

  func testAmbiguousAndMainBoxesKeepTheCutReasonAndOtherHoldsKeepPriority() {
    let cut = InjectionHold.codexScreenUnclear(.statusLineCut)
    let cutReason = DeliveryHold.other("Corc can't tell which Codex conversation shows: the pane is too narrow for Codex's status line")
    let ambiguous = narrowSideScreen(words: "x", hint: "tab to queue message")
    let main = narrowSideScreen(words: "Ask Codex to do anything", hint: "? for shortcuts")
    XCTAssertEqual(MessageReadiness.hold(for: [cut], screen: ambiguous), cutReason)
    XCTAssertEqual(MessageReadiness.hold(for: [cut], screen: main), cutReason)
    XCTAssertEqual(MessageReadiness.hold(for: [cut]), cutReason)
    XCTAssertEqual(MessageReadiness.hold(for: [.codexScreenUnclear(.labelUnclear)], screen: narrowSideScreen()),
                   .other("Corc can't tell which Codex conversation shows: Codex's status line ends with neither the folder nor this conversation's name"))
    XCTAssertEqual(MessageReadiness.hold(for: [.userTyping, cut, .agentWorking], screen: narrowSideScreen()),
                   .other("Codex shows a sub-agent's conversation"))
    XCTAssertEqual(MessageReadiness.hold(for: [.rotationHold, cut, .userTyping], screen: narrowSideScreen()), .rotationInProgress)
    XCTAssertEqual(MessageReadiness.hold(for: [.writesPaused(.providerWritesOff(.codex)), cut], screen: narrowSideScreen()),
                   MessageReadiness.hold(for: [.writesPaused(.providerWritesOff(.codex))]))
    XCTAssertEqual(MessageReadiness.hold(for: [.codexScreenUnclear(.inputBoxHidden)], screen: narrowSideScreen()),
                   .other("Codex shows a sub-agent's conversation"), "the input-box hold keeps its verdict")
    XCTAssertEqual(MessageReadiness.hold(for: [.claudeScreenUnclear], screen: narrowSideScreen()),
                   .other("Corc can't tell which Claude conversation shows"))
  }

  /// ⟲ Each screen hold names itself, over a running turn's.
  func testTheBadgeNamesTheScreenHold() {
    XCTAssertEqual(MessageReadiness.hold(for: [.codexSubAgentShown]), .other("Codex shows a sub-agent's conversation"))
    XCTAssertEqual(
      MessageReadiness.hold(for: [.agentWorking, .codexScreenUnclear(.statusLineCut)]),
      .other("Corc can't tell which Codex conversation shows: the pane is too narrow for Codex's status line"))
  }

  /// ⟲ Mutant "typing first, whatever the screen" (headed-89 U4). A relaunched Codex pane at 59 columns, after the owner's ^c closed `/side`: the key still waits on a look at the box, and
  /// the status row is cut, so Corc can't see the box. The badge names the screen, not "you are typing", in either order, and so with a sub-agent's conversation on screen. Where the box can be
  /// read, typing still comes first. Claude's words don't change. Words only: the message still holds.
  func testTheScreenComesBeforeTypingWhenTheBoxCantBeSeen() {
    let cut = DeliveryHold.other("Corc can't tell which Codex conversation shows: the pane is too narrow for Codex's status line")
    XCTAssertEqual(MessageReadiness.hold(for: [.userTyping, .codexScreenUnclear(.statusLineCut)]), cut)
    XCTAssertEqual(MessageReadiness.hold(for: [.codexScreenUnclear(.statusLineCut), .userTyping, .agentWorking]), cut)
    XCTAssertEqual(MessageReadiness.hold(for: [.userDraft, .codexSubAgentShown]), .other("Codex shows a sub-agent's conversation"))

    XCTAssertEqual(MessageReadiness.hold(for: [.agentWorking, .userTyping]), .userTyping, "the box can be read")
    XCTAssertEqual(MessageReadiness.hold(for: [.permissionPrompt, .userTyping]), .userTyping, "the box can be read")
    XCTAssertEqual(MessageReadiness.hold(for: [.claudeScreenUnclear, .userTyping]), .userTyping, "Claude's words don't change")
    XCTAssertEqual(MessageReadiness.hold(for: [.rotationHold, .codexScreenUnclear(.statusLineCut), .userTyping]), .rotationInProgress, "what ranks first still does")

    let agent = AgentRef(agentID: AgentID(), generation: .first)
    let held = MessageReadiness.status(agent: agent, provider: .codex, holds: [.userTyping, .codexScreenUnclear(.statusLineCut)])
    XCTAssertEqual(held.readiness, .hold(cut), "it still holds")
  }

  /// ⟲ With Codex writes off, the badge keeps the writes-off words.
  func testWithCodexWritesOffTheBadgeIsUnchanged() {
    let off = MessageReadiness.hold(for: [.writesPaused(.providerWritesOff(.codex))])
    XCTAssertEqual(MessageReadiness.hold(for: [.writesPaused(.providerWritesOff(.codex)), .codexSubAgentShown]), off)
  }
}
