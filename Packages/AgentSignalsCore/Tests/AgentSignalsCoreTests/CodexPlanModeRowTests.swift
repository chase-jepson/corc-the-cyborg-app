import Foundation
import XCTest
@testable import AgentSignalsCore

/// CX8h, item 5, on real 0.166.0 frames (`codex/cx8h-plan-mode-screens.txt`). F6: at 100 columns a Plan session's row reads `… · Run sleep c… Plan mode`. It is cut, but doesn't end in `…`, so an idle box read "too narrow", every write held, and rotation never started.
/// F5: Plan mode by Shift-Tab writes no record until the next turn, so a built handoff couldn't tell, and Continue started work in default mode. The row's own note says it.
final class CodexPlanModeRowTests: XCTestCase {
  static let path = "codex/cx8h-plan-mode-screens.txt"
  private static let title = "Run sleep command"
  private static let nonce = "1a2b3c4d5e6f7a8b"
  private static let rowsWithAnItem = [58, 65, 80, 87, 95, 100, 105, 110, 120, 130]

  private func frame(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: Self.path, file: file, line: line)
  }

  private func read(_ screen: PaneScreen, had: Bool = false, everyV2: Bool = false, name: String? = title, text: String? = nil) -> CodexScreenReading {
    CodexScreenReader.read(
      screen, hasHadSubAgent: had, threadName: name, ownWriteStart: text == nil ? nil : "CommandOS", ownWriteText: text, isEverySubAgentV2: everyV2)
  }

  private func framesNamed(_ prefix: String) throws -> [(String, PaneScreen)] {
    try CodexScreenFixture.screens(in: Self.path)
      .filter { $0.key.hasPrefix(prefix + "-") && $0.key.dropFirst(prefix.count + 1).first?.isNumber == true }
      .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
  }

  // MARK: F6: the row

  /// ⟲ Mutant: the note left on. Plan mode's idle box reads as main at every width with an item in view, its row cut or whole.
  func testPlanModesIdleBoxReadsAsMain() throws {
    for width in Self.rowsWithAnItem {
      XCTAssertEqual(read(try frame("plan-\(width)x30")), .mainConversation, "\(width)")
    }
    XCTAssertTrue(try frame("plan-100x30").rows[28].hasSuffix("Run sleep com… Plan mode"), "the reported row")
    XCTAssertTrue(try frame("plan-120x30").rows[28].hasSuffix("Plan mode (⇧tab to cycle)"), "with room, its key hint")
  }

  /// ⟲ The same strict rule on what's left. At 40 columns the row shows no item at all, so it holds, in its own words. A row cut in the name holds with no name to compare.
  func testTheStrictRuleStandsOnWhatsLeft() throws {
    XCTAssertTrue(try frame("plan-40x30").rows[28].hasSuffix("· … Plan mode"))
    XCTAssertEqual(read(try frame("plan-40x30")), .cannotTell(.statusLineCut))
    XCTAssertEqual(read(try frame("plan-100x30"), name: nil), .cannotTell(.statusLineCut))
    XCTAssertEqual(read(try frame("plan-58x30"), name: nil), .mainConversation, "cut in the folder: no name at stake")
  }

  /// ⟲ Mutant: the note matched loosely. Exactly `… Plan mode`: any other end holds, and so does a cut that can't be this thread's own.
  func testOnlyTheExactNoteComesOff() throws {
    let base = try frame("plan-100x30")
    let start = "  GPT-6-Luna medium Fast · /private/tmp/corc-cx-wrap2/work/p-1793879951"
    let held = [
      "\(start) · Run sleep com… Plan mod", "\(start) · Run sleep com… Plan modes", "\(start) · Run sleep com… plan mode", "\(start) · Run sleep com…  Plan mode",
      "\(start) · Run sleep com… Plan mode x", "\(start) · Run sleep com Plan mode", "\(start) · Ag… Plan mode", "\(start) · Other na… Plan mode", "\(start) · Run sleep command · Pei… Plan mode",
    ]
    for row in held {
      XCTAssertNotEqual(read(base.replacing([28: row])), .mainConversation, row)
    }
  }

  /// ⟲ Corc's own request in Plan mode's box: it stands on the box's proof, and the same rows with nothing of Corc's hold.
  func testTheRequestInPlanModesBox() throws {
    let text = LegacyWords.request(nonce: Self.nonce)
    for height in [15, 19] {
      for width in [58, 87, 100] {
        let typed = try frame("plan-typed-\(width)x\(height)")
        XCTAssertEqual(read(typed, text: text), .mainConversation, "\(width)x\(height)")
        XCTAssertEqual(read(typed), .cannotTell(.statusLineCut), "\(width)x\(height), nothing of Corc's")
      }
      XCTAssertEqual(read(try frame("plan-typed-40x\(height)"), text: text), .cannotTell(.statusLineCut), "no item in view")
    }
  }

  /// ⟲ Mutant: no `/side` guard. A `/side` conversation opened in Plan mode never reads as main, with this write's text or not, a name or not, and its row has no note.
  func testASideConversationInPlanModeIsNeverMain() throws {
    let text = LegacyWords.request(nonce: Self.nonce)
    let shown = try framesNamed("plan-side") + framesNamed("plan-side-typed")
    XCTAssertEqual(shown.count, 14)
    for (name, screen) in shown {
      XCTAssertFalse(screen.rows[screen.rows.count - 2].contains("Plan mode"), name)
      for title in [Self.title, nil] {
        XCTAssertNotEqual(read(screen, name: title, text: text), .mainConversation, name)
        XCTAssertNotEqual(read(screen, name: title), .mainConversation, name)
      }
    }
  }

  /// ⟲ A V2 sub-agent's view, in a session in Plan mode, is never main, whatever the records say.
  func testASubAgentInPlanModeIsNeverMain() throws {
    let shown = try framesNamed("plan-sub-v2")
    XCTAssertEqual(shown.count, 4)
    for (name, screen) in shown {
      for had in [false, true] {
        guard case .subAgent = read(screen, had: had, everyV2: had, text: "CommandOS x") else { return XCTFail("\(name) had \(had)") }
      }
    }
  }

  /// ⟲ Main in Plan mode after a sub-agent keeps the rule it had. A whole row's label reads main. A cut row reads main only when every sub-agent was V2, and never in a session that had a V1.
  func testMainAfterASubAgentInPlanMode() throws {
    let whole = try frame("plan-main-labeled-120x30")
    XCTAssertTrue(whole.rows[28].hasSuffix("· Main [default] Plan mode"))
    XCTAssertEqual(read(whole, had: true), .mainConversation)
    for width in [65, 100] {
      let cut = try frame("plan-main-labeled-\(width)x30")
      XCTAssertEqual(read(cut, had: true, everyV2: true), .mainConversation, "\(width)")
      XCTAssertEqual(read(cut, had: true), .cannotTell(.statusLineCut), "\(width), a V1 sub-agent's box reads like main's")
    }
  }

  // MARK: F5: what the note says

  private func shows(_ screen: PaneScreen?, name: String? = title) -> Bool {
    CodexScreenReader.showsPlanMode(screen, threadName: name)
  }

  /// ⟲ Mutant: the note never read. The note reads as Plan at every width, 40 columns too, with text in the box, and after a sub-agent.
  func testTheNoteSaysPlanMode() throws {
    let names = (Self.rowsWithAnItem + [40]).map { "plan-\($0)x30" } + ["plan-typed-58x15", "plan-typed-40x19", "plan-main-labeled-120x30", "plan-main-labeled-65x30"]
    for name in names { XCTAssertTrue(shows(try frame(name)), name) }
  }

  /// ⟲ No note, no word: default mode before and after, `/side`, and a sub-agent. A positive read only: no screen, a hidden cursor, the main screen and a frame half drawn all say no.
  func testNoNoteOrNoReadSaysNothing() throws {
    let names = ["default-58x30", "default-100x30", "plan-off-58x30", "plan-off-100x30", "plan-side-65x30", "plan-side-120x30", "plan-side-typed-87x15", "plan-sub-v2-65x30", "plan-sub-v2-120x30"]
    for name in names { XCTAssertFalse(shows(try frame(name)), name) }
    let plan = try frame("plan-100x30")
    XCTAssertFalse(shows(nil))
    XCTAssertFalse(shows(plan.with(cursorVisible: false)))
    XCTAssertFalse(shows(plan.with(alternateScreen: false)))
    let drawing = PaneScreen(rows: plan.rows, cursorRow: plan.cursorRow, cursorColumn: plan.cursorColumn, isCursorVisible: true, isAlternateScreen: true, isRedrawing: true)
    XCTAssertFalse(shows(drawing))
  }

  /// ⟲ Mutant: the look across a size change read. Its rows have moved, so they say nothing.
  func testALookAcrossASizeChangeSaysNothing() throws {
    let plan = try frame("plan-100x30")
    let facts = ViewFacts(
      columns: 100, rows: 30, ptyColumns: 100, ptyRows: 30, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
      focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false), secondsSinceSizeChange: 0.2)
    let across = PaneScreen(rows: plan.rows, cursorRow: plan.cursorRow, cursorColumn: plan.cursorColumn, isCursorVisible: true, isAlternateScreen: true, view: facts)
    XCTAssertFalse(shows(across))
  }

  /// A view of `columns`, its last size change long ago.
  private func wide(_ screen: PaneScreen, columns: Int) -> PaneScreen {
    let facts = ViewFacts(
      columns: columns, rows: screen.rows.count, ptyColumns: columns, ptyRows: screen.rows.count, topVisibleRow: 0, bufferBase: 0, feed: ViewFeed().snapshot(at: 0),
      focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false))
    return PaneScreen(rows: screen.rows, cursorRow: screen.cursorRow, cursorColumn: screen.cursorColumn, isCursorVisible: true, isAlternateScreen: true, view: facts)
  }

  /// ⟲ Mutant: the folder not asked (CX8j). A folder named so, in a session with no thread name yet, isn't in Plan mode: a row that said so would hold Continue for the whole run, with false words.
  func testAFolderNamedSoIsntInPlanMode() throws {
    let base = try frame("default-100x30")
    let row = base.rows.count - 2
    for folder in ["/private/tmp/My Plan mode", "~/work/My Plan mode", "…/My Plan mode"] {
      let named = base.replacing([row: "  GPT-6-Luna low · \(folder)"])
      XCTAssertFalse(shows(named, name: nil), folder)
      XCTAssertFalse(shows(wide(named, columns: 100), name: nil), "\(folder): its row ends well before the edge")
    }
  }

  /// ⟲ The same on Codex's own draw (`codex/cx8j-plan-folder-screens.txt`): a real folder named `My Plan mode`, in a session with no name yet. Default mode reads no Plan, whatever the width. The cost, pinned: at the one width where the folder's end lands on the note's own place, 78 columns of 40 to 120 here, it reads as Plan. That holds Continue and says so: the safe direction. In Plan mode the note reads at every width, also one column after the folder.
  func testARealFolderNamedSo() throws {
    let path = "codex/cx8j-plan-folder-screens.txt"
    let frames = try CodexScreenFixture.screens(in: path)
    for (name, columns) in [("default-58x24", 58), ("default-70x24", 70), ("default-76x24", 76), ("default-82x24", 82), ("default-100x24", 100)] {
      let screen = try XCTUnwrap(frames[name], name)
      XCTAssertFalse(shows(wide(screen, columns: columns), name: nil), name)
      XCTAssertFalse(shows(screen, name: nil), "\(name), no view")
    }
    let atThePlace = try XCTUnwrap(frames["default-78x24"])
    XCTAssertTrue(atThePlace.rows[atThePlace.rows.count - 2].hasSuffix("/My Plan mode"))
    XCTAssertTrue(shows(wide(atThePlace, columns: 78), name: nil), "the one width: fails closed")
    XCTAssertFalse(shows(atThePlace, name: nil), "no width to compare")
    for (name, columns) in [("plan-49x24", 49), ("plan-72x24", 72), ("plan-95x24", 95), ("plan-96x24", 96), ("plan-97x24", 97), ("plan-103x24", 103), ("plan-115x24", 115)] {
      XCTAssertTrue(shows(wide(try XCTUnwrap(frames[name], name), columns: columns), name: nil), name)
    }
    let oneColumn = try XCTUnwrap(frames["plan-96x24"])
    XCTAssertTrue(oneColumn.rows[oneColumn.rows.count - 2].hasSuffix("/My Plan mode Plan mode"), "the note one column after the folder")
  }

  /// ⟲ Mutant: every folder row refused. A note after a folder is still a note: with a gap, with its key hint, or cut. One column after a whole folder, the note stands at the row's right end, which a folder's name doesn't.
  func testANoteAfterAFolderIsStillANote() throws {
    let base = try frame("default-100x30")
    let row = base.rows.count - 2
    let start = "  GPT-6-Luna low · /private/tmp/work"
    for shown in ["\(start)   Plan mode", "\(start)  Plan mode (⇧tab to cycle)", "  GPT-6-Luna low · /private/tmp/wo… Plan mode", "  GPT-6-Luna low · …/My Plan mode   Plan mode"] {
      XCTAssertTrue(shows(base.replacing([row: shown]), name: nil), shown)
    }
    let tight = "\(start) Plan mode"
    XCTAssertTrue(shows(wide(base.replacing([row: tight]), columns: tight.count + 2), name: nil), "at the edge")
    XCTAssertFalse(shows(wide(base.replacing([row: tight]), columns: tight.count + 3), name: nil), "a column short of it")
    XCTAssertFalse(shows(base.replacing([row: tight]), name: nil), "no width to compare: no positive read")
  }

  /// ⟲ The real rows of a Plan session all pass the same rule, on the width they were drawn at. The note's place, pinned: a real row ends two columns from the edge.
  func testEveryRealNoteEndsAtTheRowsRightEnd() throws {
    let all = try CodexScreenFixture.screens(in: Self.path)
    let widths = try XCTUnwrap(try? NSRegularExpression(pattern: #"-(\d+)x\d+$"#))
    var count = 0
    for (name, screen) in all where name.hasPrefix("plan-") && !name.hasPrefix("plan-off") && !name.hasPrefix("plan-side") && !name.hasPrefix("plan-sub") {
      let range = NSRange(name.startIndex..., in: name)
      let match = try XCTUnwrap(widths.firstMatch(in: name, range: range), name)
      let columns = try XCTUnwrap(Int(name[try XCTUnwrap(Range(match.range(at: 1), in: name))]), name)
      XCTAssertEqual(screen.rows[screen.rows.count - 2].count, columns - 2, name)
      XCTAssertTrue(shows(wide(screen, columns: columns)), name)
      count += 1
    }
    XCTAssertGreaterThanOrEqual(count, 20)
  }

  /// ⟲ Mutant: the thread's own name not asked. A thread named so isn't in Plan mode. With a note after its name, it is.
  func testAThreadNamedSoIsntInPlanMode() throws {
    let base = try frame("default-100x30")
    let start = "  GPT-6-Luna low Fast · /private/tmp/corc-cx-wrap2/work/p-1793879951"
    let named = base.replacing([base.rows.count - 2: "\(start) · Fix the Plan mode"])
    XCTAssertFalse(shows(named, name: "Fix the Plan mode"))
    let noted = base.replacing([base.rows.count - 2: "\(start) · Fix the Plan mode   Plan mode"])
    XCTAssertTrue(shows(noted, name: "Fix the Plan mode"))
  }
}
