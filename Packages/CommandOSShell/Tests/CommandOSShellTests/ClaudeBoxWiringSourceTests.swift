import Foundation
import XCTest

/// The App has no test target: pins of the glue that hands a Claude pane's input box to the rotation (lane-rsafe).
/// The rule is AgentSignalsCore's (`AgentInputStateMachine`, `ClaudeBoxLook`) and tested there; the injector's
/// own pane (`MonitorInjectionPane`) takes its look in the package. These pin that the service's verdict — the
/// rotation's safe point — and its draft check before a launch and before the switch (CT-76) look at the box
/// too, with the look's time taken on the pane's own clock before the screen is read. Comments are removed
/// before anything is matched.
final class ClaudeBoxWiringSourceTests: XCTestCase {
  private static let service = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources/Orchestration/Signals/AgentSignalsService.swift")

  private static func code() throws -> String {
    try code(at: service)
  }

  private static func code(at url: URL) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: url, encoding: .utf8))
  }

  /// A file next to the service's, under `App/Sources/Orchestration/`.
  private static func orchestration(_ path: String) -> URL {
    service.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path)
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.upperBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    // A pin that can't find its body fails; it never skips.
    throw ToolbarSourcePin.SourceError(message: "unbalanced braces after \(marker)")
  }

  private static func oneLine(_ code: String) -> String {
    code.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// ⟲ The look: a Claude pane's only, its time on the monitor's clock — the one the keystroke tap stamps keys
  /// with — taken before the screen is read, so a key it may not show is never stamped before it.
  func testTheLookIsTimedBeforeTheScreenIsRead() throws {
    let look = try Self.body(
      after: "private func claudeBox(pane: UUID, provider: Provider, monitor: AgentPaneMonitor) -> ClaudeBoxLook?",
      in: try Self.code())
    XCTAssertEqual(
      Self.oneLine(look),
      "guard provider == .claude else { return nil } let lookedAt = monitor.now() "
        + "return ClaudeBoxLook(on: screen(of: pane), at: lookedAt)")
  }

  /// ⟲ The service's verdict — what the rotation's safe point reads (`RotationService` asks it for the handoff
  /// request) — carries the look of the pane it judges, taken before it reads the machine (review-rsafe LOW-2).
  func testTheVerdictCarriesTheLook() throws {
    let verdict = Self.oneLine(try Self.body(after: "func verdict(pane: UUID, kind: WriteKind", in: try Self.code()))
    let look = try XCTUnwrap(
      verdict.range(of: "let look = claudeBox(pane: pane, provider: monitor.configuration.subscription.provider, monitor: monitor)"))
    let machine = try XCTUnwrap(verdict.range(of: "let current = monitor.current"))
    XCTAssertLessThan(look.lowerBound, machine.lowerBound)
    // CX7: a Codex pane's look, on its own read of the idle main box, its time taken before the machine too.
    let codexLook = try XCTUnwrap(verdict.range(of: "let codexLookedAt = monitor.now()"))
    XCTAssertLessThan(codexLook.lowerBound, machine.lowerBound)
    XCTAssertTrue(verdict.contains("ClaudeBoxLook(codexOn: screen(of: pane), thread: thread, at: codexLookedAt) : look,"))
    XCTAssertTrue(verdict.contains("return current.signals.machine.injectionVerdict(for: kind, now: now, context: context)"))
  }

  /// ⟲ Chase's ruling of 2026-10-15 (messages on the same proof): the delivery loop's recipient and Deliver Now's
  /// check take the service's verdict — the one with the look — for every write kind, never one of their own, and
  /// the look is taken for every kind (the machine decides which kinds stand on it). The message itself goes through
  /// the one injector, whose pane looks at the screen before each drain (`MonitorInjectionPane`).
  func testTheMessagePathsTakeTheVerdictWithTheLook() throws {
    let verdict = Self.oneLine(try Self.body(after: "func verdict(pane: UUID, kind: WriteKind", in: try Self.code()))
    XCTAssertTrue(verdict.contains("at: codexLookedAt) : look,"))
    XCTAssertFalse(verdict.contains("kind =="), "the look is taken for one write kind only")
    XCTAssertFalse(verdict.contains("kind !="), "the look is taken for one write kind only")
    let seams = try Self.code(at: Self.orchestration("Messaging/MessagingSeams.swift"))
    let recipient = Self.oneLine(try Self.body(after: "func recipient(_ agent: AgentID, kind: WriteKind) async -> MessageRecipient?", in: seams))
    XCTAssertTrue(recipient.contains("let verdict = hub.signals.verdict(pane: pane.id, kind: kind)"))
    let write = Self.oneLine(try Self.body(after: "func write(", in: seams))
    XCTAssertTrue(write.contains("return await hub.injector.inject(write, into: pane, lease: lease, writeAhead: writeAhead)"))
    let actions = try Self.code(at: Self.orchestration("Messaging/MessagingService+Actions.swift"))
    let check = Self.oneLine(try Self.body(after: "func deliverNowCheck(message id: UUID) -> DeliverNowCheck", in: actions))
    XCTAssertTrue(check.contains("let now = hub.signals.verdict(pane: pane.id, kind: .deliverNow)"))
    XCTAssertTrue(check.contains("let plain = hub.signals.verdict(pane: pane.id, kind: .message)"))
    let injector = Self.oneLine(try Self.code(at: Self.orchestration("Signals/PaneInjector.swift")))
    XCTAssertTrue(injector.contains("screen: { [signals] in await signals.screen(of: pane) })"))
  }

  /// ⟲ review-rsafe MUST-1: the tap tells the monitor whether the input only typed or erased text — the
  /// classifier's own reading (`PaneInputKind.isTextEdit`, tested in SessionPaneCore and on a real view in
  /// SwiftTermContract). Any other key is no text edit.
  func testTheTapPassesWhetherTheInputOnlyEditedText() throws {
    let tap = Self.oneLine(try Self.body(after: "func pane(_ id: UUID, willReceive input: PaneInputKind)", in: try Self.code()))
    XCTAssertTrue(
      tap.contains(
        "guard let recorded = monitors.recordUserInput(pane: id, isSubmitKey: input == .enter, isSendNow: input == .sendNow, isChordPrefix: input == .chordPrefix, isTextEdit: input.isTextEdit, codexLook: codexLook) else { return }"))
  }

  /// ⟲ The draft check looks before it reads the machine: a key typed after the look is in the machine, stamped
  /// after the look, and never counts as erased.
  func testTheDraftCheckLooksBeforeItReadsTheMachine() throws {
    let draft = Self.oneLine(try Self.body(after: "func unsentInput(pane: UUID) -> UnsentInput?", in: try Self.code()))
    let look = try XCTUnwrap(draft.range(of: "claudeBox(pane: pane, provider: provider, monitor: monitor)")).lowerBound
    let machine = try XCTUnwrap(draft.range(of: "signals.machine.unsentInput(now: Date(), seen: look, terminal: signals.terminal)")).lowerBound
    XCTAssertLessThan(look, machine)
  }
}
