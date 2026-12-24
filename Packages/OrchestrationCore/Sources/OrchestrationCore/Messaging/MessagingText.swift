import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionMessaging

/// Every sentence messaging shows Chase or an agent that SessionMessaging does not already own (plan §5;
/// the house plain-language style). One place, so the Agents sheet, the banners, the badge and the bridge
/// say the same thing.
public enum MessagingText {
  /// A second Corc on the same data folder: it lists the messages and changes nothing (A14).
  public static let readOnly = "Another copy of Corc is running — messages are off here."
  /// Settings ▸ Automation ▸ Messages is off.
  public static let settingOff = "Messages between agents are off in Settings."
  /// Deliver Now while Chase has unsent text in the recipient's pane (PF9).
  public static let draftGoesToo = "Your unsent text in this pane will be sent with the message."
  /// Deliver Now while the pane's last input was an Enter whose prompt Corc never saw go in (lane-cx3
  /// S3): a `/` command left nothing, but an Enter that took a completion left its text in the box.
  public static let unseenEnterGoesToo =
    "Text you typed before your last Enter may still be in this pane's input box. It will be sent too."
  /// The `✉` hold for that pane: a phrase, like the other holds.
  public static let unseenEnterHold = "you pressed Enter and Corc couldn't see a prompt go in"

  /// What an agent is doing, in plain words, for `list_sessions`. A Codex pane writes no record while it waits at its prompt, so with none since its start it reads `.starting`, whatever it shows. Its idle box, read on its screen, says it is ready (#89, CX8b #23).
  public static func statusWords(_ state: AgentInputState?, isIdleBoxShown: Bool) -> String {
    switch state {
    case .atPrompt?: "at its prompt"
    case .working?: "working"
    case .awaitingPermission?: "waiting for its owner"
    case .userDrafting?: "its owner is typing"
    case .limitBlocked?: "at a usage limit"
    case .contextExhausted?: "context full"
    case .turnFailed?: "its last turn failed"
    case .exited?: "ended"
    case .starting?, .unknown?, nil: isIdleBoxShown ? "at its prompt" : "starting"
    }
  }
  /// Deliver Now while the pane's breaker is open or Corc's own earlier write remains in the box.
  public static let leftoverGoesToo =
    "Text Corc couldn't confirm earlier may still be in this pane's input box. It will be sent too."
  /// Deliver Now's hover (PF9): the manually permitted holds and what can go with the message.
  public static var deliverNowHelp: String {
    "Type this waiting message into its session now. Your click can pass your unsent text, Corc's earlier text "
      + "still in the input box, an earlier input Corc couldn't confirm, the "
      + "\(MessageLimits.standard.messageTurnsInARow)-turns-in-a-row hold, a Codex sub-agent Corc can't tell has ended, "
      + "or a fresh session waiting after Plan mode. Text already in the box goes with the message after you confirm. "
      + "Every other hold still applies."
  }
  /// Retry's hover (review-f2 MF3): Retry searches, then marks or requeues; it never types by itself.
  public static let retryHelp =
    "Search this session's records first. If the message is there, it becomes Delivered. If not, it goes back to Waiting. If Corc can't search the records, nothing changes, and the list says why."

  /// Deliver Now refused at the step: what changed after the click, which Chase has not confirmed (B13).
  public static func changedSinceTheClick(_ lines: [String]) -> String {
    (["Not delivered: this session changed after you clicked Deliver Now."] + lines
      + ["Click Deliver Now again to send it anyway."]).joined(separator: " ")
  }

  /// A hold as Deliver Now says it. Its own write kind never takes a look's answer to the first turn (`WriteKind.deliverNow`), so on a session that resumed a conversation
  /// `inputBoxNotSeen` means no turn since the relaunch: Corc may well have seen the box, and a Show changes nothing (#89).
  public static func deliverNowHold(_ hold: DeliveryHold) -> String {
    hold == .inputBoxNotSeen ? noTurnSinceStart : hold.description
  }

  /// Deliver Now on a relaunched session before its first turn there.
  public static let noTurnSinceStart =
    "this session hasn't had a turn since Corc started it. Its messages go in once Corc sees its empty input box, or after you send it a prompt"

  /// Why Deliver Now did not type the message, in plain words; nil when it did (review-f2 B3: a click is
  /// never dropped without a word).
  public static func deliverNowProblem(_ result: MessageStepResult) -> String? {
    switch result {
    case .step(.typed): nil
    case .step(.waiting(_, let hold)): "Not delivered: \(deliverNowHold(hold))."
    case .step(.notWritten(_, let reason)), .step(.enterWithheld(_, let reason)), .step(.interrupted(_, let reason)):
      reason
    case .step(.idle): "That message isn't waiting any more."
    case .step(.inFlight): "Not delivered: another message is being typed into that session. Try again in a moment."
    case .step(.restamp): "Not delivered: the session changed just now. Try again."
    case .alreadyRunning: "Not delivered: Corc is still typing into that session. Try again in a moment."
    case .problem(let problem): problem
    }
  }

