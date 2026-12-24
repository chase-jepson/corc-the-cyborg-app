import AgentSignalsCore
import AppKit
import Foundation
import SessionAllocation
import SessionPaneCore
import SwiftTerm
import XCTest

/// review-rsafe MUST-1 against a real SwiftTerm 1.18.0 `TerminalView`: the owner types `x` and erases it, then
/// presses one more key. Each write the view sends goes through `PaneInputRouter` as the coordinator routes it,
/// and into a resumed Claude pane's input machine as `AgentSignalsService.pane(_:willReceive:)` hands it on
/// (`isTextEdit: input.isTextEdit`). With a look at an empty input box long after: `x` and Backspace alone let the
/// rotation's handoff request in, but ←, ↓ (picking an agent in Claude's list), Tab, Shift-Tab, Esc or Ctrl-S
/// after them hold it, and the cutover's draft check still reads a draft.
@MainActor
final class ClaudeDraftKeysOnARealViewTests: XCTestCase {
  private final class Routed: NSObject, TerminalViewDelegate {
    var router = PaneInputRouter()
    var forwarded: [(kind: PaneInputKind, bytes: Data)] = []

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
      let bytes = Data(data)
      if case .forward(let kind) = router.route(bytes) { forwarded.append((kind, bytes)) }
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
    let name: String
    let characters: String
    var ignoring: String?
    let keyCode: UInt16
    var flags: NSEvent.ModifierFlags = []
  }

  private static let x = Key(name: "x", characters: "x", keyCode: 7)
  private static let backspace = Key(name: "Backspace", characters: "\u{7F}", keyCode: 51)
  private static let otherKeys = [
    Key(name: "←", characters: "\u{F702}", keyCode: 123, flags: [.function, .numericPad]),
    Key(name: "↓", characters: "\u{F701}", keyCode: 125, flags: [.function, .numericPad]),
    Key(name: "Tab", characters: "\t", keyCode: 48),
    Key(name: "Shift-Tab", characters: "\u{19}", ignoring: "\u{19}", keyCode: 48, flags: .shift),
    Key(name: "Esc", characters: "\u{1B}", keyCode: 53),
    Key(name: "Ctrl-S", characters: "\u{13}", ignoring: "s", keyCode: 1, flags: .control),
  ]

  private func press(_ view: TerminalView, _ key: Key) {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      let event = NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: key.flags, timestamp: 0, windowNumber: 0, context: nil,
        characters: key.characters, charactersIgnoringModifiers: key.ignoring ?? key.characters, isARepeat: false,
        keyCode: key.keyCode)!
      if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
    }
  }

  /// What the real view sent for `keys`, routed: the user's own input only, as the coordinator taps it.
  private func typed(_ keys: [Key]) -> [(kind: PaneInputKind, bytes: Data)] {
    let routed = Routed()
    let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    view.optionAsMetaKey = TerminalOptionKey.isMetaByDefault
    view.terminalDelegate = routed
    for key in keys { press(view, key) }
    return routed.forwarded.filter { $0.kind.isUserInput }
  }

  private static let origin = Date(timeIntervalSince1970: 1_791_413_000)
  private static func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

  /// A Claude pane resumed at 1 s, nothing since; `inputs` typed one a second from 10 s, as the tap records them.
  private func machine(after inputs: [(kind: PaneInputKind, bytes: Data)]) -> AgentInputStateMachine {
    var machine = AgentInputStateMachine(subscription: .claudePersonal, generation: 2)
      .applying(AgentSignal(generation: 2, at: Self.at(1), kind: .sessionStarted(.resume)))
    for (index, input) in inputs.enumerated() {
      machine = machine.recordingUserInput(
        at: Self.at(10 + TimeInterval(index)), isSubmitKey: input.kind == .enter, isTextEdit: input.kind.isTextEdit)
    }
    return machine
  }

  /// The handoff request's holds at 60 s, and the draft check's answer, with a look at an empty box just before.
  private func decide(_ machine: AgentInputStateMachine) -> (holds: [InjectionHold], unsent: UnsentInput?) {
    let look = ClaudeBoxLook(box: .empty, at: Self.at(59.95))
    let terminal = TerminalModeTracker().feeding(Data("\u{1B}[?2004h❯ ".utf8), at: Self.at(2))
    let holds = machine.injectionVerdict(
      for: .handoffRequest, now: Self.at(60), context: VerdictContext(writeGate: .allowed, terminal: terminal, claudeBox: look)
    ).holds
    return (holds, machine.unsentInput(now: Self.at(60), seen: look))
  }

  /// ⟲ `x` and its Backspace are text edits on the real view: the empty box answers them.
  func testAnErasedLetterOnARealViewLetsTheRequestIn() {
    let inputs = typed([Self.x, Self.backspace])
    XCTAssertEqual(inputs.map(\.bytes), [Data("x".utf8), Data([0x7F])])
    XCTAssertEqual(inputs.map(\.kind), [.textKey, .textKey])
    let decided = decide(machine(after: inputs))
    XCTAssertEqual(decided.holds, [])
    XCTAssertNil(decided.unsent)
  }

  /// ⟲ Each other key after the erase, as the real view sends it, holds the request and keeps the draft.
  func testEachOtherKeyAfterTheEraseHoldsOnARealView() {
    for key in Self.otherKeys {
      let inputs = typed([Self.x, Self.backspace, key])
      XCTAssertEqual(inputs.count, 3, "\(key.name): the view sent \(inputs.map { Array($0.bytes) })")
      guard let last = inputs.last else { continue }
      XCTAssertEqual(last.kind, .key, "\(key.name): \(Array(last.bytes))")
      let decided = decide(machine(after: inputs))
      XCTAssertEqual(decided.holds, [.userTyping], key.name)
      XCTAssertEqual(decided.unsent, .draft, key.name)
    }
  }
}
