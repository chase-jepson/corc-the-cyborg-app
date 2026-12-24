import Foundation

/// How Corc reads the bytes a pane's terminal view sends to the PTY. One owner for both readers:
/// `PaneActivity` (is the output after a write an echo, not work?) and the keystroke tap
/// (`PaneInputClassifier`, core-three I1b #2: is a write the user's own key, paste or Enter?).
///
/// The terminal's own reports all start with ESC: focus in/out, mouse reports (Claude tracks every
/// mouse move, DECSET 1003), and the answers to a program's queries — cursor position (CPR), device
/// attributes (DA), modes (DECRQM), the kitty keyboard flags, OSC and DCS replies, window reports.
public enum PaneInputBytes {
  public static let bracketedPasteStart = Data("\u{1B}[200~".utf8)
  public static let bracketedPasteEnd = Data("\u{1B}[201~".utf8)
  /// The focus reports a terminal sends when its view gains or loses keyboard focus (DECSET 1004).
  public static let focusReports = [Data("\u{1B}[I".utf8), Data("\u{1B}[O".utf8)]

  public static func containsFocusReport(_ bytes: Data) -> Bool {
    focusReports.contains { bytes.range(of: $0) != nil }
  }

  /// Typed by Chase: text, Return, Backspace, a control key, or a bracketed paste. The terminal's own
  /// reports all start with ESC — above all mouse reports: the very click that focuses a pane reports
  /// itself. After S8C1T the same reports lead with an 8-bit C1 byte; they read in their 7-bit form
  /// (`sevenBit`), as the classifier does, so an 8-bit answer is never typed (review-hyg9 L4).
  public static func isTyped(_ bytes: Data) -> Bool {
    let bytes = sevenBit(bytes)
    guard let first = bytes.first else { return false }
    return first != 0x1B || bytes.starts(with: bracketedPasteStart)
  }

  /// A write with a Return or line feed that does not start a bracketed paste: the prompt is sent.
  /// Only a paste sent as ONE write is caught by that check. SwiftTerm sends a paste as three writes —
  /// `ESC[200~`, the text, `ESC[201~` — so a multi-line paste's text write does count as a submit here.
  /// The closing `ESC[201~` then counts as a key (`isEscapeKey`, final `~`) and opens the echo window
  /// again, so the paste's redraw is still echo (review 2026-09-30). `PaneInputClassifier` keeps the
  /// paste's state across its writes instead.
  public static func isSubmit(_ bytes: Data) -> Bool {
    !bytes.starts(with: bracketedPasteStart) && bytes.contains(where: { $0 == 0x0D || $0 == 0x0A })
  }

  /// A key that starts with ESC (review 2026-09-30):
  /// - Esc alone, or ESC and one other byte: Option-as-Meta (`ESC b`, `ESC f`, ⌥⌫ `ESC DEL`);
  /// - `ESC [` or `ESC O`, parameters of digits, `;` and `:` only, and a key's final byte: arrows,
  ///   Home, End (`A`–`D`, `H`, `F`), Delete, Page Up/Down, Insert (`~`), Shift-Tab (`Z`), and the kitty
  ///   keyboard protocol Codex turns on (`CSI 119;5u`, Ctrl-W). A paste's closing `ESC[201~` matches
  ///   too, which keeps a multi-line paste echo (`isSubmit`);
  /// - F1–F4 (review-i1b B6): `ESC O P` … `ESC O S`, and the kitty form `CSI P`, `CSI 1;2Q`, `CSI 1;5S`.
  ///   Never `CSI … R`: that is the cursor-position answer, and kitty sends F3 as `CSI 13~` for it.
  /// Never what the terminal reports: mouse (`ESC [ <`, `ESC [ M`), focus (`ESC [ I`/`O`), answers
  /// with `?`, `>` or `$`, cursor position (`R`), window (`t`) or device attributes (`c`).
  public static func isEscapeKey(_ bytes: Data) -> Bool {
    let bytes = Array(bytes)
    guard bytes.first == 0x1B else { return false }
    if bytes.count == 1 { return true }
    guard bytes[1] == 0x5B || bytes[1] == 0x4F else { return bytes.count == 2 }
    let finals = bytes[1] == 0x4F ? ss3KeyFinals : csiKeyFinals
    guard bytes.count >= 3, let final = bytes.last, finals.contains(final) else { return false }
    return bytes[2..<(bytes.count - 1)].allSatisfy { (0x30...0x39).contains($0) || $0 == 0x3B || $0 == 0x3A }
  }

