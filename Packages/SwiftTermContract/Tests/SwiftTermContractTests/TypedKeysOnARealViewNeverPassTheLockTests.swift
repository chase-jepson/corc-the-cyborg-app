import AppKit
import SessionPaneCore
import SwiftTerm
import XCTest

/// The input-lock safety rule, pinned against a SwiftTerm upgrade: no key typed on a real SwiftTerm
/// `TerminalView` reads as a terminal reply, a focus report or a mouse report. If one did, the lock on
/// the pane's input would let that key through as if the terminal had written it.
///
/// This pins the SwiftTerm write patterns the classifier relies on: Option-as-Meta is two writes (`ESC`,
/// then the key), typed text is one write, F3 is `ESC O R` or `CSI 13~` (never `CSI 1;2R`), and a 1005
/// mouse report is at most two bytes per coordinate. A SwiftTerm that sent Meta-`[` as one `ESC [`
/// write, or F3 as `CSI 1;2R`, would turn RED here. The sample is a slice of a full sweep (17,310
/// writes, zero offenders on 1.18.0), kept under about 3 s.
@MainActor
final class TypedKeysOnARealViewNeverPassTheLockTests: XCTestCase {
  private final class Routed: NSObject, TerminalViewDelegate {
    var router = PaneInputRouter()
    var forwarded: [(kind: PaneInputKind, bytes: Data)] = []

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
      let bytes = Data(data)
      if case .forward(let kind) = router.route(bytes) { forwarded.append((kind, bytes)) }
    }

    func feed(_ view: TerminalView, _ text: String) {
      router.willFeed(isAnswered: false)
      view.feed(byteArray: Array(text.utf8)[...])
      router.didFeed()
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  private struct Key {
    let chars: String
    let ignoring: String
    let code: UInt16
  }

  private static let functionKeyScalars: [(Int, UInt16)] = [
    (NSF1FunctionKey, 122), (NSF2FunctionKey, 120), (NSF3FunctionKey, 99), (NSF4FunctionKey, 118),
    (NSF5FunctionKey, 96), (NSF6FunctionKey, 97), (NSF7FunctionKey, 98), (NSF8FunctionKey, 100),
    (NSF9FunctionKey, 101), (NSF10FunctionKey, 109), (NSF11FunctionKey, 103), (NSF12FunctionKey, 111),
    (NSUpArrowFunctionKey, 126), (NSDownArrowFunctionKey, 125), (NSLeftArrowFunctionKey, 123),
    (NSRightArrowFunctionKey, 124), (NSHomeFunctionKey, 115), (NSEndFunctionKey, 119),
    (NSPageUpFunctionKey, 116), (NSPageDownFunctionKey, 121), (NSDeleteFunctionKey, 117),
  ]

  private static var keys: [Key] {
    var keys: [Key] = []
    for c in "amoqr09[];,.O" { keys.append(Key(chars: String(c), ignoring: String(c), code: 0)) }
    for c in "PQRSM" { keys.append(Key(chars: String(c), ignoring: String(c).lowercased(), code: 0)) }
    for c in ["é", "€", "中", "😀"] { keys.append(Key(chars: c, ignoring: c, code: 0)) }
    let named: [(String, UInt16)] = [("\r", 36), ("\t", 48), ("\u{1B}", 53), ("\u{7F}", 51), (" ", 49)]
    for (c, code) in named { keys.append(Key(chars: c, ignoring: c, code: code)) }
    for (scalar, code) in functionKeyScalars {
      let c = String(UnicodeScalar(UInt32(scalar))!)
      keys.append(Key(chars: c, ignoring: c, code: code))
    }
    return keys
  }

  /// Plain, DECCKM, kitty, S8C1T, bracketed paste.
  private static let modes = ["", "\u{1B}[?1h", "\u{1B}[>3u", "\u{1B} G", "\u{1B}[?2004h"]

  private static let modifierSets: [NSEvent.ModifierFlags] = [
    [], .shift, .control, .option, [.control, .shift], [.control, .option],
  ]

  private func event(_ type: NSEvent.EventType, _ key: Key, _ flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
      characters: key.chars, charactersIgnoringModifiers: key.ignoring, isARepeat: false, keyCode: key.code)!
  }

  func testNoTypedKeyReadsAsAReplyAFocusOrAMouseReport() {
    var offenders: [String] = []
    var writes = 0
    for mode in Self.modes {
      for isOptionMeta in [true, false] {
        for key in Self.keys {
          for flag in Self.modifierSets {
            let isFunctionKey = key.chars.unicodeScalars.first.map { $0.value >= 0xF700 && $0.value <= 0xF8FF } ?? false
            let flags = isFunctionKey ? flag.union(.function) : flag
            let routed = Routed()
            let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
            view.optionAsMetaKey = isOptionMeta
            view.terminalDelegate = routed
            if !mode.isEmpty { routed.feed(view, mode) }
            routed.forwarded = []
            view.keyDown(with: event(.keyDown, key, flags))
            view.keyUp(with: event(.keyUp, key, flags))
            for write in routed.forwarded where !write.bytes.isEmpty {
              writes += 1
              switch write.kind {
              case .terminalReply, .focus, .mouse:
                let hex = write.bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
                offenders.append("mode=\(mode.debugDescription) meta=\(isOptionMeta) key=\(key.chars.debugDescription) flags=\(flags.rawValue) -> \(write.kind) [\(hex)]")
              default: break
              }
            }
          }
        }
      }
    }
    XCTAssertGreaterThan(writes, 1000, "the sweep must reach the view's real writes")
    XCTAssertEqual(Set(offenders).sorted().prefix(20), [], "a typed key read as a reply, focus or mouse report")
  }
}
