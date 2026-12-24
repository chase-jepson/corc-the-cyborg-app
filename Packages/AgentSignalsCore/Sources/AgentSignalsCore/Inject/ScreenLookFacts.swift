import Foundation

extension ScreenLook {
  /// The record as named numbers, flags and words, for a store that does not know these types (the message
  /// ledger). A name that has no value here is left out.
  public var facts: (numbers: [String: Int], flags: [String: Bool], words: [String: String]) {
    var numbers: [String: Int] = [
      "cursorRow": cursorRow, "cursorColumn": cursorColumn, "screenRows": screenRows, "looks": looks,
      "msSinceWrite": msSinceWrite,
    ]
    numbers["outputTextBytesSinceWrite"] = outputTextBytesSinceWrite.map(Self.clamped)
    numbers["outputReadsSinceWrite"] = outputReadsSinceWrite.map(Self.clamped)
    numbers["msSinceOutput"] = msSinceOutput
    numbers["topRuleRow"] = box.topRuleRow
    numbers["bottomRuleRow"] = box.bottomRuleRow
    numbers["boxRows"] = box.rowCount
    numbers["caretRowLength"] = box.caretRowLength
    numbers["viewBytesSinceWrite"] = viewBytesSinceWrite.map(Self.clamped)
    numbers["framesReadSinceWrite"] = framesReadSinceWrite.map(Self.clamped)
    numbers["framesFedSinceWrite"] = framesFedSinceWrite.map(Self.clamped)
    numbers["msToLineOnScreen"] = msToLineOnScreen
    Self.count(readings, as: "seen", into: &numbers)
    if let lineWait {
      numbers["lineWaitLooks"] = lineWait.looks
      numbers["lineWaitMsToLineOnScreen"] = lineWait.msToLineOnScreen
      Self.count(lineWait.readings, as: "lineWaitSeen", into: &numbers)
    }
    var flags = [
      "isCursorVisible": isCursorVisible, "isAlternateScreen": isAlternateScreen, "isRedrawing": isRedrawing,
      "boxIsLine": box.isLine, "boxHasLine": box.hasLine, "boxHasMarker": box.hasMarker,
      "boxEndsInPlaceholder": box.endsInPlaceholder, "screenHasLine": box.screenHasLine,
    ]
    if let view {
      numbers["viewColumns"] = view.columns
      numbers["viewRows"] = view.rows
      numbers["ptyColumns"] = view.ptyColumns
      numbers["ptyRows"] = view.ptyRows
      numbers["yDisp"] = view.topVisibleRow
      numbers["yBase"] = view.bufferBase
      numbers["msSinceViewFed"] = view.secondsSinceFed.map(Self.milliseconds)
      numbers["framesInFlight"] = Self.clamped(view.feed.framesInFlight)
      numbers["msOldestFrameInFlight"] = view.feed.secondsOldestInFlight.map(Self.milliseconds)
      flags["viewIsFirstResponder"] = view.focus.isFirstResponder
      flags["viewWindowIsKey"] = view.focus.isWindowKey
      flags["appIsActive"] = view.focus.isAppActive
      flags["focusReporting"] = view.focus.isFocusReporting
    }
    var words = ["part": Self.word(part), "reading": Self.word(seen.reading), "before": before.map(Self.word) ?? "none"]
    words["unseen"] = seen.unseen?.rawValue
    if let afterHold {
      numbers["afterHoldMsAfterLastLook"] = afterHold.msAfterLastLook
      numbers["afterHoldFramesInFlight"] = afterHold.framesInFlight.map(Self.clamped)
      numbers["afterHoldMsOldestFrameInFlight"] = afterHold.msOldestFrameInFlight
      words["afterHoldReading"] = afterHold.seen.map { Self.word($0.reading) } ?? "noScreen"
      words["afterHoldUnseen"] = afterHold.seen?.unseen?.rawValue
    }
    return (numbers, flags, words)
  }

  /// Each reading's count under `prefix` and its name: `seenCaretInsideText`.
  private static func count(_ readings: [String: Int], as prefix: String, into numbers: inout [String: Int]) {
    for (reading, count) in readings {
      numbers[prefix + reading.prefix(1).uppercased() + reading.dropFirst()] = count
    }
  }

  private static func clamped(_ count: UInt64) -> Int { Int(min(count, UInt64(Int.max))) }

  private static func word(_ part: ScreenEcho.Part) -> String {
    switch part {
    case .line: "line"
    case .whole: "whole"
    }
  }

  static func word(_ reading: ScreenEcho.Reading) -> String {
    switch reading {
    case .ours: "ours"
    case .lineOnly: "lineOnly"
    case .notOnlyOurs: "notOnlyOurs"
    case .notWhole: "notWhole"
    case .otherMode: "otherMode"
    case .notAlternate: "notAlternate"
    case .notShown: "notShown"
    }
  }

  private static func word(_ before: ScreenEcho.Before) -> String {
    switch before {
    case .empty: "empty"
    case .notEmpty: "notEmpty"
    case .notSeen: "notSeen"
    }
  }
}

/// Every look of one echo wait (lane-prec): how many, how many read each reading — a `notShown` look by the
/// check that spoke (`ScreenEcho.Unseen`), a look with no screen as `noScreen` — and when the write's line
/// first showed anywhere on the screen. The last look alone can mislead (it may fall in a redraw); the
/// tally says whether the wait ever saw the write. Names only, never text.
public struct WaitTally: Sendable, Equatable {
  public private(set) var looks = 0
  public private(set) var readings: [String: Int] = [:]
  public private(set) var firstLineOnScreenAt: Date?

  public init() {}

  /// The tally with `state`'s look counted, read for `part` of `write` as the screen rule reads it.
  func adding(_ state: InjectionPaneState, _ part: ScreenEcho.Part, of write: AutomationWrite) -> WaitTally {
    var next = self
    next.looks += 1
    guard let screen = state.screen else {
      next.readings["noScreen", default: 0] += 1
      return next
    }
    let look = ScreenEcho.look(part, of: write.injection, on: screen, takesTextBefore: write.kind == .deliverNow)
    next.readings[look.unseen?.rawValue ?? ScreenLook.word(look.reading), default: 0] += 1
    if next.firstLineOnScreenAt == nil, ScreenEcho.showsLine(of: write.injection, on: screen) {
      next.firstLineOnScreenAt = state.now
    }
    return next
  }
}
