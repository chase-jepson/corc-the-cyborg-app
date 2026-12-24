import Foundation
import XCTest
@testable import AgentSignalsCore

/// Codex 0.169.0, rendered by SwiftTerm at fixed sizes. The 50-column side draft is the observed
/// miss; the matching main and side drafts came from the same offline thread. The wider captures
/// are controls. Each fixture preserves the rendered rows and cursor.
final class CodexWrappedStatusTests: XCTestCase {
  private static let title = "Initial sample title"

  private func screen(_ name: String) throws -> PaneScreen {
    try CodexScreenFixture.screen(name, in: "codex/wrapped-status-0169.txt")
  }

  private func read(_ screen: PaneScreen) -> CodexScreenReading {
    CodexScreenReader.read(screen, hasHadSubAgent: false, threadName: Self.title)
  }

  private func withFooter(_ status: String, _ continuation: String, on screen: PaneScreen) -> PaneScreen {
    screen.replacing([screen.rows.count - 2: status, screen.rows.count - 1: continuation])
  }

  func testTheCapturedSideDraftCannotReadAsMain() throws {
    for name in ["actual-side-draft-50", "matched-side-draft-50"] {
      let captured = try screen(name)
      XCTAssertTrue(captured.isAlternateScreen)
      XCTAssertTrue(captured.isCursorVisible)
      XCTAssertFalse(captured.isRedrawing)
      XCTAssertFalse(CodexScreenReader.showsSideBox(captured), name)
      XCTAssertEqual(read(captured), .cannotTell(.statusLineWrapped), name)
    }
  }

  func testMatchingMainAndWiderControlsKeepTheirReadings() throws {
    XCTAssertEqual(read(try screen("matched-main-draft-50")), .cannotTell(.statusLineWrapped), "the same wrapped shape is ambiguous on main")
    XCTAssertEqual(read(try screen("matched-main-draft-65")), .mainConversation)
    XCTAssertEqual(read(try screen("matched-side-draft-65")), .cannotTell(.inputBoxHidden))
    XCTAssertEqual(read(try screen("main-95")), .mainConversation)
    XCTAssertEqual(read(try screen("side-draft-95")), .subAgent(label: "Agent"))
  }

  func testAnOrdinaryHintUnderASingleRowFolderStillReadsAsMain() throws {
    let main = try screen("main-95")
    let status = main.rows[main.rows.count - 2]
    let folderOnly = status.components(separatedBy: CodexScreenReader.itemSeparator).prefix(2)
      .joined(separator: CodexScreenReader.itemSeparator)
    let shown = main.replacing([main.rows.count - 2: folderOnly])
    XCTAssertEqual(read(shown), .mainConversation)
  }