  /// Typed text, or a key that only erases it (lane-rsafe): whatever such a write did, a later look at an empty
  /// input box shows it undone. Text: printable characters only — no control character (so no Return, line feed,
  /// Tab or ESC), no private-use or unassigned scalar. Erase keys, in their legacy bytes: Backspace (DEL), Ctrl-H,
  /// Ctrl-U, Ctrl-W, ⌥⌫ (`ESC DEL`) and forward Delete (`ESC [ 3 ~`). Every other key is not: Esc, the arrows,
  /// Tab, Shift-Tab, the function keys, other control and Meta keys, a kitty-encoded key — it may have picked,
  /// toggled or rewound something no input box shows. Read on the 7-bit form (`sevenBit`).
  public static func isTextOrErase(_ bytes: Data) -> Bool {
    if eraseKeys.contains(bytes) { return true }
    guard !bytes.isEmpty, let text = String(data: bytes, encoding: .utf8) else { return false }
    return text.unicodeScalars.allSatisfy { !nonTextCategories.contains($0.properties.generalCategory) }
  }

  static let eraseKeys: Set<Data> = [
    Data([0x7F]), Data([0x08]), Data([0x15]), Data([0x17]), Data([0x1B, 0x7F]), Data("\u{1B}[3~".utf8),
  ]
  private static let nonTextCategories: Set<Unicode.GeneralCategory> = [
    .control, .privateUse, .unassigned, .surrogate, .lineSeparator, .paragraphSeparator,
  ]

  static let csiKeyFinals = Set("ABCDFH~uZPQS".utf8)
  /// F3 is `ESC O R` here: an SS3 sequence is never a terminal's answer.
  private static let ss3KeyFinals = csiKeyFinals.union("R".utf8)

  /// `bytes` with a leading 8-bit C1 control written in its 7-bit form, ESC and the byte less 0x40
  /// (review-i1b B6): after S8C1T (`ESC SP G`) a terminal sends its answers, mouse and focus reports
  /// with `0x9B` for `ESC [`, `0x90` for DCS, `0x9D` for OSC. UTF-8 text never starts with 0x80–0x9F.
  static func sevenBit(_ bytes: Data) -> Data {
    guard let first = bytes.first, (0x80...0x9F).contains(first) else { return bytes }
    return Data([0x1B, first - 0x40]) + bytes.dropFirst()
  }
}

/// What one write from a pane's terminal view is (core-three A10, I1b #2).
public enum PaneInputKind: Sendable, Equatable {
  /// Typed text, or a key that only erases it: Backspace, Delete, Ctrl-H, Ctrl-U, Ctrl-W, ⌥⌫
  /// (`PaneInputBytes.isTextOrErase`, lane-rsafe).
  case textKey
  /// Any other key: a control, editing, arrow or function key, Esc, Tab, a Meta key — and any key the tap
  /// can't place, so a key is never read as text by mistake.
  case key
  /// Return on its own: it may send the prompt.
  case enter
  /// Claude's send-now chord (`chat:sendNow`, lane-sendnow): Ctrl-Return, or Ctrl-S as the very next write after
  /// Ctrl-X, or the two in one write — each in a form Claude 2.1.310 reads as a key. In a Claude pane it may send the
  /// prompt as Return does; the pane's input machine decides by its CLI (a Codex pane reads it as any other key).
  case sendNow
  /// Ctrl-X, and what comes after it that types nothing into Claude's box (lane-sendnow): Claude 2.1.310 binds Ctrl-X
  /// only as a chord's first key, and the key that ends the chord without sending it drops or runs as a chord action
  /// (Ctrl-X Ctrl-E's editor, Ctrl-X Ctrl-K's stop). A paste in the chord is read so too (fail closed). A key to the
  /// draft, never a text edit, never a typed key to the owner's prompt proof (review-sendnow MUST-2).
  case chordPrefix
  /// The text of a bracketed paste (or of a drop, which arrives the same way).
  case paste
  /// `ESC[200~` or `ESC[201~` on its own: an edge of a paste, not text.
  case pasteEdge
  /// A kitty keyboard key release (event type 3): the key's press was already counted.
  case keyRelease
  case mouse
  case focus
  /// Anything else the terminal sends on its own: answers to a program's queries.
  case terminalReply

