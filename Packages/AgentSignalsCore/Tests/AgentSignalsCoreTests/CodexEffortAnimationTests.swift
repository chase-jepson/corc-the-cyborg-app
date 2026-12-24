import Foundation
import XCTest
@testable import AgentSignalsCore

/// review-cx9 DELTA 4: when the reasoning effort changes to Max or Ultra, Codex 0.161.0 animates its status
/// line for about 2.5 s (`tui/src/bottom_pane/effort_status_line.rs`): the old row slides right, the tier's
/// letters show, the new row fades in. It draws every frame with `truncate_line_to_width` — cut at the
/// width with NO "…". Frames from lane-cx10's live capture (`codex/cx10-effort-animation-screens.txt`): a
/// key started each one (the `/model` picker's Enter, or ctrl+/ from a side conversation to main).
final class CodexEffortAnimationTests: XCTestCase {
  /// The name Codex gave the captures' main thread (the mock's title).
  private let title = "Fix the login bug"

  private func screen(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: CodexScreenFixture.effortAnimationPath)
  }

  private func read(_ name: String, hasHadSubAgent: Bool = false) throws -> CodexScreenReading {
    CodexScreenReader.read(try screen(name), hasHadSubAgent: hasHadSubAgent, threadName: title)
  }

  /// Every live animation frame, how long after the key Codex drew it, and whether the session had had a
  /// second thread the rollout shows (the `/side` run: no — a side conversation writes no spawn record).
  private let frames: [(name: String, afterKey: TimeInterval, hasHadSubAgent: Bool)] = [
    ("ultra-scroll-out-start-120", 0.004, false),
    ("ultra-scroll-out-shifted-120", 0.292, false),
    ("ultra-scroll-out-cut-120", 0.467, false),
    ("ultra-label-spread-120", 0.644, false),
    ("ultra-label-120", 1.135, false),
    ("ultra-fade-in-120", 2.051, false),
    ("max-scroll-out-start-77", 0.002, false),
    ("max-fade-in-77", 2.040, false),
    ("side-to-main-start-77", 0.004, false),
    ("side-to-main-fade-in-77", 2.039, false),
    ("v1-ultra-scroll-out-start-58", 0.004, true),
    ("v1-ultra-fade-in-58", 2.034, true),
  ]

  // MARK: The screen alone

  /// ⟲ The live screens around the animation read as before it came: the titled main conversation (also
  /// after Ultra), the `/side` conversation by its `Agent` label (live: it keeps the main thread's name),
  /// rows cut with "…" by what else the screen shows (#87), the V1 sub-agent by its nickname.
  func testTheScreensAroundTheAnimationReadAsBefore() throws {
    XCTAssertEqual(try read("main-titled-120"), .mainConversation)
    XCTAssertEqual(try read("main-ultra-120"), .mainConversation)
    XCTAssertEqual(try read("side-120"), .subAgent(label: "Agent"))
    for name in ["side-77", "v1-ultra-done-58"] {
      XCTAssertEqual(try read(name, hasHadSubAgent: name.hasPrefix("v1-")), .cannotTell(.statusLineCut), name)
    }
    for name in ["main-77", "max-done-77"] {
      XCTAssertEqual(try read(name), .mainConversation, name)
    }
    XCTAssertEqual(try read("v1-main-120", hasHadSubAgent: true), .mainConversation)
    XCTAssertEqual(try read("v1-sub-120", hasHadSubAgent: true), .cannotTell(.labelMissing))
  }

  /// ⟲ The slide-out and the tier letters: a status row that doesn't start at Codex's two-column inset is a
  /// frame of the animation, whatever it holds — the old row may be another conversation's (ctrl+/ from a
  /// side conversation to main slides the side's row out). E2 (review-cx9's probe): a `/side` row of a
  /// titled session moved 40 columns, ending with the thread's own name.
  func testAMovedStatusRowCannotTell() throws {
    for name in ["ultra-scroll-out-shifted-120", "ultra-scroll-out-cut-120", "ultra-label-spread-120", "ultra-label-120"]
    {
      XCTAssertEqual(try read(name), .cannotTell(.statusLineMoving), name)
    }
    let side = "  " + String(repeating: " ", count: 40)
      + "GPT-6-Sol default · /private/tmp/commandos-probe/cx10work · Fix the login bug"
    let moved = try screen("main-titled-120").replacing([38: side])
    XCTAssertEqual(
      CodexScreenReader.read(moved, hasHadSubAgent: false, threadName: title), .cannotTell(.statusLineMoving))
    // One column past the inset is enough.
    let titled = try screen("main-titled-120")
    let oneColumn = titled.replacing([38: " " + titled.rows[38]])
    XCTAssertEqual(
      CodexScreenReader.read(oneColumn, hasHadSubAgent: false, threadName: title), .cannotTell(.statusLineMoving))
  }

  /// ⟲ review-cx9 cx10 LOW-1: in a narrow pane Codex gives the status line's left part no width, and the mode
  /// indicator sits alone, right-aligned. That is not an animation frame: its own words, still a hold. A slide-out
  /// frame — the old row, items and all — still reads as moving, also with the indicator at its right.
  func testAModeIndicatorAloneReadsAsATooNarrowPane() throws {
    let main = try screen("main-titled-120")
    let pad = "  " + String(repeating: " ", count: 80)
    for row in ["Plan mode", "Plan mode (shift+tab to cycle)"] {
      XCTAssertEqual(
        CodexScreenReader.read(main.replacing([38: pad + row]), hasHadSubAgent: false, threadName: title),
        .cannotTell(.statusLineSqueezed), row)
    }
    let slide = "  " + String(repeating: " ", count: 20)
      + "GPT-6-Sol default · /private/tmp/commandos-probe/cx10work · Fix the login bug   Plan mode"
    XCTAssertEqual(
      CodexScreenReader.read(main.replacing([38: slide]), hasHadSubAgent: false, threadName: title),
      .cannotTell(.statusLineMoving))
    XCTAssertEqual(CodexScreenDoubt.statusLineSqueezed.text, "Codex's pane is too narrow to show its status line")
  }

  // MARK: The verdict: no main reading just after a key

  /// A Codex pane at its prompt after the C0b capture's first turn, idle since.
  private func idleMachine() throws -> AgentInputStateMachine {
    let lines = try [C0bFixture.sessionMeta()] + C0bFixture.rollout("T1")
    let signals = lines.compactMap { line in
      CodexRolloutRecordParser.parse(line: line).signal(
        generation: 1, subscription: .codexPersonal, receivedAt: Clock.at(0))
    }
    return AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying(signals)
  }

  /// The same pane after the owner's key at `key`: an Enter, as on the `/model` picker's last row.
  private func machine(keyAt key: Date) throws -> AgentInputStateMachine {
    try idleMachine().recordingUserInput(at: key, isSubmitKey: true)
  }

  /// Ten seconds after the C0b capture's first turn ended.
  private var now: Date {
    get throws { try XCTUnwrap(SignalTime.isoDate("2026-10-08T17:48:30.000Z")) }
  }

  private func deliverNowHolds(_ reading: CodexScreenReading, afterKey: TimeInterval) throws -> [InjectionHold] {
    let now = try self.now
    return try machine(keyAt: now.addingTimeInterval(-afterKey))
      .injectionVerdict(for: .deliverNow, now: now, context: openContext(codexScreen: reading)).holds
  }

  /// ⟲ E3, live: every frame of the captured animations, at the moment after its key Codex drew it, holds
  /// a Deliver Now write — the one write the owner's key doesn't hold on its own. The fade-in's row is cut
  /// at the width with no "…" (`max-fade-in-77` ends `… · Fix the login bug ·`), and at 58 columns the
  /// cut hid the V1 sub-agent's nickname (`v1-ultra-fade-in-58` ends with the folder): read alone, with the
  /// sub-agent fact missed, both are the main conversation's whole row.
  func testEveryLiveAnimationFrameHoldsAtItsTimeAfterTheKey() throws {
    for frame in frames {
      for hasHadSubAgent in Set([frame.hasHadSubAgent, false]) {
        let reading = CodexScreenReader.read(try screen(frame.name), hasHadSubAgent: hasHadSubAgent, threadName: title)
        let holds = try deliverNowHolds(reading, afterKey: frame.afterKey)
        XCTAssertFalse(holds.isEmpty, "\(frame.name), sub-agent fact \(hasHadSubAgent): \(reading)")
      }
    }
    XCTAssertEqual(try read("max-fade-in-77"), .mainConversation, "the screen alone can't tell this cut")
    XCTAssertEqual(try read("v1-ultra-fade-in-58"), .mainConversation, "the screen alone, the fact missed")
    XCTAssertEqual(
      try deliverNowHolds(try read("max-fade-in-77"), afterKey: 2.040), [.codexScreenUnclear(.keyJustPressed)])
  }

  /// ⟲ E3's cut tails (review-cx9's probe): the row cut right after the name, after its space, after the
  /// separator's dot — main by the screen alone — hold within the window after a key.
  func testE3CutTailsHoldJustAfterAKey() throws {
    let base = "  GPT-6-Sol max · /private/tmp/commandos-probe/cx10work · Fix the login bug"
    for tail in ["", " ", " ·"] {
      let reading = CodexScreenReader.read(
        try screen("main-titled-120").replacing([38: base + tail]), hasHadSubAgent: false, threadName: title)
      XCTAssertEqual(try deliverNowHolds(reading, afterKey: 2.5), [.codexScreenUnclear(.keyJustPressed)], "'\(tail)'")
    }
  }

  /// ⟲ No new lasting hold: once the window after the key has passed, the main conversation takes every
  /// write kind again — the row the animation leaves reads as it should — and a pane with no key at all
  /// never had the hold. The window covers the whole animation (2.5 s from its first frame) with room for a
  /// slow first frame.
  func testTheKeyHoldEndsWithItsWindow() throws {
    let main = try read("main-ultra-120")
    XCTAssertEqual(main, .mainConversation)
    XCTAssertGreaterThanOrEqual(CodexScreenReader.keyAnimationSeconds, 3)
    XCTAssertEqual(try deliverNowHolds(main, afterKey: CodexScreenReader.keyAnimationSeconds + 0.01), [])
    XCTAssertEqual(
      try deliverNowHolds(main, afterKey: CodexScreenReader.keyAnimationSeconds - 0.01),
      [.codexScreenUnclear(.keyJustPressed)])
    let untouched = try idleMachine()
    XCTAssertNil(untouched.lastUserInputAt)
    XCTAssertEqual(
      untouched.injectionVerdict(for: .deliverNow, now: try now, context: openContext(codexScreen: main)).holds, [])
  }

  /// ⟲ Every write kind, at every checkpoint, holds in the window: a key may start the animation between a
  /// write's paste and its Enter. A sub-agent or an unclear screen keeps its own words.
  func testTheKeyHoldCoversEveryWriteKindAndCheckpoint() throws {
    let now = try self.now
    let machine = try machine(keyAt: now.addingTimeInterval(-1))
    for kind in WriteKind.allCases {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeBody, .beforeEnter] {
        let holds = machine.injectionVerdict(
          for: kind, checkpoint: checkpoint, now: now, context: openContext(codexScreen: .mainConversation)
        ).holds
        XCTAssertTrue(holds.contains(.codexScreenUnclear(.keyJustPressed)), "\(kind) \(checkpoint): \(holds)")
      }
    }
    let subAgent = machine.injectionVerdict(
      for: .deliverNow, now: now, context: openContext(codexScreen: .subAgent(label: "Agent"))
    ).holds
    XCTAssertEqual(subAgent, [.codexSubAgentShown])
    XCTAssertEqual(
      CodexScreenReader.hold(for: .cannotTell(.statusLineCut), lastKeyAt: now, now: now),
      .codexScreenUnclear(.statusLineCut))
    XCTAssertEqual(CodexScreenReader.hold(for: nil, lastKeyAt: nil, now: now), .codexScreenUnclear(.noScreen))
  }
}