  func testWrappedFolderPathsNeedNoSlashOrWhitespaceRuleForTheRemainder() throws {
    let base = try screen("matched-main-draft-50")
    let title = "Investigate login"
    let cases: [(String, String, String)] = [
      ("/private/tmp/Cross Team/re", "view notes", "/private/tmp/Cross Team/review notes"),
      ("/private/tmp/Cyb", "org", "/private/tmp/Cyborg"),
      ("~/Projects/Long Pro", "ject Name", "~/Projects/Long Project Name"),
    ]
    for (prefix, remainder, folder) in cases {
      let shown = withFooter(
        "  GPT-6-Sol default · " + prefix,
        "  " + remainder + " · " + title + " · Agent", on: base)
      XCTAssertEqual(
        CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: title, folder: folder),
        .cannotTell(.statusLineWrapped), folder)
      let unlabeled = withFooter(
        "  GPT-6-Sol default · " + prefix,
        "  " + remainder + " · " + title, on: base)
      XCTAssertEqual(
        CodexScreenReader.read(unlabeled, hasHadSubAgent: false, threadName: title, folder: folder),
        .cannotTell(.statusLineWrapped), folder + " without a label")
    }
    let titled = withFooter(
      "  GPT-6-Sol default · /private/tmp/Proj",
      "  ect · Fix A · B", on: base)
    XCTAssertEqual(
      CodexScreenReader.read(titled, hasHadSubAgent: false, threadName: "Fix A · B", folder: "/private/tmp/Project"),
      .cannotTell(.statusLineWrapped), "the known title can itself contain a separator")
  }

  func testExtraConversationLabelCanFollowAFolderOrTitleDelimiter() throws {
    let base = try screen("matched-main-draft-50")
    let folder = "/private/tmp/Project Notes"
    let title = "Investigate login"
    let prefix = "  GPT-6-Sol default · " + folder
    let cases: [(String, String)] = [
      (prefix, "   · " + title + " · Agent"),
      (prefix + " ·", "  " + title + " · Agent"),
      (prefix + " · " + title, "   · Agent"),
      (prefix + " · " + title + " ·", "  Agent"),
      (prefix + " · " + title, "   · Robie [explorer]"),
      (prefix + " · " + title, "   · `/root/reviewer`"),
    ]
    for (status, continuation) in cases {
      let shown = withFooter(status, continuation, on: base)
      XCTAssertNotEqual(
        CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: title, folder: folder),
        .mainConversation, status + continuation)
    }
  }

  func testAnExtraLabelAfterATitleThatLooksLikeALabelStillHolds() throws {
    let base = try screen("matched-main-draft-50")
    for title in ["Agent", "Main [default]"] {
      let shown = withFooter("  GPT-6-Sol default · /private/tmp/Project · " + title, "   · Agent", on: base)
      XCTAssertEqual(
        CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: title, folder: "/private/tmp/Project"),
        .cannotTell(.statusLineWrapped), title)
    }
  }

  func testAnUnrecognizedLabelAfterTheKnownThreadTitleHolds() throws {
    let captured = try screen("matched-side-draft-50")
    let shown = withFooter("  GPT-6-Sol default · /private/tmp/Project ·", "  Investigate login · Peirce", on: captured)
    XCTAssertEqual(
      CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: "Investigate login", folder: "/private/tmp/Project"),
      .cannotTell(.statusLineWrapped))
  }

  func testSingleRowStatusAndItsOrdinaryHintsStayMain() throws {
    let base = try screen("main-95")
    let folder = "/private/tmp/Project Notes"
    let status = "  GPT-6-Sol default · " + folder + " · Investigate login"
    for hint in [
      "  ← for agents · ? for shortcuts",
      "  Side from main thread · ⌃/ to switch · ⌃c to close",
      "  tab to queue message",
      "  ? for shortcuts",
    ] {
      let shown = withFooter(status, hint, on: base)
      XCTAssertEqual(
        CodexScreenReader.read(shown, hasHadSubAgent: false, threadName: "Investigate login", folder: folder),
        .mainConversation, hint)
    }
  }

  func testVisibleMainLabelOutranksAnAmbiguousPathContinuation() throws {
    let base = try screen("main-95")
    let status = "  GPT-6-Sol default · /private/tmp/Project · Main [default]"
    let shown = withFooter(status, "  another path · Investigate login · Agent", on: base)
    XCTAssertEqual(read(shown), .mainConversation)
    let onContinuation = withFooter(
      "  GPT-6-Sol default · /private/tmp/Proj",
      "  ect · Investigate login · Main [default]", on: base)
    XCTAssertEqual(read(onContinuation), .mainConversation)
  }

  func testResizeSettlingKeepsPrecedenceOverTheWrappedFooter() throws {
    let captured = try screen("actual-side-draft-50")
    let view = ViewFacts(
      columns: 50, rows: 28, ptyColumns: 50, ptyRows: 28, topVisibleRow: 0, bufferBase: 0,
      feed: ViewFeed().snapshot(at: 0),
      focus: .init(isFirstResponder: false, isWindowKey: false, isAppActive: false, isFocusReporting: false),
      secondsSinceSizeChange: 0.1)
    let settling = PaneScreen(
      rows: captured.rows, cursorRow: captured.cursorRow, cursorColumn: captured.cursorColumn,
      isCursorVisible: captured.isCursorVisible, isAlternateScreen: captured.isAlternateScreen,
      isRedrawing: captured.isRedrawing, view: view)
    XCTAssertEqual(read(settling), .cannotTell(.sizeSettling))
  }

  func testTheSideLabelStillHoldsWhenItMatchesTheMainTitle() async throws {
    let side = try screen("side-draft-95")
    let main = try screen("main-95")
    let row = "  GPT-6-Sol default · /private/tmp/Project · Agent"
    let own = main.replacing([main.rows.count - 2: row])
    let other = side.replacing([side.rows.count - 2: row + " · Agent"])
    XCTAssertEqual(CodexScreenReader.read(own, hasHadSubAgent: false, threadName: "Agent"), .mainConversation)
    let reading = CodexScreenReader.read(other, hasHadSubAgent: false, threadName: "Agent")
    XCTAssertEqual(reading, .subAgent(label: "Agent"))
    let pane = try FakeCodexPane()
    await pane.start()
    try await pane.ownerTurn()
    await pane.advance(10)
    await pane.set { $0.screen = reading }
    let state = await pane.drain()
    for kind in WriteKind.allCases {
      let verdict = state.signals.machine.injectionVerdict(for: kind, now: state.now, context: state.context)
      XCTAssertTrue(verdict.holds.contains(.codexSubAgentShown), "\(kind): \(verdict.holds)")
      XCTAssertFalse(verdict.isAllowed)
    }
  }

  func testCapturedControlsReachTheStateMachineWithTheirScreenVerdicts() async throws {
    let controls: [(String, InjectionHold?)] = [
      ("matched-main-draft-50", .codexScreenUnclear(.statusLineWrapped)),
      ("matched-main-draft-65", nil),
      ("matched-side-draft-65", .codexScreenUnclear(.inputBoxHidden)),
      ("main-95", nil),
      ("side-draft-95", .codexSubAgentShown),
    ]
    for (name, screenHold) in controls {
      let pane = try FakeCodexPane()
      await pane.start()
      try await pane.ownerTurn()
      await pane.advance(10)
      let reading = read(try screen(name))
      await pane.set { $0.screen = reading }
      let state = await pane.drain()
      let verdict = state.signals.machine.injectionVerdict(for: .message, now: state.now, context: state.context)
      if let screenHold {
        XCTAssertTrue(verdict.holds.contains(screenHold), "\(name): \(verdict.holds)")
      } else {
        XCTAssertTrue(verdict.isAllowed, "\(name): \(verdict.holds)")
      }
    }
  }

  func testTheScreenHoldReachesEveryWriteKindWithoutADraftHoldOrAnyOutput() async throws {
    for name in ["actual-side-draft-50", "matched-side-draft-50"] {
      let reading = read(try screen(name))
      for kind in WriteKind.allCases {
        let pane = try FakeCodexPane()
        await pane.start()
        try await pane.ownerTurn()
        await pane.advance(10)
        await pane.set { $0.screen = reading }
        let state = await pane.drain()
        let verdict = state.signals.machine.injectionVerdict(for: kind, now: state.now, context: state.context)
        XCTAssertFalse(verdict.isAllowed, "\(name), \(kind)")
        XCTAssertTrue(verdict.holds.contains(.codexScreenUnclear(.statusLineWrapped)), "\(name), \(kind): \(verdict.holds)")
        XCTAssertFalse(verdict.holds.contains(.userDraft), "\(name), \(kind): \(verdict.holds)")
        XCTAssertFalse(verdict.holds.contains(.userTyping), "\(name), \(kind): \(verdict.holds)")
        let outcome = await pane.runner().run(try lineWrite(kind: kind), into: pane, writeAhead: WrappedStatusWriteAhead())
        XCTAssertFalse(outcome.wroteBytes, "\(name), \(kind): \(outcome)")
        let writes = await pane.writes
        XCTAssertTrue(writes.isEmpty, "\(name), \(kind): \(writes)")
      }
    }
  }
}

private struct WrappedStatusWriteAhead: AutomationWriteAhead {
  func typing(_ write: AutomationWrite) async throws {}
  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {}
}