  /// Keys, Enter and paste text: what the typing hold and the owner's prompt proof count (A10).
  public var isUserInput: Bool {
    switch self {
    case .textKey, .key, .enter, .sendNow, .chordPrefix, .paste: true
    case .pasteEdge, .keyRelease, .mouse, .focus, .terminalReply: false
    }
  }

  /// Input that only types or erases text in the prompt (lane-rsafe): a text key, or a paste or drop. An input
  /// box seen empty after it shows it undone; any other key may have done what no box shows.
  public var isTextEdit: Bool { self == .textKey || self == .paste }

  /// What an input lock drops (I7): everything the user does with keyboard and mouse. Never a focus
  /// report or a query answer — the CLI may be waiting for one.
  public var isDroppedByInputLock: Bool {
    switch self {
    case .textKey, .key, .enter, .sendNow, .chordPrefix, .paste, .pasteEdge, .keyRelease, .mouse: true
    case .focus, .terminalReply: false
    }
  }
}

/// Reads each write a pane's terminal view sends (the keystroke tap, core-three I1b #2, A10). It keeps
/// the state of a bracketed paste across SwiftTerm's three writes (`ESC[200~`, the text, `ESC[201~`),
/// so a pasted line break is paste text, never an Enter — and the Ctrl-X chord Claude waits on, so its send-now chord
/// Ctrl-X Ctrl-S reads as one and the key that ends it otherwise reads as typing nothing (lane-sendnow). A value
/// type, one per pane.
public struct PaneInputClassifier: Sendable, Equatable {
  /// A bracketed paste's start came and its end has not.
  public var isInPaste: Bool { paste != nil }
  /// The open paste: whether its text came yet. SwiftTerm writes a paste's text in ONE write, right
  /// after the start, so a later write that is not the end means the end never came (review-i1b B6).
  private var paste: OpenPaste?
  /// The Ctrl-X whose chord waits for the key that ends it (lane-sendnow).
  private(set) var chord: PendingChord?

  private struct OpenPaste: Sendable, Equatable {
    var hasText: Bool
  }

  /// A Ctrl-X Claude holds as a chord's first key: when it was sent, and whether anything but a key release came since.
  struct PendingChord: Sendable, Equatable {
    let at: Date
    var isClean = true
  }

  /// Claude 2.1.310 cancels a chord 3 s after its first key (its keybinding provider's timeout), and a Ctrl-S after that
  /// is its stash. A Ctrl-S sends only this soon after the Ctrl-X: 1.5 s short of Claude's 3 s, for the keys' way to
  /// Claude (an owner presses the pair well under a second apart). Later — or earlier, after a backward step of the
  /// wall clock — it is a key (fail closed: the draft holds).
  static let chordSendSeconds: TimeInterval = 1.5

  public init() {}

  /// `time`: when the write was sent; it bounds Claude's chord (`chordSendSeconds`).
  ///
  /// Claude reads only keys in its chord resolver (2.1.310). The first key after a Ctrl-X ends the chord: Ctrl-S sends
  /// now, Return (or Ctrl-M) is queue-submit, any other key is dropped, cancels (Esc, a second Ctrl-X) or runs a chord
  /// action (Ctrl-E, Ctrl-K, Ctrl-A, Tab) — none of them types into the box: `.chordPrefix`. Ctrl-X Ctrl-M stays a key
  /// (Corc reads no Ctrl-M Enter: fail closed). A paste goes past the resolver: Claude types it and its chord waits
  /// on; it reads as `.chordPrefix` (no text edit, no proof: fail closed). A mouse, focus or terminal report leaves the
  /// chord waiting too. After any of them a Ctrl-S is a key (fail closed: the draft holds).
  public mutating func classify(_ bytes: Data, at time: Date = Date()) -> PaneInputKind {
    let kind = classifyAlone(bytes)
    guard kind != .keyRelease else { return kind }
    guard let pending = chord else { return opening(kind, bytes, at: time) }
    guard Self.isKey(kind) else {
      chord?.isClean = false
      return kind == .paste ? .chordPrefix : kind
    }
    chord = nil
    return Self.ending(kind, bytes, pending: pending, at: time)
  }