  /// The breaker's banner (I1b B11): an automatic write went in and no record of it came back.
  public static let inputUnconfirmed =
    "Corc couldn't confirm its last input. Check this session — nothing more is typed here until its next turn ends."
  /// The loop guard's banner (A13).
  public static func messageTurnsInARow(_ count: Int) -> String {
    "\(count) message turns in a row with no prompt from you. Corc holds new messages for this session."
  }

  public static let keepDelivering = "Keep Delivering"

  /// A message's row, when it went because Corc let go of its doubt about a Codex sub-agent.
  public static let wentOnAfterQuiet = CodexSubAgentDoubt.wentOn

  /// The `✉` badge's hover: how many wait and why.
  public static func badgeHelp(waiting count: Int, hold: DeliveryHold?) -> String {
    let what = count == 1 ? "1 message waits" : "\(count) messages wait"
    guard let hold else { return what + "." }
    return "\(what): \(hold)."
  }

  /// A launch whose Claude setup already has a `commandos` MCP server (MED-4, fail closed).
  public static let toolsNotPreApproved =
    "Your Claude setup already has an MCP server named \"commandos\", the name Corc's message tools use, so Corc didn't pre-approve its message tools. Claude asks before each one."
  /// A launch whose MCP servers Corc couldn't check — a file it couldn't read, a check that ran out of
  /// time, an answer too old — fails closed the same way, and says so (review-f6 B5).
  public static let toolsNotPreApprovedUnchecked =
    "Corc couldn't check your MCP servers, so it didn't pre-approve its message tools. Claude asks before each one."

  /// A Codex launch whose Codex config already has a `commandos` MCP server: Codex would merge Corc's
  /// into it, so it got none (review-f2 B11), and messages to it wait (review-cx S3).
  public static let codexWithoutTools =
    "Your Codex config already has an MCP server named \"commandos\", the name Corc's message tools use, so Corc didn't give Codex its message tools. Messages to that Codex session wait."
  /// The same when Corc couldn't check the Codex config (review-f6 B5).
  public static let codexWithoutToolsUnchecked =
    "Corc couldn't check your Codex config for an MCP server named \"commandos\", the name Corc's message tools use, so it didn't give Codex its message tools. Messages to that Codex session wait."

  /// Sessions launched while Settings ▸ Messages was off: no `commandos` server, so their messages wait
  /// (review-cx D1).
  public static let startedWhileMessagesOff =
    "Some sessions started while Messages was off, so they have no Corc message tools. Messages to them wait; relaunch them to get the tools."
  /// A Codex session Codex's background server runs: reads only (C0b delta 11, review-cxw S5).
  public static let codexThroughDaemon =
    "A Codex session that runs through Codex's background server has no Corc message tools, and Corc only reads it. Messages to it wait."

  /// Why a recipient's messages wait (its `✉` hover): a session launched without Corc's message tools
  /// (review-cx S3, D1). nil for every other launch — a Claude one keeps its tools, unapproved.
  public static func noMessageToolsHold(_ note: MessageToolsNote?) -> String? {
    switch note {
    case .codexWithoutTools(.defined):
      "This Codex session has no Corc message tools: your Codex config already has an MCP server named \"commandos\", the name Corc's message tools use."
    case .codexWithoutTools(.unchecked):
      "This Codex session has no Corc message tools: Corc couldn't check your Codex config."
    case .startedWithoutTools(.messagesOff):
      "This session started while Messages was off, so it has no Corc message tools — relaunch it to get them."
    case .startedWithoutTools(.codexDaemon):
      "This Codex session runs through Codex's background server, so Corc only reads it: no message tools, nothing typed."
    case .codexWithoutTools(.none), .notPreApproved, nil: nil
    }
  }

  /// The Messages tab's notices for the live launches whose message tools fall short: each true reason
  /// once, Claude's first, a found server before one Corc couldn't check, then the launches' own.
  public static func messageToolsNotices(_ notes: [MessageToolsNote]) -> [String] {
    let all: [(MessageToolsNote, String)] = [
      (.notPreApproved(.defined), toolsNotPreApproved), (.notPreApproved(.unchecked), toolsNotPreApprovedUnchecked),
      (.codexWithoutTools(.defined), codexWithoutTools), (.codexWithoutTools(.unchecked), codexWithoutToolsUnchecked),
      (.startedWithoutTools(.messagesOff), startedWhileMessagesOff), (.startedWithoutTools(.codexDaemon), codexThroughDaemon),
    ]
    return all.filter { notes.contains($0.0) }.map(\.1)
  }

  /// The notifications (§5: only Failed and Expired).
  public static func failedTitle(to recipient: String) -> String { "Message to \(recipient) not delivered" }
  public static func expiredTitle(to recipient: String) -> String { "Message to \(recipient) expired" }

  /// The ledger refused a change because another Corc writes it.
  public static func isReadOnly(_ error: any Error) -> Bool {
    guard let journal = error as? JournalError, case .readOnly = journal else { return false }
    return true
  }
}
