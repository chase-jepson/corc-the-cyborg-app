import AgentSignalsCore
import Foundation
import SessionMessaging

/// What Deliver Now does for one waiting message (core-three F2 #3, PF9). Pure: the recipient pane's
/// verdicts for both write kinds in, the answer out.
///
/// Deliver Now overrides only the typing rule, Corc's own text in the box, an open breaker, a sub-agent Corc can't tell has ended and a
/// fresh session's wait after Plan mode (its own write kind, `WriteKind.deliverNow`); every other hold refuses it — mid-turn, a usage limit, a paused version,
/// before the generation's first turn. When it does override, Chase confirms what goes with the message:
/// the unsent text in the pane, and whatever an earlier unconfirmed write may have left in the input box.
public enum DeliverNowCheck: Sendable, Equatable {
  /// It can't run now, and why.
  case refused(String)
  /// It runs after Chase confirms these lines.
  case confirm([String])
  case ready

  /// For the Agents sheet and the pane menu (review-cxw R4): `recipient` is the pane as the delivery loop
  /// sees it for a Deliver Now write (`MessageRecipient.shown`), so a pane held whatever its verdict — reads
  /// only (MED-6), no message tools (review-cx S3, D1) — refuses with that reason, as the loop would;
  /// `messageHolds`: its verdict for a plain write.
  public static func of(recipient: MessageRecipient, messageHolds: [InjectionHold]) -> DeliverNowCheck {
    if case .hold(let hold) = recipient.status.readiness { return .refused("Can't deliver now: \(MessagingText.deliverNowHold(hold)).") }
    return of(deliverNowHolds: recipient.holds, messageHolds: messageHolds)
  }

  /// `deliverNowHolds`: the pane's verdict for a Deliver Now write; `messageHolds`: for a plain one.
  public static func of(deliverNowHolds: [InjectionHold], messageHolds: [InjectionHold]) -> DeliverNowCheck {
    if let hold = MessageReadiness.hold(for: deliverNowHolds) { return .refused("Can't deliver now: \(hold).") }
    var lines: [String] = []
    if messageHolds.contains(where: { $0 == .userTyping || $0 == .userDraft }) { lines.append(MessagingText.draftGoesToo) }
    // When unsure, it is a draft: an Enter that took a completion leaves its text in the box (lane-cx3 S3).
    if messageHolds.contains(.unseenEnter) { lines.append(MessagingText.unseenEnterGoesToo) }
    if messageHolds.contains(where: {
      switch $0 {
      case .breakerOpen, .ownWriteInBox: true
      default: false
      }
    }) {
      lines.append(MessagingText.leftoverGoesToo)
    }
    return lines.isEmpty ? .ready : .confirm(lines)
  }
}