  /// A key with no chord waiting: Ctrl-X starts one.
  private mutating func opening(_ kind: PaneInputKind, _ bytes: Data, at time: Date) -> PaneInputKind {
    guard kind == .key, Self.isCtrlLetter(PaneInputBytes.sevenBit(bytes), "x") else { return kind }
    chord = PendingChord(at: time)
    return .chordPrefix
  }

  /// The key that ends the chord `pending` started.
  private static func ending(_ kind: PaneInputKind, _ bytes: Data, pending: PendingChord, at time: Date) -> PaneInputKind {
    if kind == .enter { return .enter }
    let key = PaneInputBytes.sevenBit(bytes)
    guard kind == .key else { return .chordPrefix }
    if isCtrlLetter(key, "s") {
      let elapsed = time.timeIntervalSince(pending.at)
      return pending.isClean && (0..<chordSendSeconds).contains(elapsed) ? .sendNow : .key
    }
    return isCtrlLetter(key, "m") ? .key : .chordPrefix
  }

  /// A key's kinds, before the chord reads them: what Claude's chord resolver takes.
  private static func isKey(_ kind: PaneInputKind) -> Bool {
    switch kind {
    case .textKey, .key, .enter, .sendNow, .chordPrefix: true
    case .paste, .pasteEdge, .keyRelease, .mouse, .focus, .terminalReply: false
    }
  }

  /// A write the input lock dropped: Claude never saw it. Its own step in the chord is undone — a dropped Ctrl-X starts
  /// no chord, a dropped key ends none — and a chord that waits goes on, no longer clean: a Ctrl-S after it is a key
  /// (fail closed; review-sendnow LOW-1).
  mutating func undoDropped(chordBefore: PendingChord?) {
    chord = chordBefore.map { PendingChord(at: $0.at, isClean: false) }
  }

  private mutating func classifyAlone(_ bytes: Data) -> PaneInputKind {
    if let paste {
      if let kind = continuePaste(bytes, hasText: paste.hasText) { return kind }
      self.paste = nil
    }
    if bytes.starts(with: PaneInputBytes.bracketedPasteStart) { return startPaste(bytes) }
    let bytes = PaneInputBytes.sevenBit(bytes)
    if PaneInputBytes.focusReports.contains(bytes) { return .focus }
    if Self.isMouseReport(bytes) { return .mouse }
    if bytes == Self.carriageReturn || Self.isKittyEnter(bytes) { return .enter }
    if Self.isSendNow(bytes) { return .sendNow }
    if Self.isKittyRelease(bytes) { return .keyRelease }
    if PaneInputBytes.isTyped(bytes) || PaneInputBytes.isEscapeKey(bytes) {
      return PaneInputBytes.isTextOrErase(bytes) ? .textKey : .key
    }
    return .terminalReply
  }

  private mutating func startPaste(_ bytes: Data) -> PaneInputKind {
    let text = bytes.dropFirst(PaneInputBytes.bracketedPasteStart.count)
    if let end = text.range(of: PaneInputBytes.bracketedPasteEnd) {
      return text[..<end.lowerBound].isEmpty ? .pasteEdge : .paste
    }
    paste = OpenPaste(hasText: !text.isEmpty)
    return text.isEmpty ? .pasteEdge : .paste
  }

  /// A write inside an open paste: its end, or its one text write. nil when its text came already and
  /// this write is not its end: the paste is over, and the write is read on its own.
  private mutating func continuePaste(_ bytes: Data, hasText: Bool) -> PaneInputKind? {
    guard let end = bytes.range(of: PaneInputBytes.bracketedPasteEnd) else {
      guard !hasText else { return nil }
      paste = OpenPaste(hasText: true)
      return .paste
    }
    paste = nil
    return end.lowerBound == bytes.startIndex ? .pasteEdge : .paste
  }

