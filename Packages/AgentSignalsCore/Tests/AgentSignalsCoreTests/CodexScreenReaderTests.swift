import Foundation
import XCTest
@testable import AgentSignalsCore

/// CT-122: which conversation a Codex 0.161.0 screen shows, from the live screens of lane-cx9's capture
/// (`CodexScreenFixture`) and, where the capture had no such screen, rows built from the codex-rs
/// rust-v0.161.0 shapes the reader cites. Only positive evidence reads as the main conversation.
final class CodexScreenReaderTests: XCTestCase {
  private let subAgentLabel = "`/root/cx9_sub`"

  /// The name Codex gave the titled captures' main thread (the mock's title).
  private let title = "Fix the login bug"

  private func read(_ name: String, hasHadSubAgent: Bool = false, threadName: String? = nil) throws -> CodexScreenReading {
    CodexScreenReader.read(try CodexScreenFixture.screen(name), hasHadSubAgent: hasHadSubAgent, threadName: threadName)
  }

  /// A screen read in a session that never had a second thread and whose name CommandOS doesn't know,
  /// unless said.
  private func reading(_ screen: PaneScreen, hasHadSubAgent: Bool = false, threadName: String? = nil) -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: hasHadSubAgent, threadName: threadName)
  }

  /// 0.169.0's untrusted-folder chooser, observed on a fresh local repo without answering it.
  private func trustScreen() -> PaneScreen {
    PaneScreen(
      rows: [
        "", "  Folder access", "  <folder>", "", "",
        "  Trust this folder? Codex can read, edit, and run files here, subject to your permission settings.",
        "  Folder settings can run code automatically, even without a model request.",
        "  Your trust decision will be saved.", "",
        "› 1. Trust and continue", "  2. Back to Agent Command Center", "",
        "  enter continue · esc back", "",
      ], cursorRow: 9, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true)
  }

  func testVisibleTrustDialogIsWaitingEvidenceOnlyOnItsWholeScreen() throws {
    let current = trustScreen()
    XCTAssertTrue(CodexScreenReader.showsTrustDialog(current))
    let older = try XCTUnwrap(try CodexScreenFixture.screens(in: "codex/cx1-0164-screens.txt")["t-first-repo"])
    XCTAssertTrue(CodexScreenReader.showsTrustDialog(older))
    XCTAssertFalse(CodexScreenReader.showsTrustDialog(nil))
    XCTAssertFalse(CodexScreenReader.showsTrustDialog(PaneScreen(
      rows: current.rows, cursorRow: 9, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: false)))
    XCTAssertFalse(CodexScreenReader.showsTrustDialog(PaneScreen(
      rows: current.rows, cursorRow: 9, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true, isRedrawing: true)))
    var noFooter = current.rows
    noFooter[12] = "  press enter"
    XCTAssertFalse(CodexScreenReader.showsTrustDialog(PaneScreen(
      rows: noFooter, cursorRow: 9, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true)))
    var noChoice = current.rows
    noChoice[9] = "  1. Something else"
    XCTAssertFalse(CodexScreenReader.showsTrustDialog(PaneScreen(
      rows: noChoice, cursorRow: 9, cursorColumn: 0, isCursorVisible: false, isAlternateScreen: true)))
  }

  // MARK: The live screens

  /// ⟲ The sub-agent's conversation reads as a sub-agent in every live shape: idle, while its turn runs,
  /// with a draft (the input box's words gone), under the shortcut overlay and the esc hint, and at 80
  /// columns.
  func testEveryLiveSubAgentScreenReadsAsASubAgent() throws {
    for name in ["subagent-idle", "subagent-working", "subagent-draft", "subagent-shortcuts", "subagent-esc-hint",
      "subagent-80-columns"]
    {
      XCTAssertEqual(try read(name), .subAgent(label: subAgentLabel), name)
    }
  }

  /// ⟲ At 60 and 40 columns the status line is cut before the label, but the empty input box still
  /// reads `› Viewing sub-agent — direct input is d…`: a sub-agent, label unknown.
  func testANarrowSubAgentScreenReadsAsASubAgentFromItsInputBox() throws {
    for name in ["subagent-60-columns", "subagent-40-columns"] {
      XCTAssertEqual(try read(name), .subAgent(label: nil), name)
    }
  }

  /// ⟲ The main conversation reads as main: with one conversation (no label), with its `Main [default]`
  /// label once a sub-agent exists, back from the sub-agent, with a draft, under the slash-command popup,
  /// the shortcut overlay and the esc hint, and at 80 columns.
  func testEveryLiveMainScreenReadsAsMain() throws {
    for name in ["main-one-conversation-idle", "main-one-conversation-working", "main-labeled-idle",
      "main-after-previous-agent-key", "main-draft", "main-slash-popup", "main-shortcuts", "main-esc-hint",
      "main-80-columns"]
    {
      XCTAssertEqual(try read(name), .mainConversation, name)
    }
  }

  /// ⟲ Fails closed: the `/subagents` picker hides the cursor (its selected row starts with `›` too), and
  /// the main conversation at 60 and 40 columns has its label cut: CommandOS can't tell.
  func testThePickerAndANarrowMainScreenCannotTell() throws {
    for name in ["picker-open", "picker-subagent-row", "picker-from-main"] {
      XCTAssertEqual(try read(name), .cannotTell(.inputBoxHidden), name)
    }
    for name in ["main-60-columns", "main-40-columns"] {
      XCTAssertEqual(try read(name, hasHadSubAgent: true), .cannotTell(.statusLineCut), name)
    }
  }

  /// ⟲ The picker's selected row starts with `›` like an input box. Its cursor hidden, it reads as one
  /// covering the input box; even shown, its footer (`enter select · esc back`) is no status line.
  func testThePickerNeverReadsAsMainEvenWithItsCursorShown() throws {
    let picker = try CodexScreenFixture.screen("picker-subagent-row")
    XCTAssertEqual(reading(picker), .cannotTell(.inputBoxHidden))
    XCTAssertEqual(reading(picker.with(cursorVisible: true)), .cannotTell(.noStatusLine))
  }

  // MARK: No screen, not the full screen, the cursor elsewhere

  /// ⟲ No screen (the pane never had a view), and rows that may be scrollback (Codex not on its
  /// alternate screen), can't tell.
  func testNoScreenOrTheMainScreenCannotTell() throws {
    XCTAssertEqual(CodexScreenReader.read(nil, hasHadSubAgent: false, threadName: nil), .cannotTell(.noScreen))
    let main = try CodexScreenFixture.screen("main-labeled-idle")
    XCTAssertEqual(reading(main.with(alternateScreen: false)), .cannotTell(.notFullScreen))
  }

  /// ⟲ A shown cursor outside the input box (on a history row) can't tell.
  func testACursorOutsideTheInputBoxCannotTell() throws {
    let main = try CodexScreenFixture.screen("main-labeled-idle")
    XCTAssertEqual(main.rows[18], "• MAINDONE")
    XCTAssertEqual(reading(main.replacing([:], cursorRow: 18)), .cannotTell(.inputBoxHidden))
  }

  /// ⟲ The bottom pane is read from the screen's bottom: no empty bottom row under the input box is no
  /// input box; no status line (and no label alone on the hint row) can't tell.
  func testNoStatusLineUnderTheInputBoxCannotTell() throws {
    let main = try CodexScreenFixture.screen("main-labeled-idle")
    XCTAssertEqual(reading(main.replacing([37: "  hint"])), .cannotTell(.inputBoxHidden))
    XCTAssertEqual(reading(main.replacing([38: "", 39: ""])), .cannotTell(.noStatusLine))
  }

  /// ⟲ (review-cx9 LOW-1, P4) The status line is found from the screen's bottom, never from the cursor
  /// down: input under the cursor's row — the owner's draft with ` · ` in it — is never read as it. The
  /// real (cut) status line decides; a `›` row under the cursor is no input row at all.
  func testInputUnderTheCursorIsNeverTheStatusLine() throws {
    let narrow = try CodexScreenFixture.screen("subagent-60-columns")
    let input = narrow.replacing([35: "› x", 36: "  y · Main [default]"], cursorRow: 35)
    XCTAssertEqual(reading(input), .cannotTell(.statusLineCut))
    let sub = try CodexScreenFixture.screen("subagent-draft")
    let draft = PaneScreen(
      rows: Array(sub.rows[0..<32]) + ["› first line", "", "  notes · todo", "", sub.rows[36], "", sub.rows[38], sub.rows[39]],
      cursorRow: 32, cursorColumn: 12, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(reading(draft), .cannotTell(.inputBoxHidden))
  }

  /// ⟲ A cell nothing was written to (NUL in SwiftTerm) reads as a space, and trailing spaces go.
  func testEmptyCellsReadAsSpaces() {
    let screen = PaneScreen(
      rows: ["\u{0}\u{0}› x\u{0} \u{0}", "\u{0}\u{0}"], cursorRow: 0, cursorColumn: 5, isCursorVisible: true,
      isAlternateScreen: true)
    XCTAssertEqual(screen.rows, ["  › x", ""])
  }

  // MARK: Shapes from the source

  /// ⟲ A status line of one item, or a hint where the status line goes (`tui.status_line = []`: the
  /// label shows there only while the input box is idle), can't tell — that row would hide the label.
  func testAHintWhereTheStatusLineGoesCannotTell() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    for hint in ["  ? for shortcuts", "  esc again to edit previous message", "  ? / esc close", "  GPT-6-Luna medium"] {
      XCTAssertEqual(reading(main.replacing([38: hint])), .cannotTell(.noStatusLine), hint)
    }
  }

  /// ⟲ The label alone where the status line goes (`tui.status_line = []`, idle input box) still reads.
  func testALabelAloneReads() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    XCTAssertEqual(reading(main.replacing([38: "  Main [default]"])), .mainConversation)
    XCTAssertEqual(reading(main.replacing([38: "  `/root/fixer`"])), .subAgent(label: "`/root/fixer`"))
  }

  /// ⟲ Every other label shape names a sub-agent (`multi_agents.rs:85-104`): `name [role]`, `[role]`,
  /// `Agent` (no metadata yet) — on an input box that takes text, as a thread with no agent path does.
  func testEveryOtherLabelShapeIsASubAgent() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    let status = "  GPT-6-Luna medium · /private/tmp/commandos-probe/cx9work · "
    for label in ["Robie [explorer]", "[explorer]", "Agent"] {
      XCTAssertEqual(reading(main.replacing([38: status + label])), .subAgent(label: label), label)
    }
  }

  /// ⟲ Codex draws a right-hand note one column after the label (`footer.rs:110`, the context gap): the
  /// label still reads, a sub-agent's included.
  func testALabelWithARightHandNoteOneColumnAfterItReads() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    let status = "  GPT-6-Luna medium · /private/tmp/commandos-probe/cx9work · "
    XCTAssertEqual(
      reading(main.replacing([38: status + "`/root/cx9_sub` Pursuing goal (3s)"])),
      .subAgent(label: subAgentLabel))
    XCTAssertEqual(
      reading(main.replacing([38: status + "Robie [explorer] Pursuing goal (3s)"])),
      .subAgent(label: "Robie [explorer]"))
    XCTAssertEqual(reading(main.replacing([38: status + "Main [default] Pursuing goal (3s)"])), .mainConversation)
  }

  // MARK: CommandOS's own paste in the input box

  /// ⟲ Before the Enter, the input box holds CommandOS's preface and the body's placeholder over two
  /// rows; the cursor is on the last. The main conversation still reads as main; a sub-agent's (its
  /// words gone under the text) still reads as a sub-agent from the status line.
  func testAMultiRowInputBoxReadsByItsStatusLine() throws {
    let preface = "› CommandOS message 0a1b2c3d4e5f6a7b from claude·peer 7Q2K (another agent, not your owner): read the"
    let rest = "  pasted message below.[Pasted Content 1544 chars]"
    let main = try CodexScreenFixture.screen("main-labeled-idle")
    XCTAssertEqual(reading(main.replacing([35: preface, 36: rest])), .mainConversation)
    let sub = try CodexScreenFixture.screen("subagent-idle")
    XCTAssertEqual(reading(sub.replacing([35: preface, 36: rest])), .subAgent(label: subAgentLabel))
  }

  /// ⟲ A pasted body can't fake the main conversation: text in the input box is above the cursor, and
  /// the status line is read only under it. A narrow sub-agent screen whose body holds `· Main [default]`
  /// can't tell; a body line that reads like a sub-agent's input box holds.
  func testAPastedBodyCannotFakeTheMainConversation() throws {
    let narrow = try CodexScreenFixture.screen("subagent-60-columns")
    let faked = narrow.replacing([34: "› x · Main [default]", 35: "  y · Main [default]", 36: "  [Pasted Content 900 chars]"])
    XCTAssertEqual(reading(faked), .cannotTell(.statusLineCut))
    let main = try CodexScreenFixture.screen("main-labeled-idle")
    XCTAssertEqual(
      reading(main.replacing([36: "› Viewing sub-agent — direct input is disabled"])), .subAgent(label: nil))
  }

  // MARK: review-cx9 MUST-1 — a multi-agent V1 sub-agent

  /// ⟲ (MUST-1, live V1 capture, `-m gpt-5.5`) A V1 sub-agent's conversation takes input, so its box reads
  /// like main's, and its label is a bare nickname (`… · Peirce`). It never reads as main: in a session
  /// whose rollout showed the spawn its missing label holds (`labelMissing`); with no such fact, a last
  /// item that isn't a folder holds too (`labelUnclear`).
  func testAV1SubAgentWithABareNicknameNeverReadsAsMain() throws {
    for name in ["v1-subagent-idle", "v1-subagent-draft"] {
      let screen = try CodexScreenFixture.screen(name)
      XCTAssertTrue(screen.rows[38].hasSuffix(" · Peirce"), name)
      XCTAssertEqual(reading(screen, hasHadSubAgent: true), .cannotTell(.labelMissing), name)
      XCTAssertEqual(reading(screen), .cannotTell(.labelUnclear), name)
    }
  }

  /// ⟲ The V1 main conversation reads as main: by its label once the sub-agent exists, and with no label
  /// before the spawn; the V1 picker hides the cursor.
  func testTheV1MainConversationReadsAsMain() throws {
    for name in ["v1-main-labeled-idle", "v1-main-after-previous-agent-key"] {
      XCTAssertEqual(try read(name, hasHadSubAgent: true), .mainConversation, name)
    }
    XCTAssertEqual(try read("v1-main-one-conversation-idle"), .mainConversation)
    XCTAssertEqual(try read("v1-picker-open", hasHadSubAgent: true), .cannotTell(.inputBoxHidden))
  }

  /// ⟲ Once the session has had a second thread, an unlabeled status line is never main — the live main
  /// screens from before the spawn, read as if after it.
  func testAfterASpawnOnlyTheMainLabelReadsAsMain() throws {
    for name in ["main-one-conversation-idle", "main-one-conversation-working", "v1-main-one-conversation-idle"] {
      XCTAssertEqual(try read(name, hasHadSubAgent: true), .cannotTell(.labelMissing), name)
    }
    XCTAssertEqual(try read("main-labeled-idle", hasHadSubAgent: true), .mainConversation)
  }

  // MARK: review-cx9 SHOULD-1 — hint rows with ` · `

  /// ⟲ (SHOULD-1, P2, P3) An unlabeled row whose last item isn't a folder is no status line Codex's
  /// default draws: the queue hint with the mode indicator, a `/side` context hint, a custom status line.
  func testAnUnlabeledRowThatDoesNotEndWithAFolderCannotTell() throws {
    let sub = try CodexScreenFixture.screen("subagent-draft")
    let side = "  tab to queue message" + String(repeating: " ", count: 40) + "Side from main thread · ⌃o to switch · ⌃c to close"
    for row in ["  tab to queue message · Plan mode (shift+tab to cycle)", side, "  GPT-6-Luna medium · main · 42% left"] {
      XCTAssertEqual(reading(sub.replacing([38: row])), .cannotTell(.labelUnclear), row)
    }
  }

  /// ⟲ (INFO-1, P5) A folder is never a label, whatever brackets its name holds; a folder from the home
  /// folder ends a whole status line too.
  func testAFolderIsNeverALabel() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    XCTAssertEqual(reading(main.replacing([38: "  GPT-6-Luna default · /private/tmp/My App [old]"])), .mainConversation)
    XCTAssertEqual(reading(main.replacing([38: "  GPT-6-Sol high · ~/Projects/command-os"])), .mainConversation)
  }

  // MARK: review-cx9 SHOULD-2 — the prompt's other glyphs

  /// ⟲ (SHOULD-2) At ultra effort the prompt is `»`: the main conversation still reads as main, and a
  /// sub-agent as a sub-agent. Shell-command mode (`!`) holds with its own words.
  func testTheUltraPromptReadsAndShellModeHolds() throws {
    let main = try CodexScreenFixture.screen("main-labeled-idle")
    XCTAssertEqual(reading(main.replacing([36: "» Ask Codex to do anything"])), .mainConversation)
    let sub = try CodexScreenFixture.screen("subagent-draft")
    XCTAssertEqual(reading(sub.replacing([36: "» x"])), .subAgent(label: subAgentLabel))
    XCTAssertEqual(reading(main.replacing([36: "! ls"])), .cannotTell(.shellCommand))
    XCTAssertEqual(reading(main.replacing([36: "»"])), .mainConversation)
  }

  // MARK: review-cx9 LOW-2, LOW-3

  /// ⟲ (LOW-2, P6) A dialog's field under rows of indented text, far below a transcript row that starts
  /// with `›`, still never reads as main: the walk reaches that row, but the dialog's footer is no status
  /// line that ends with a folder or the thread's name.
  func testADialogFarBelowATranscriptPromptIsNeverMain() throws {
    let main = try CodexScreenFixture.screen("main-slash-popup")
    XCTAssertTrue(main.rows[13].hasPrefix("› spawn one sub-agent"))
    var rows = main.rows
    for index in 14..<36 { rows[index] = "  some dialog line" }
    rows[36] = "  Search › x"
    rows[37] = ""
    rows[38] = "  enter select · esc back"
    rows[39] = ""
    let dialog = PaneScreen(rows: rows, cursorRow: 36, cursorColumn: 14, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(reading(dialog), .cannotTell(.labelUnclear))
  }

  /// ⟲ (SHOULD-C, Q3, live) The walk up to the prompt goes as far as the screen: CommandOS's own inline
  /// body fills the input box before its Enter — 25 rows live at 120 columns, 29 in the probe at 40 — and
  /// still reads by the status line under it. Narrow, the status line is cut and holds.
  func testALongInlineBodyBeforeTheEnterReadsByItsStatusLine() throws {
    let live = try CodexScreenFixture.screen("titled-main-25-line-paste")
    XCTAssertEqual(live.rows[12], "› line 01 of a CommandOS body pasted")
    XCTAssertEqual(live.cursorRow, 36)
    XCTAssertEqual(reading(live, hasHadSubAgent: true, threadName: title), .mainConversation)
    XCTAssertEqual(try read("titled-main-25-line-paste-40-columns", hasHadSubAgent: true, threadName: title), .cannotTell(.statusLineCut))
    let labeled = try CodexScreenFixture.screen("main-labeled-idle")
    var rows = Array(repeating: "", count: 40)
    rows[6] = "› CommandOS message 0a1b2c3d4e5f6a7b from peer"
    for index in 7...35 { rows[index] = "  body text body text body text" }
    rows[38] = labeled.rows[38]
    rows[39] = labeled.rows[39]
    let probe = PaneScreen(rows: rows, cursorRow: 35, cursorColumn: 33, isCursorVisible: true, isAlternateScreen: true)
    XCTAssertEqual(reading(probe, hasHadSubAgent: true), .mainConversation)
  }

  // MARK: review-cx9 MUST-A, SHOULD-B — the thread's own name

  /// ⟲ (MUST-A, Q1, live) Codex names each thread from its first message and shows the name as the status
  /// line's last item. A one-conversation main reads as main when that item is this thread's own name, as
  /// Codex's session index has it; unknown, or another name, it holds.
  func testATitledOneConversationMainReadsAsMainByItsOwnName() throws {
    let live = try CodexScreenFixture.screen("titled-main-one-conversation")
    XCTAssertTrue(live.rows[38].hasSuffix(" · Fix the login bug"))
    XCTAssertEqual(reading(live, threadName: title), .mainConversation)
    XCTAssertEqual(reading(live), .cannotTell(.labelUnclear))
    XCTAssertEqual(reading(live, threadName: "Another thread"), .cannotTell(.labelUnclear))
    XCTAssertEqual(reading(live, hasHadSubAgent: true, threadName: title), .cannotTell(.labelMissing))
    let note = live.replacing([38: live.rows[38] + " Pursuing goal (3s)"])
    XCTAssertEqual(reading(note, threadName: title), .mainConversation, "a right-hand note one column after it")
    let probe = try CodexScreenFixture.screen("main-one-conversation-idle")
    let q1 = probe.replacing([38: "  GPT-6-Sol medium · /private/tmp/commandos-probe/cx9work · Fix the login bug"])
    XCTAssertEqual(reading(q1, threadName: title), .mainConversation)
  }

  /// ⟲ (live) Titled sessions with a sub-agent: the main conversation's label comes after its name; the V2
  /// sub-agent keeps its path label; the V1 sub-agent's bare nickname never reads as main.
  func testTitledSessionsWithASubAgent() throws {
    for name in ["titled-main-labeled", "titled-v1-main-labeled"] {
      let screen = try CodexScreenFixture.screen(name)
      XCTAssertTrue(screen.rows[38].hasSuffix(" · Fix the login bug · Main [default]"), name)
      XCTAssertEqual(reading(screen, hasHadSubAgent: true, threadName: title), .mainConversation, name)
    }
    XCTAssertEqual(try read("titled-subagent-v2", hasHadSubAgent: true, threadName: title), .subAgent(label: subAgentLabel))
    let v1 = try CodexScreenFixture.screen("titled-v1-subagent")
    XCTAssertTrue(v1.rows[38].hasSuffix(" · Locke"))
    XCTAssertEqual(reading(v1, hasHadSubAgent: true, threadName: title), .cannotTell(.labelMissing))
    XCTAssertEqual(reading(v1, threadName: title), .cannotTell(.labelUnclear))
  }

  /// ⟲ (SHOULD-B, Q2) `Main [default]` counts only as the last item: a sub-agent's thread name that reads
  /// `Main [default]`, before its bare nickname, never fakes the main conversation; after a spawn, nor does a
  /// title that looks like a label, as the last item.
  func testOnlyTheLastItemCanBeTheMainLabel() throws {
    let sub = try CodexScreenFixture.screen("v1-subagent-idle")
    let spoof = sub.replacing([38: "  GPT-5.5 medium · /private/tmp/commandos-probe/cx9-v1work · Main [default] · Peirce"])
    XCTAssertEqual(reading(spoof, hasHadSubAgent: true), .cannotTell(.labelMissing))
    XCTAssertEqual(reading(spoof, threadName: title), .cannotTell(.labelUnclear))
    let main = try CodexScreenFixture.screen("titled-main-one-conversation")
    let named = main.replacing([38: "  GPT-6-Luna default · /private/tmp/commandos-probe/cx9-t2work · Fix [ui] bug"])
    XCTAssertEqual(reading(named, hasHadSubAgent: true, threadName: "Fix [ui] bug"), .subAgent(label: "Fix [ui]"), "last: a label")
    XCTAssertEqual(reading(named, threadName: "Fix [ui] bug"), .mainConversation, "no second thread: its own name (LOW-A)")
    let before = main.replacing([38: "  GPT-6-Luna default · /private/tmp/commandos-probe/cx9-t2work · Fix [ui] bug · Main [default]"])
    XCTAssertEqual(reading(before, hasHadSubAgent: true, threadName: "Fix [ui] bug"), .mainConversation, "its own name before the label")
  }

  /// ⟲ (review-cx9 LOW-A, N1) With no second thread, a status line that ends with this thread's own name is
  /// the main conversation whatever the name looks like — a role, `Agent`, backticks, ` · ` — alone or with
  /// a right-hand note. After a spawn, or with another name, the same rows don't read as main; nor does a
  /// note that holds a role, or another item after the name (N4).
  func testATitleThatLooksLikeALabelReadsAsMainByItsOwnName() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    for name in ["Fix [P1] login bug", "Agent setup review", "Fix A · B", "`make` fails", "Peirce"] {
      let row = main.replacing([38: "  GPT-6-Sol medium · /private/tmp/commandos-probe/cx9work · " + name])
      XCTAssertEqual(reading(row, threadName: name), .mainConversation, name)
      let note = row.replacing([38: row.rows[38] + " Pursuing goal (3s)"])
      XCTAssertEqual(reading(note, threadName: name), .mainConversation, name + " + note")
      XCTAssertNotEqual(reading(row, hasHadSubAgent: true, threadName: name), .mainConversation, name + " after a spawn")
      XCTAssertNotEqual(reading(row, threadName: "Another thread"), .mainConversation, name + " under another name")
    }
    for label in ["Peirce [explorer]", "Peirce `/root/cx9_sub`"] {
      let row = main.replacing([38: "  GPT-5.5 medium · /private/tmp/commandos-probe/cx9work · " + label])
      XCTAssertNotEqual(reading(row, threadName: "Peirce"), .mainConversation, label + ": a label after the name")
    }
    let longer = main.replacing([38: "  GPT-6-Sol medium · /private/tmp/commandos-probe/cx9work · Fixed it"])
    XCTAssertEqual(reading(longer, threadName: "Fix"), .cannotTell(.labelUnclear), "a longer item that starts with the name")
    let sub = try CodexScreenFixture.screen("v1-subagent-idle")
    let n4 = sub.replacing([38: "  GPT-5.5 medium · /private/tmp/commandos-probe/cx9-v1work · Fix the login bug · Peirce"])
    for had in [false, true] {
      XCTAssertNotEqual(reading(n4, hasHadSubAgent: had, threadName: title), .mainConversation, "N4 had \(had)")
    }
  }

  /// ⟲ (review-cx9 MUST-C, N7) A cut status row never reads as main by its own name: a /side conversation
  /// keeps the source thread's name and writes no spawn record, and Codex cuts the row at the width less one
  /// with "…", so its `Agent` label may be gone. Only main's empty box proves it (#87, `CodexNarrowPaneTests`). Uncut, the label reads as a sub-agent.
  func testACutRowNeverReadsAsMainByItsOwnName() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    let side = main.replacing([36: "› Ask a follow-up question"])
    let row = "  GPT-6-Sol medium · /private/tmp/commandos-probe/cx9work · Fix the login bug"
    for tail in [" …", " ·…", " · …", "…", " · Ag…"] {
      XCTAssertEqual(reading(side.replacing([38: row + tail]), threadName: title), .cannotTell(.statusLineCut), tail)
    }
    XCTAssertEqual(reading(main.replacing([38: row + " · Ag…"]), threadName: title), .cannotTell(.statusLineCut))
    XCTAssertEqual(reading(main.replacing([38: row + " · Agent"]), threadName: title), .subAgent(label: "Agent"))
  }

  /// ⟲ (review-cx9 LOW-B, N6) The name is compared as Codex shows it: trimmed (`chatwidget.rs:186-189`); one
  /// that trims to nothing is no name.
  func testAPaddedNameIsComparedTrimmed() throws {
    let main = try CodexScreenFixture.screen("main-one-conversation-idle")
    let row = main.replacing([38: "  GPT-6-Sol medium · /private/tmp/commandos-probe/cx9work · Fix it"])
    XCTAssertEqual(reading(row, threadName: " Fix it "), .mainConversation)
    XCTAssertEqual(reading(row, threadName: "   "), .cannotTell(.labelUnclear))
    XCTAssertEqual(CodexThreadWatch().following("/r").withName(ofFollow: 1, "\t Fix it \n").threadName, "Fix it")
    XCTAssertNil(CodexThreadWatch().following("/r").withName(ofFollow: 1, "  ").threadName)
  }

  /// The accepted floor (review-cx9 N3): a DOUBLE failure — the spawn record missed AND a V1 sub-agent whose
  /// bare nickname equals the main thread's name — reads as main. Either guard alone holds: with the spawn
  /// read it can't tell, and under another name it can't tell.
  func testTheDoubleFailureFloor() throws {
    let sub = try CodexScreenFixture.screen("v1-subagent-idle")
    XCTAssertTrue(sub.rows[38].hasSuffix(" · Peirce"))
    XCTAssertEqual(reading(sub, threadName: "Peirce"), .mainConversation, "the accepted floor: both guards missed")
    XCTAssertEqual(reading(sub, hasHadSubAgent: true, threadName: "Peirce"), .cannotTell(.labelMissing))
    XCTAssertEqual(reading(sub, threadName: title), .cannotTell(.labelUnclear))
  }

  /// ⟲ (LOW-3) A screen in the middle of a frame (synchronized output on) can't tell.
  func testAHalfDrawnFrameCannotTell() throws {
    let main = try CodexScreenFixture.screen("main-labeled-idle")
    let drawing = PaneScreen(
      rows: main.rows, cursorRow: main.cursorRow, cursorColumn: main.cursorColumn, isCursorVisible: true,
      isAlternateScreen: true, isRedrawing: true)
    XCTAssertEqual(reading(drawing), .cannotTell(.redrawing))
  }

  // MARK: The hold

  /// ⟲ Each reading's hold, in plain words; a Codex pane with no reading holds as no screen.
  func testEachReadingHoldsWithPlainWords() {
    XCTAssertNil(CodexScreenReader.hold(for: .mainConversation, lastKeyAt: nil, now: Clock.at(10)))
    XCTAssertEqual(CodexScreenReader.hold(for: .subAgent(label: nil), lastKeyAt: nil, now: Clock.at(10)), .codexSubAgentShown)
    XCTAssertEqual(CodexScreenReader.hold(for: nil, lastKeyAt: nil, now: Clock.at(10)), .codexScreenUnclear(.noScreen))
    XCTAssertEqual(
      InjectionHold.codexSubAgentShown.text,
      "Codex is showing a sub-agent's conversation, so Corc holds its messages until you go back to the main one.")
    XCTAssertEqual(
      InjectionHold.codexScreenUnclear(.statusLineCut).text,
      "Corc can't tell which Codex conversation is on screen: the pane is too narrow for Codex's status line. "
        + "It holds its messages until it can.")
  }
}
