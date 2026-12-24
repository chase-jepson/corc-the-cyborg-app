import Foundation
import SessionAllocation
import XCTest
@testable import AgentSignalsCore

/// cl5a, PQ-3 and review-cl5d M1 — which conversation a Claude 2.1.302 pane shows, read from lane-v1o's screens
/// (`V1oScreenFixture`), and the hold it makes: a teammate's view holds every write at every check; a screen CommandOS
/// can't read holds before the first byte only. Positive evidence both ways: `⏺ main` for the main conversation,
/// `@name` in the top rule or the filled dot on another row for a teammate's.
final class ClaudeViewReaderTests: XCTestCase {
  private func read(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> ClaudeViewReading {
    ClaudeViewReader.read(try V1oScreenFixture.screen(name, file: file, line: line))
  }

  // MARK: Readings

  /// ⟲ The main conversation at 120x40, 80x24 and 58x24 — idle, ticking, with a toast, with text typed in the box,
  /// with a background sub-agent's row too: the filled dot on `main`.
  func testTheMainConversationReadsMainAtEveryWidth() throws {
    for name in ["A120 b02", "A120 a05", "A80 a05", "A80 c01", "G58 g00-main", "G120 g00-main", "F120 k06-yy", "F80 k07-bs2", "K58 k02", "K58 k18", "H120 h13-enter"] {
      XCTAssertEqual(try read(name), .main, name)
    }
  }

  /// ⟲ A teammate's view, opened by keys or by a click, at all three widths: its label in the top rule and its dot —
  /// with the box focused, with text in it, after its teammate was interrupted (idle), and with the list focused.
  func testATeammatesViewReadsTheTeammateAtEveryWidth() throws {
    for name in ["C120 k04-yy", "C120 k06-esc", "C120 k03-enter", "D120 k03-enter", "D80 k03-enter", "G120 g01-click-mate", "G80 g01-click-mate", "G58 g01-click-mate", "G58 g08-typed-enter", "F80 k04-up"] {
      XCTAssertEqual(try read(name), .teammate(name: "v1o-mate"), name)
    }
  }

  /// ⟲ review-cl5d M1 (a), R13: CommandOS's own paste replaces the mode line with "paste again to expand" and grows
  /// the box; at 58 columns the agent list leaves the screen. The teammate's view still reads as the teammate's (its
  /// label), and the main view as main (its dot). A screen with no list and no label is no teammate's.
  func testAPasteHintHidesNoMarker() throws {
    XCTAssertEqual(try read("G2_120 q02-cmd-paste"), .teammate(name: "v1o-mate"))
    XCTAssertEqual(try read("G2_120 q04-raw-paste"), .teammate(name: "v1o-mate"))
    XCTAssertEqual(try read("G2_58 q02-cmd-paste"), .teammate(name: "v1o-mate"), "the list is off screen; the label shows")
    let main = try V1oScreenFixture.screen("A120 a05")
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([36: "  paste again to expand"])), .main)
    for name in ["G120 g11-ctrlc", "G2_120 q07-ctrlc-main"] {
      XCTAssertEqual(try read(name), .noList, "\(name): every agent stopped, the list is gone")
    }
  }

  /// ⟲ review-cl5d SHOULD-2: a dialog in place of the box and the list — Claude's "Background this session?", with
  /// "Background anyway (tasks will be stopped)" selected; a teammate's permission request — shows no input box. Claude
  /// draws its box at its prompt, mid-turn too, so with none CommandOS can't vouch for where a paste goes: unclear,
  /// before the first byte. No hook tells of "Background this session?" (the signals hold only a permission request's
  /// dialog), and Deliver Now skips the typing rule: without this it pasted into the dialog.
  func testADialogInPlaceOfTheBoxIsUnclear() throws {
    for name in ["B120 after-f1-left", "B80 after-f1-left", "B120 after-f4-down", "H120 h00"] {
      XCTAssertEqual(try read(name), .unclear, name)
      XCTAssertEqual(
        ClaudeViewReader.read(try V1oScreenFixture.screen(name), hasAgents: false, isProvenLayout: true), .unclear,
        "\(name): with no agent too")
    }
    let dialog = ClaudeViewReader.read(try V1oScreenFixture.screen("B120 after-f1-left"))
    XCTAssertEqual(holds(dialog, .deliverNow, .beforePaste), [.claudeScreenUnclear], "Deliver Now holds before its first byte")
  }

  /// ⟲ The list has the keyboard (↓ at an empty box): a paste would be dropped and an Enter would act on the list.
  /// CommandOS can't vouch for the box: unclear.
  func testAFocusedListIsUnclear() throws {
    for name in ["C120 k01-down", "C120 k02-down", "F120 k05-enter", "F80 k05-enter"] {
      XCTAssertEqual(try read(name), .unclear, name)
    }
  }

  /// ⟲ Fail closed: no alternate screen, a frame half drawn, a list with no filled dot (its main row cut off), two
  /// filled dots, a filled dot on a first row that is not `main`. No view at all is the main conversation; a named
  /// session's label (no `@`) is no teammate's.
  func testWhatCannotBeReadIsUnclear() throws {
    let main = try V1oScreenFixture.screen("A120 a05")
    XCTAssertEqual(ClaudeViewReader.read(main.with(alternateScreen: false)), .notFullScreen, "off the full-screen view")
    XCTAssertEqual(
      ClaudeViewReader.read(
        PaneScreen(rows: main.rows, cursorRow: main.cursorRow, cursorColumn: main.cursorColumn, isCursorVisible: false,
                   isAlternateScreen: true, isRedrawing: true)),
      .unclear)
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([38: "", 39: "  ◯ v1o-mate  v1o mate          idle"])), .unclear, "no filled dot")
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([39: "  ⏺ v1o-mate  v1o mate"])), .unclear, "two filled dots")
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([38: "  ⏺ lead", 39: "  ◯ v1o-mate"])), .unclear, "a first row that is not main")
    XCTAssertEqual(ClaudeViewReader.read(nil), .main)
    let named = String(repeating: "─", count: 100) + " night-shift " + String(repeating: "─", count: 7)
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([32: named])), .main)
    XCTAssertEqual(ClaudeViewReader.read(main.replacing([32: named.replacingOccurrences(of: "night-shift", with: "@v1o-mate")])), .teammate(name: "v1o-mate"))
  }

  /// ⟲ corc1's ask, a known hold (named in Help and the README): an agent list longer than a 24-row pane can show,
  /// cut so that its `⏺ main` row is off screen. Synthetic, in V1o K58's 58x24 shape (no capture shows Claude's
  /// own way with a long list): the box near the top, its status and mode lines, then 14 agent rows with no filled
  /// dot. CommandOS can't tell which conversation shows, so writes hold before the first byte — "CommandOS can't
  /// tell which Claude conversation shows." — until the list fits again and `⏺ main` shows.
  func testALongListThatCutsTheMainRowHoldsUntilItFits() throws {
    let shape = try V1oScreenFixture.screen("K58 k02")
    let rule = String(repeating: "─", count: 58)
    let head = Array(shape.rows[8..<12])
    let box = [rule, "❯", rule, "  probe-status", "  ⏵⏵ accept edits on (shift+tab to cycle)", ""]
    let mates = (3...16).map { String(format: "  ◯ mate-%02d  lane %02d                1s · ↓ 1.0k tokens", $0, $0) }
    let cut = PaneScreen(
      rows: head + box + mates, cursorRow: 5, cursorColumn: 2, isCursorVisible: false, isAlternateScreen: true)
    XCTAssertEqual(cut.rows.count, 24)
    XCTAssertEqual(ClaudeViewReader.read(cut), .unclear)
    let machine = AgentInputStateMachine.claudeAtPrompt()
    let held = machine.injectionVerdict(
      for: .message, now: Clock.at(30), context: openContext(claudeView: ClaudeViewReader.read(cut)))
    XCTAssertEqual(held.holds, [.claudeScreenUnclear])
    XCTAssertEqual(held.reason, "Corc can't tell which Claude conversation shows.")

    let fits = PaneScreen(
      rows: Array(shape.rows[0..<21]) + ["  ⏺ main", "  ◯ mate-03  lane 03", "  ◯ mate-04  lane 04"],
      cursorRow: shape.cursorRow, cursorColumn: shape.cursorColumn, isCursorVisible: false, isAlternateScreen: true)
    XCTAssertEqual(ClaudeViewReader.read(fits), .main, "the list fits again: its main row shows")
  }

  /// ⟲ review-cl5d MUST-1: off Claude's full-screen view (screen reader mode keeps the classic view, CT-165; a version
  /// that ignores the pin) the rows may be scrollback. With an agent alive a teammate's view can't be told from the main
  /// one: `notFullScreen`, its own words. With no agent none can show: no list, no new hold — CommandOS types as it
  /// always did. A pane with no view is the main conversation either way.
  func testOffTheFullScreenViewHoldsOnlyWhileAnAgentLives() throws {
    let classic = try V1oScreenFixture.screen("A120 a05").with(alternateScreen: false)
    XCTAssertEqual(ClaudeViewReader.read(classic, hasAgents: true, isProvenLayout: true), .notFullScreen)
    XCTAssertEqual(ClaudeViewReader.read(classic, hasAgents: false, isProvenLayout: true), .noList)
    XCTAssertEqual(ClaudeViewReader.read(classic, hasAgents: false, isProvenLayout: false), .noList)
    XCTAssertEqual(ClaudeViewReader.read(nil, hasAgents: true, isProvenLayout: false), .main)
    XCTAssertEqual(
      InjectionHold.claudeNotFullScreen.text,
      "Claude isn't showing its full-screen view, so Corc can't see where typed text would go.")
    for kind in WriteKind.withNoLimitStanding {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeBody, .beforeEnter] {
        XCTAssertEqual(holds(.notFullScreen, kind, checkpoint), [.claudeNotFullScreen], "\(kind) \(checkpoint)")
      }
    }
  }

  /// ⟲ review-cl5d LOW-3, lane-anyver A1: the team footer's layout is proven on 2.1.302, 2.1.303, 2.1.308 and 2.1.310 only
  /// (`SignalSupport.provenLayoutVersions`). On any other version — every one is written to — a session with an agent
  /// reads no list as unclear (fail closed), and main only on the whole proven shape, `⏺ main` with a teammate row
  /// under it (`AnyClaudeVersionTests`); a teammate's view stays positive. With no agent the screen reads as it shows.
  func testAnUnprovenLayoutWithAnAgentIsUnclear() throws {
    let main = try V1oScreenFixture.screen("A120 a05")
    let teammate = try V1oScreenFixture.screen("C120 k04-yy")
    let gone = try V1oScreenFixture.screen("G120 g11-ctrlc")
    XCTAssertEqual(ClaudeViewReader.read(main, hasAgents: true, isProvenLayout: false), .main)
    XCTAssertEqual(ClaudeViewReader.read(gone, hasAgents: true, isProvenLayout: false), .unclear)
    XCTAssertEqual(ClaudeViewReader.read(teammate, hasAgents: true, isProvenLayout: false), .teammate(name: "v1o-mate"))
    XCTAssertEqual(ClaudeViewReader.read(main, hasAgents: false, isProvenLayout: false), .main)
    XCTAssertEqual(ClaudeViewReader.read(gone, hasAgents: false, isProvenLayout: false), .noList)
    XCTAssertEqual(SignalSupport.provenLayoutVersions, ["2.1.302", "2.1.303", "2.1.308", "2.1.310"])
    XCTAssertTrue(SignalSupport.isProvenLayout("2.1.302 (Claude Code)"))
    for version in ["2.1.296", "2.1.307", "2.1.309", nil] as [String?] {
      XCTAssertFalse(SignalSupport.isProvenLayout(version))
    }
  }

  // MARK: The verdict

  private let idle = AgentInputStateMachine.claudeAtPrompt()

  private func holds(
    _ reading: ClaudeViewReading?, _ kind: WriteKind, _ checkpoint: VerdictCheckpoint, machine: AgentInputStateMachine? = nil,
    claudeBox: ClaudeBoxLook? = nil
  ) -> [InjectionHold] {
    (machine ?? idle).injectionVerdict(
      for: kind, checkpoint: checkpoint, now: Clock.at(30), context: openContext(claudeBox: claudeBox, claudeView: reading)).holds
  }

  /// ⟲ A teammate's view holds every write kind — a message, Deliver Now, the rotation's handoff request, Continue —
  /// before each of its writes.
  func testATeammatesViewHoldsEveryWriteAtEveryCheck() {
    for kind in WriteKind.withNoLimitStanding {
      for checkpoint in [VerdictCheckpoint.beforePaste, .beforeBody, .beforeEnter] {
        XCTAssertEqual(holds(.teammate(name: "v1o-mate"), kind, checkpoint), [.claudeTeammateViewShown], "\(kind) \(checkpoint)")
      }
    }
  }

  /// ⟲ review-cl5d M1: a screen CommandOS can't read holds every kind before the first byte, never after it — after
  /// it CommandOS's own hint replaces the mode line, and a hold there would open the breaker.
  func testAnUnclearScreenHoldsBeforeTheFirstByteOnly() {
    for kind in WriteKind.withNoLimitStanding {
      XCTAssertEqual(holds(.unclear, kind, .beforePaste), [.claudeScreenUnclear], "\(kind)")
      XCTAssertEqual(holds(.unclear, kind, .beforeBody), [], "\(kind)")
      XCTAssertEqual(holds(.unclear, kind, .beforeEnter), [], "\(kind)")
    }
  }

  /// ⟲ The main conversation, no list, and no reading hold nothing; a Codex pane's Claude reading is never read.
  func testMainNoListAndNoReadingHoldNothing() {
    for reading in [ClaudeViewReading.main, .noList, nil] {
      for kind in WriteKind.withNoLimitStanding {
        XCTAssertEqual(holds(reading, kind, .beforePaste), [], "\(String(describing: reading)) \(kind)")
      }
    }
    let codex = AgentInputStateMachine(subscription: .codexPersonal, generation: 1).applying([
      signal(.promptRecorded(markers: []), at: 1), signal(.turnStarted(turnID: "t1"), at: 1),
      signal(.turnEnded(TurnEnd(turnID: "t1", replyHead: "ok")), at: 5),
    ])
    XCTAssertEqual(holds(.teammate(name: "x"), .message, .beforePaste, machine: codex), [])
    XCTAssertEqual(holds(.unclear, .message, .beforePaste, machine: codex), [])
  }

  /// ⟲ review-cl5d M1, R12: an empty input box never answers a teammate's view or an unclear screen — a teammate's
  /// view shows the same empty box. A fresh session's first-turn hold is answered by the look; the view's is not.
  func testTheEmptyBoxAnswersNoViewHold() {
    let fresh = AgentInputStateMachine(subscription: testAccount, generation: 1).applying(signal(.sessionStarted(.startup), at: 0))
    let look = ClaudeBoxLook(box: .empty, at: Clock.at(20))
    for kind in [WriteKind.message, .handoffRequest] {
      XCTAssertEqual(holds(.main, kind, .beforePaste, machine: fresh, claudeBox: look), [], "\(kind): the look answers the first turn")
      XCTAssertEqual(holds(.teammate(name: "v1o-mate"), kind, .beforePaste, machine: fresh, claudeBox: look), [.claudeTeammateViewShown], "\(kind)")
      XCTAssertEqual(holds(.unclear, kind, .beforePaste, machine: fresh, claudeBox: look), [.claudeScreenUnclear], "\(kind)")
    }
  }

  /// ⟲ The look a write's first byte stood on replaces the box's look in every later check; the screen's reading of
  /// which conversation shows stays with each check's own drain.
  func testALaterChecksLookKeepsItsOwnViewReading() {
    let context = openContext(claudeView: .teammate(name: "v1o-mate"))
    XCTAssertEqual(context.seeing(ClaudeBoxLook(box: .empty, at: Clock.at(1))).claudeView, .teammate(name: "v1o-mate"))
  }

  // MARK: Follow-ups (review-cl5d, cl5b)

  /// ⟲ review-cl5d LOW-a: a background sub-agent has a conversation of its own that the pane can show, as a teammate
  /// does — so a session whose only agent is a sub-agent, off the full-screen view, holds. Other background tasks and
  /// scheduled tasks have none.
  func testASubAgentAloneOffTheFullScreenViewHolds() throws {
    XCTAssertTrue(SessionDependents(subAgents: 1).hasAgentConversations)
    XCTAssertTrue(SessionDependents(teammates: 1).hasAgentConversations)
    XCTAssertFalse(SessionDependents(backgroundTasks: 2, scheduledTasks: 1).hasAgentConversations)
    let seen = AgentInputStateMachine.claudeAtPrompt()
      .applying(signal(.subAgent(SubAgentSignal(agentID: "aFAKE0000000000001", event: .toolStarted(name: "Bash"))), at: 8))
    XCTAssertEqual(seen.dependents, SessionDependents(subAgents: 1))
    let classic = try V1oScreenFixture.screen("A120 a05").with(alternateScreen: false)
    let reading = ClaudeViewReader.read(classic, hasAgents: seen.dependents.hasAgentConversations, isProvenLayout: true)
    XCTAssertEqual(reading, .notFullScreen)
    XCTAssertEqual(holds(reading, .message, .beforePaste), [.claudeNotFullScreen])
  }

  /// ⟲ review-cl5d LOW-b: a half-drawn frame is read first, whatever screen it is on — a frame that switches Claude
  /// onto or off its full-screen view is half drawn too, and its rows say nothing yet.
  func testAMidFrameScreenIsUnclearOnEitherScreen() throws {
    let main = try V1oScreenFixture.screen("A120 a05")
    for isAlternate in [true, false] {
      let midFrame = PaneScreen(
        rows: main.rows, cursorRow: main.cursorRow, cursorColumn: main.cursorColumn, isCursorVisible: false,
        isAlternateScreen: isAlternate, isRedrawing: true)
      for hasAgents in [true, false] {
        XCTAssertEqual(
          ClaudeViewReader.read(midFrame, hasAgents: hasAgents, isProvenLayout: true), .unclear,
          "alternate \(isAlternate), agents \(hasAgents)")
      }
    }
  }
}