  private static let carriageReturn = Data([0x0D])

  /// SGR (`ESC [ <`), X10 and DECSET 1005 (`ESC [ M` + three values) and urxvt (`ESC [ n ; n ; n M`)
  /// mouse reports.
  static func isMouseReport(_ bytes: Data) -> Bool {
    let bytes = Array(bytes)
    guard bytes.count >= 3, bytes[0] == 0x1B, bytes[1] == 0x5B else { return false }
    if bytes[2] == UInt8(ascii: "<") { return bytes.last == UInt8(ascii: "M") || bytes.last == UInt8(ascii: "m") }
    if bytes[2] == UInt8(ascii: "M") { return isThreeMouseValues(bytes[3...]) }
    guard bytes.last == UInt8(ascii: "M") else { return false }
    return bytes[2..<(bytes.count - 1)].allSatisfy { (0x30...0x39).contains($0) || $0 == 0x3B }
      && bytes.filter { $0 == 0x3B }.count == 2
  }

  /// The three values after `ESC [ M`: X10's one byte each, or DECSET 1005's UTF-8 (review-i1b B6), one
  /// byte below 0x80 and two past it (SwiftTerm writes up to 2047, its lead byte 0xC0–0xDF).
  private static func isThreeMouseValues(_ values: ArraySlice<UInt8>) -> Bool {
    if values.count == 3 { return true }
    var index = values.startIndex
    var count = 0
    while index < values.endIndex {
      let lead = values[index]
      if lead < 0x80 {
        index += 1
      } else if (0xC0...0xDF).contains(lead), index + 1 < values.endIndex, (0x80...0xBF).contains(values[index + 1]) {
        index += 2
      } else {
        return false
      }
      count += 1
    }
    return count == 3
  }

