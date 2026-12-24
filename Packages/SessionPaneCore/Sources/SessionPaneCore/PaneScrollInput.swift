import Foundation

/// Whether one write into a pane may move a full-screen Claude's view of its conversation off its bottom (cl5b,
/// review-cl5d M2): the owner's keys, pastes and mouse reports from the view, and Corc's own injector writes, read
/// the same way. Claude 2.1.302 and 2.1.303 turn mouse reporting on, so the wheel scrolls Claude's own flow, and
/// SwiftTerm sends a key with the kitty flags Claude pushes (5: Esc as `ESC[27u`, Ctrl-letter as `ESC[<code>;5u`).
///
/// An allow-list, fail closed: anything not on it may scroll.
/// - Harmless on every version: printable text, Backspace (DEL), Return, a bracketed paste (its markers, alone too,
///   and its text), focus reports, the terminal's own replies in their known shapes (cursor position, device
///   attributes, the theme report `ESC[?997;…n`; `isReplyShape`), a kitty key's release, and pointer motion with no
///   button held.
/// - Harmless only where a probe measured the scroll inputs (lane-v1p on 2.1.303,
///   `docs/evidence/v1p-claude-scroll-inputs-2026-10-18.md`): the keys and mouse reports below, in the byte forms a
///   Corc pane sends, kitty and legacy. Only the wheel up and Page Up left the bottom there.
public enum PaneScrollInput {
  public enum Verdict: Sendable, Equatable {
    case harmless
    /// Harmless on a version whose scroll inputs a probe measured; may scroll on any other.
    case harmlessWhereProven
    case mayScroll
  }

  public static func verdict(_ bytes: Data, kind: PaneInputKind) -> Verdict {
    if bytes == PaneInputBytes.bracketedPasteStart || bytes == PaneInputBytes.bracketedPasteEnd { return .harmless }
    switch kind {
    case .paste, .pasteEdge, .enter, .keyRelease, .focus:
      return .harmless
    case .terminalReply:
      return isReplyShape(PaneInputBytes.sevenBit(bytes)) ? .harmless : .mayScroll
    case .textKey where bytes == Data([0x7F]) || isPlainText(bytes):
      return .harmless
    case .mouse where isHover(bytes):
      return .harmless
    case .textKey, .key, .sendNow, .chordPrefix, .mouse:
      return provenHarmless.contains(bytes) ? .harmlessWhereProven : .mayScroll
    }
  }

  /// Text with no control character (`PaneInputBytes.isTextOrErase` would also take the erase keys).
  static func isPlainText(_ bytes: Data) -> Bool {
    guard let text = String(data: bytes, encoding: .utf8), !text.isEmpty else { return false }
    return text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F && !(0x80...0x9F).contains($0.value) }
  }

  /// The shapes of the terminal's own answers: an OSC or DCS string, and the CSI answers SwiftTerm writes — the cursor
  /// position (`R`), device attributes (`?…c`, `>…c`), a status or the theme report (`…n`), a mode report (`…$y`), a
  /// window report (`…t`), the kitty flags (`?…u`). Anything else the classifier left over is unclassified.
  static func isReplyShape(_ bytes: Data) -> Bool {
    let bytes = Array(bytes)
    guard bytes.count >= 3, bytes[0] == 0x1B else { return false }
    if bytes[1] == UInt8(ascii: "]") || bytes[1] == UInt8(ascii: "P") { return true }
    guard bytes[1] == UInt8(ascii: "["), let final = bytes.last else { return false }
    let body = bytes[2..<(bytes.count - 1)]
    guard body.allSatisfy({ (0x30...0x3F).contains($0) || $0 == UInt8(ascii: "$") }) else { return false }
    let marker = body.first
    switch final {
    case UInt8(ascii: "R"), UInt8(ascii: "n"), UInt8(ascii: "t"): return true
    case UInt8(ascii: "c"): return marker == UInt8(ascii: "?") || marker == UInt8(ascii: ">")
    case UInt8(ascii: "y"): return body.last == UInt8(ascii: "$")
    case UInt8(ascii: "u"): return marker == UInt8(ascii: "?")
    default: return false
    }
  }

  /// An SGR pointer report (`ESC [ < b ; x ; y M`) whose button code has the motion bit (32), no button held (low
  /// bits 3) and no wheel bit (64 or 128); modifier bits (4, 8, 16) don't matter.
  static func isHover(_ bytes: Data) -> Bool {
    guard let button = sgrButton(bytes), bytes.last == UInt8(ascii: "M") else { return false }
    return button & 32 != 0 && button & 3 == 3 && button & (64 | 128) == 0
  }

  /// The button code of an SGR mouse report, or nil.
  static func sgrButton(_ bytes: Data) -> Int? {
    let prefix = Data("\u{1B}[<".utf8)
    guard bytes.starts(with: prefix), let last = bytes.last, last == UInt8(ascii: "M") || last == UInt8(ascii: "m") else {
      return nil
    }
    let fields = String(decoding: bytes.dropFirst(prefix.count).dropLast(), as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
    guard fields.count == 3, fields.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else {
      return nil
    }
    return Int(fields[0])
  }

  /// lane-v1p's proven-harmless keys on 2.1.303, each in its kitty form (flags 5) and its legacy one: Esc,
  /// Shift-Tab, the arrows, Home, End, Tab, Ctrl-U, Ctrl-W, Ctrl-H, Delete, Ctrl-A, Ctrl-E, Ctrl-K, ⌥B, ⌥F, Ctrl-C,
  /// Ctrl-L. Never Page Up (it scrolls), nor any key with a modifier the probe did not send.
  static let provenHarmlessKeys: Set<String> = [
    "\u{1B}", "\u{1B}[27u", "\u{1B}[Z", "\u{1B}[9;2u", "\u{1B}[A", "\u{1B}[B", "\u{1B}[C", "\u{1B}[D", "\u{1B}[H",
    "\u{1B}[F", "\t", "\u{15}", "\u{1B}[117;5u", "\u{17}", "\u{1B}[119;5u", "\u{08}", "\u{1B}[104;5u", "\u{1B}[3~",
    "\u{01}", "\u{1B}[97;5u", "\u{05}", "\u{1B}[101;5u", "\u{0B}", "\u{1B}[107;5u", "\u{1B}b", "\u{1B}[98;3u",
    "\u{1B}f", "\u{1B}[102;3u", "\u{03}", "\u{1B}[99;5u", "\u{0C}", "\u{1B}[108;5u",
  ]

  /// lane-v1p's proven-harmless mouse reports on 2.1.303, by SGR button code with no modifier: the wheel down (65),
  /// a left (0), middle (1) or right (2) press or release, and a left drag (32, motion with the left button held).
  static let provenHarmlessButtons: Set<Int> = [65, 0, 1, 2, 32]

  private static let provenHarmless = ProvenHarmless()

  /// The proven-harmless inputs, matched on their exact bytes.
  private struct ProvenHarmless: Sendable {
    let keys = Set(PaneScrollInput.provenHarmlessKeys.map { Data($0.utf8) })

    func contains(_ bytes: Data) -> Bool {
      if keys.contains(bytes) { return true }
      guard let button = PaneScrollInput.sgrButton(bytes), PaneScrollInput.provenHarmlessButtons.contains(button) else {
        return false
      }
      // The wheel and the drag report a press only; the clicks a press and a release.
      return bytes.last == UInt8(ascii: "M") || button < 3
    }
  }
}
