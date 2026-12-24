import Foundation
import SwiftTerm
import TerminalCore

/// A headless SwiftTerm terminal for a pane nobody sees yet — a rotation's staged successor
/// (core-three §3.8, A6a). It reads the pane's output at the size of the cell the pane will take, so it
/// knows where the cursor is, and answers ONLY a cursor-position report (`CSI 6 n` → `CSI row ; col R`):
/// codex-cli waits for that answer before it draws. Every other answer SwiftTerm would give (device
/// attributes, status, colors) is dropped: color queries are the read loop's
/// (`TerminalColorQueryResponder`), and Claude starts with no answers at all (C0). With
/// `answersCursorPosition` off (a Claude pane) it answers nothing.
///
/// It reads the pane's frames until adopt `stop`s it. The view that adopts the pane replays the same
/// output from the start and drops its own answers to the frames up to the sequence `stop` returned —
/// and only those: a frame after it was never read here, so the view answers it. Each query is answered
/// once (I28). Thread-safe: frames arrive on the attaching thread (the replay) and on the pane's read
/// loop.
public final class StagedPaneTerminal: @unchecked Sendable {
  private let lock = NSLock()
  private let terminal: Terminal
  /// Held strongly: SwiftTerm keeps its delegate weakly.
  private let answers: Answers
  private var lastSequence: UInt64?
  private var isStopped = false

  /// `reply` answers with the cursor's row and column, which the pane writes as its cursor-position
  /// report (`SessionPane.answerCursorPosition`) — never text: there is no view yet.
  public init(
    rows: UInt16, columns: UInt16, answersCursorPosition: Bool,
    reply: @escaping @Sendable (_ row: UInt16, _ column: UInt16) -> Void
  ) {
    answers = Answers(isOn: answersCursorPosition, reply: reply)
    terminal = Terminal(
      delegate: answers, options: TerminalOptions(cols: max(Int(columns), 1), rows: max(Int(rows), 1), scrollback: 0))
  }

  /// Reads `frame` and answers its cursor reports; once stopped, reads nothing.
  public func feed(_ frame: TerminalFrame) {
    lock.withLock {
      guard !isStopped else { return }
      terminal.feed(byteArray: [UInt8](frame.bytes))
      lastSequence = max(lastSequence ?? frame.sequence, frame.sequence)
    }
  }

  /// Stops reading, and returns the last frame sequence it read, in one step: no frame is read after
  /// the bound is taken, so every frame above it is the view's to answer. nil when it read none.
  public func stop() -> UInt64? {
    lock.withLock {
      isStopped = true
      return lastSequence
    }
  }

  /// How many cursor-position reports it has sent.
  public var answeredCount: Int {
    lock.withLock { answers.count }
  }

  /// The row and column of one cursor-position report — `CSI <row> ; <column> R`, with CSI as `ESC [` or
  /// the 8-bit `0x9B` — or nil for anything else. The private form (`CSI ? … R`, from `CSI ? 6 n`) is
  /// not one, nor a number past a terminal's size.
  static func cursorPosition(_ bytes: ArraySlice<UInt8>) -> (row: UInt16, column: UInt16)? {
    var body = bytes
    if body.starts(with: [0x1B, 0x5B]) {
      body = body.dropFirst(2)
    } else if body.first == 0x9B {
      body = body.dropFirst()
    } else {
      return nil
    }
    guard body.last == UInt8(ascii: "R") else { return nil }
    let fields = body.dropLast().split(separator: UInt8(ascii: ";"), omittingEmptySubsequences: false)
    let numbers = fields.compactMap { field -> UInt16? in
      guard !field.isEmpty, field.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else { return nil }
      return UInt16(String(decoding: field, as: UTF8.self))
    }
    guard fields.count == 2, numbers.count == 2 else { return nil }
    return (numbers[0], numbers[1])
  }

  /// SwiftTerm's every answer arrives here (`send`); the protocol's other calls keep their defaults.
  /// Used only under the terminal's lock.
  private final class Answers: TerminalDelegate {
    let isOn: Bool
    let reply: @Sendable (UInt16, UInt16) -> Void
    var count = 0

    init(isOn: Bool, reply: @escaping @Sendable (UInt16, UInt16) -> Void) {
      self.isOn = isOn
      self.reply = reply
    }

    func send(source: Terminal, data: ArraySlice<UInt8>) {
      guard isOn, let position = StagedPaneTerminal.cursorPosition(data) else { return }
      count += 1
      reply(position.row, position.column)
    }
  }
}