  /// The parameters of a kitty keyboard key event `ESC [ code ; modifiers : type u`, or nil.
  private static func kittyKey(_ bytes: Data) -> (code: String, modifiers: String?, type: String?)? {
    guard bytes.count >= 4, bytes.starts(with: Data([0x1B, 0x5B])), bytes.last == UInt8(ascii: "u") else { return nil }
    let body = String(decoding: bytes.dropFirst(2).dropLast(), as: UTF8.self)
    guard !body.isEmpty, body.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ";" || $0 == ":") }) else { return nil }
    let fields = body.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
    let code = fields[0].split(separator: ":").first.map(String.init) ?? ""
    guard fields.count > 1 else { return (code, nil, nil) }
    let modifier = fields[1].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
    return (code, modifier.first, modifier.count > 1 ? modifier[1] : nil)
  }

  private static let ctrlBit = 4
  /// Caps Lock (64) and Num Lock (128): SwiftTerm reports Caps Lock on every key it encodes, and Claude reads only
  /// Shift, Meta, Ctrl and Super (lane-sendnow).
  private static let lockBits = 64 | 128

  /// A kitty key's modifier bits (the field less one) without the lock bits; none with no field, nil for no number.
  private static func modifierBits(_ field: String?) -> Int? {
    guard let field else { return 0 }
    guard let value = Int(field), value >= 1 else { return nil }
    return (value - 1) & ~lockBits
  }

  /// Return as a kitty key event with no modifier but a lock, pressed or repeated: `CSI 13 u`, `CSI 13;1 u`, Caps
  /// Lock's `CSI 13;65 u` (lane-sendnow).
  private static func isKittyEnter(_ bytes: Data) -> Bool {
    guard let key = kittyKey(bytes), key.code == "13", key.type != "3" else { return false }
    return modifierBits(key.modifiers) == 0
  }

  /// A kitty key as Claude 2.1.310's reader takes it, `ESC [ code(:shifted(:base)) (;modifiers) u` — no event type,
  /// no text field: its code and modifier bits, the lock bits dropped. Nil for any other form: Claude reads no key
  /// there (review-sendnow LOW-3).
  private static func claudeKey(_ bytes: Data) -> (code: String, modifiers: Int)? {
    guard bytes.count >= 4, bytes.starts(with: Data([0x1B, 0x5B])), bytes.last == UInt8(ascii: "u") else { return nil }
    let isDigits = { (text: Substring) in text.allSatisfy { $0.isASCII && $0.isNumber } }
    let fields = String(decoding: bytes.dropFirst(2).dropLast(), as: UTF8.self)
      .split(separator: ";", omittingEmptySubsequences: false)
    let codes = fields[0].split(separator: ":", omittingEmptySubsequences: false)
    guard fields.count <= 2, codes.count <= 3, !codes[0].isEmpty, codes.allSatisfy(isDigits) else { return nil }
    guard codes.count < 3 || !codes[2].isEmpty else { return nil }
    guard fields.count == 2 else { return (String(codes[0]), 0) }
    guard !fields[1].isEmpty, isDigits(fields[1]), let bits = modifierBits(String(fields[1])) else { return nil }
    return (String(codes[0]), bits)
  }

  /// Claude's send-now chord in one write: Ctrl-Return, or Ctrl-X and Ctrl-S together (as a probe writes them).
  private static func isSendNow(_ bytes: Data) -> Bool {
    if let key = claudeKey(bytes), key.code == "13" { return key.modifiers == ctrlBit }
    if bytes == Data([0x18, 0x13]) { return true }
    guard bytes.first == 0x1B, let second = bytes.dropFirst().firstIndex(of: 0x1B) else { return false }
    return isCtrlLetter(bytes[..<second], "x") && isCtrlLetter(bytes[second...], "s")
  }

  /// Ctrl and this lowercase letter alone: its legacy control byte, or its kitty key in a form Claude reads.
  private static func isCtrlLetter(_ bytes: Data, _ letter: Character) -> Bool {
    guard let ascii = letter.asciiValue else { return false }
    if bytes.elementsEqual([ascii & 0x1F]) { return true }
    guard let key = claudeKey(Data(bytes)), key.code == String(ascii) else { return false }
    return key.modifiers == ctrlBit
  }

  /// A kitty key's release (event type 3): `CSI … u`, and every other key form with an event type —
  /// an arrow's `CSI 1;1:3A`, F1's `CSI 1;2:3P`, a `~` key's `CSI 13;1:3~` (review-i1b B6).
  private static func isKittyRelease(_ bytes: Data) -> Bool {
    if let key = kittyKey(bytes) { return key.type == "3" }
    guard PaneInputBytes.isEscapeKey(bytes), bytes.count > 2, bytes[bytes.startIndex + 1] == 0x5B else { return false }
    let fields = String(decoding: bytes.dropFirst(2).dropLast(), as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
    guard fields.count > 1 else { return false }
    let modifier = fields[1].split(separator: ":", omittingEmptySubsequences: false)
    return modifier.count > 1 && modifier[1] == "3"
  }
}

/// Joins the writes of one user paste into one PTY write (review-i1b round 2, N4). SwiftTerm sends a
/// paste as three writes — `ESC[200~`, the text, `ESC[201~` — all inside one main-thread turn; written
/// one by one, an automation write could take the session's write lock between them and land inside
/// the paste. A paste whose end never comes is let out by `flush()`, which the coordinator calls at the
/// end of the turn, so nothing is ever held back for longer.
public struct PaneWriteCoalescer: Sendable, Equatable {
  private var held: Data?

  public init() {}

  /// The bytes to write now for one admitted write; nil while a paste is open (`isInPasteAfter`: the
  /// classifier's state after this write). A `.terminalReply` is never paste text: it goes out at once
  /// and is never held inside a paste, whatever the classifier says.
  public mutating func take(_ bytes: Data, kind: PaneInputKind, isInPasteAfter: Bool) -> Data? {
    if kind == .terminalReply { return bytes }
    if held != nil || isInPasteAfter {
      held = (held ?? Data()) + bytes
      guard !isInPasteAfter else { return nil }
      defer { held = nil }
      return held
    }
    return bytes
  }

  /// What a paste with no end left held, if anything.
  public mutating func flush() -> Data? {
    defer { held = nil }
    return held
  }

  public var isHolding: Bool { held != nil }
}
