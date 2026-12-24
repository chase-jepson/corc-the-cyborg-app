import Foundation

/// Why a write was held back after its first byte, as a short code for the caller's durable record (the
/// message ledger's `uncertain` event, lane-paste R3): a tester and the owner's row can show it beside
/// the sentence. The sentence stays the reason's own words; the code names its kind and never changes with
/// the wording. A missing echo's code also says which rule spoke: the pane's screen, or — for a pane with
/// no screen — its output.
public enum WithholdCode: String, Sendable, Equatable, CaseIterable {
  /// The screen shows no input box with the pasted line in it.
  case screenLineMissing
  /// The screen's input box holds the line; the body's placeholder is not there.
  case screenBodyMissing
  /// The screen's input box holds the write and other text: a draft, another paste, a second placeholder.
  case screenNotOnlyOurs
  /// The screen's input box shows only the end of the write: the rest scrolled out of it.
  case screenNotWhole
  /// The screen's input box is not at Claude's plain prompt: another mode's mark (shell mode).
  case screenOtherMode
  /// Claude is not on the alternate screen: its rows are not read.
  case screenNotAlternate
  /// The screen showed text in the input box right before the paste.
  case screenNotEmptyBefore
  /// The screen showed no input box right before the paste.
  case screenNotSeenBefore
  /// No screen: the line's marker never showed in the pane's output.
  case outputLineMissing
  /// No screen: the marker showed in the output; the body's placeholder or nonce did not come after it.
  case outputBodyMissing
  /// No screen: more output came since the paste than Corc keeps.
  case cannotSee
  /// A lifecycle signal arrived after the paste began.
  case sessionChanged
  /// The owner typed after the paste began.
  case ownerTyped
  /// A write into the pane failed or ran out of time.
  case writeFailed
  /// The write was cancelled.
  case stopped
  /// The Enter went in and the agent recorded no prompt in time.
  case notRecorded
  /// A hold of the verdict (its sentence says which), a source that could not be read to its end, or a
  /// reason this build does not name.
  case held

  /// The pane's screen spoke (`ScreenEcho`): a held write with this code carries its `ScreenLook`. Every
  /// code is named, so a new one must take a side.
  public var isScreenRule: Bool {
    switch self {
    case .screenLineMissing, .screenBodyMissing, .screenNotOnlyOurs, .screenNotWhole, .screenOtherMode,
      .screenNotAlternate, .screenNotEmptyBefore, .screenNotSeenBefore:
      true
    case .outputLineMissing, .outputBodyMissing, .cannotSee, .sessionChanged, .ownerTyped, .writeFailed, .stopped,
      .notRecorded, .held:
      false
    }
  }

  /// The code of a reason sentence the injector gave (`AutomationWriteOutcome.uncertain`).
  public static func of(_ reason: String) -> WithholdCode {
    if let exact = WithholdReason.codes[reason] { return exact }
    if reason.hasPrefix(WithholdReason.sessionChangedStart) { return .sessionChanged }
    if reason.hasPrefix(WithholdReason.writeFailedStart) { return .writeFailed }
    return .held
  }
}

/// The sentences of a held-back write that the guards and the runner give, each with its code. The
/// `screen…` sentences are provisional words (lane-paste 2026-10-11).
enum WithholdReason {
  static let screenLineMissing = "The pasted line did not show on this session's screen."
  /// The whole write in the box, the caret inside it (`ScreenEcho.Unseen.caretInsideText`): Chase's words,
  /// 2026-10-14. Its code stays `screenLineMissing`.
  static let screenCaretInside =
    "The message is in this session's input box, but the cursor is not at its end. Corc did not press Enter."
  static let screenBodyMissing = "The pasted message body did not show on this session's screen."
  static let screenNotOnlyOurs = "This session's input box holds more than Corc pasted."
  static let screenNotWhole = "This session's input box does not show all that Corc pasted."
  /// The same in a pane under the smallest one proven to show any message whole.
  static let screenNotWholeSmallPane =
    "Corc couldn't see all it pasted: this session's pane is under \(ScreenEcho.provenColumns) columns or under \(ScreenEcho.provenRows) rows."
  static let screenOtherMode = "This session's input box is not at its plain prompt."
  static let screenNotAlternate = "Corc can't read this session's screen: Claude is not on its full screen."
  static let screenNotEmptyBefore = "This session's input box was not empty when Corc pasted."
  static let screenNotSeenBefore = "Corc could not see this session's input box before it pasted."
  static let outputLineMissing = "The pasted line did not show in the session."
  static let outputBodyMissing = "The pasted message body did not show in the session."
  static let cannotSee = "Corc could not see what the session showed after the paste."
  static let ownerTyped = "You typed in this session while Corc was pasting."
  static let stopped = "The write was stopped before it finished."
  static let notRecorded = "The session did not record Corc's input within 5 seconds."
  /// A Codex pane: Corc's last look before the CR saw the screen change, or could not read it (`EnterHeldBack`).
  static let codexScreenMoved = "This Codex session's screen changed right before Corc would press Enter. Corc did not press it."
  static let codexConversationChanged = "The Codex conversation changed during this write. Corc pasted text and withheld Enter."
  /// A goal's resume: the input box doesn't hold exactly its command, or a slash popup covers what the guard reads. No Enter: the write ends uncertain (CX5).
  static let goalResumeNotInTheBox = "This session's input box doesn't hold exactly “/goal resume”. Corc did not press Enter."
  static let sessionChangedStart = "The session changed after the paste ("
  static let writeFailedStart = "Corc couldn't write "

  static func sessionChanged(_ what: String) -> String { "\(sessionChangedStart)\(what))." }
  static func writeFailed(_ what: String, _ error: any Error) -> String {
    "\(writeFailedStart)\(what) into the session (\(error))."
  }

  static let codes: [String: WithholdCode] = [
    screenLineMissing: .screenLineMissing, screenCaretInside: .screenLineMissing, screenBodyMissing: .screenBodyMissing,
    screenNotOnlyOurs: .screenNotOnlyOurs, screenNotWhole: .screenNotWhole,
    screenNotWholeSmallPane: .screenNotWhole, screenOtherMode: .screenOtherMode,
    screenNotAlternate: .screenNotAlternate,
    screenNotEmptyBefore: .screenNotEmptyBefore, screenNotSeenBefore: .screenNotSeenBefore,
    outputLineMissing: .outputLineMissing, outputBodyMissing: .outputBodyMissing,
    codexConversationChanged: .sessionChanged,
    cannotSee: .cannotSee, ownerTyped: .ownerTyped, stopped: .stopped, notRecorded: .notRecorded,
  ]
}
