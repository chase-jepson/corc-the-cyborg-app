import Foundation

/// Which conversation Codex's screen shows (CT-122; Chase, 2026-10-09: hold Codex writes while Codex
/// shows a sub-agent's conversation — anything typed then goes to that sub-agent, not to the session).
public enum CodexScreenReading: Sendable, Equatable {
  /// The main conversation: its own label shows, or — in a session that never had a second thread — a
  /// whole status line that names no conversation and ends with the folder or this thread's own name.
  case mainConversation
  /// A sub-agent's conversation, with its label when the status line shows one.
  case subAgent(label: String?)
  /// A captured approval overlay covers the input box (CX3, `CodexApprovalShapes`): an Enter would answer it.
  case approval(CodexApprovalKind)
  /// Corc can't tell which conversation shows. Codex writes hold (fail closed).
  case cannotTell(CodexScreenDoubt)

  /// The verdict's hold for this reading; nil for the main conversation.
  var hold: InjectionHold? {
    switch self {
    case .mainConversation: nil
    case .subAgent: .codexSubAgentShown
    case .approval(let kind): kind.hold
    case .cannotTell(let doubt): .codexScreenUnclear(doubt)
    }
  }
}

/// Why Corc can't tell which Codex conversation shows.
public enum CodexScreenDoubt: Sendable, Equatable {
  /// The pane has no terminal view: a Codex pane gets one as it starts (`TerminalViewStore.startOffWindow`, #89), so only for a moment after its start, or a hidden successor until adopt.
  case noScreen
  /// Codex draws in the main screen, so the rows may be scrollback.
  case notFullScreen
  /// Codex is in the middle of drawing a frame (synchronized output is on).
  case redrawing
  /// The pane changed size a moment ago, and Codex hasn't drawn the new size yet (`ViewFacts.isAcrossResize`, CX8g): its rows moved under the cursor, so they say nothing. It passes by itself, and a write waits it out (`PaneInjectionRunner`), bounded.
  case sizeSettling
  /// The cursor is hidden or not in Codex's input box: a list, a menu or a dialog covers it.
  case inputBoxHidden
  /// The same, on an idle, settled pane for `CodexBoxWatch.patienceSeconds`: what the owner may need to know (A5, CX6). A live
  /// hold like the rest: it clears when the box comes back.
  case inputBoxNotFound
  /// Codex's input box is in shell-command mode (`!`): typed text would run as a command.
  case shellCommand
  /// No status line under the input box: Codex's status line is off, or a hint shows there instead.
  case noStatusLine
  /// The status line is cut short (`…`), so the label that names the conversation may be gone, and nothing else on screen proves this is the
  /// main conversation (`CodexScreenReader.read`).
  case statusLineCut
  /// The apparent last status item is a folder fragment, and the final physical row may continue
  /// that footer. A conversation label can be on the continuation, outside the row Corc read.
  case statusLineWrapped
  /// The pane is so narrow that Codex gave the status line's left part no width (`footer.rs`
  /// `max_left_width_for_right` → 0): the row holds only the mode indicator, right-aligned (review-cx9 cx10
  /// LOW-1). Not an animation frame, though it doesn't start at the inset.
  case statusLineSqueezed
  /// The status line doesn't start at its two-column inset: a frame of the animation Codex plays when the
  /// reasoning effort changes to Max or Ultra (review-cx9 DELTA 4) — the old row sliding out, cut at the
  /// edge with no `…`, or the tier's letters.
  case statusLineMoving
  /// The owner pressed a key in the pane a moment ago: if it changed the reasoning effort to Max or Ultra,
  /// Codex animates its status line, and the new row fades in cut at the width with no `…` (review-cx9
  /// DELTA 4). Only for a reading that would be the main conversation (`CodexScreenReader.hold`).
  case keyJustPressed
  /// The session has had a second thread since this launch, and the status line names no conversation.
  case labelMissing
  /// The status line names no conversation and ends with neither a folder nor this thread's own name:
  /// its last item may be a sub-agent's bare nickname, or the row is a hint.
  case labelUnclear

  public var text: String {
    switch self {
    case .noScreen: "this session is still starting"
    case .notFullScreen: "Codex isn't drawing its full screen"
    case .redrawing: "Codex is redrawing its screen"
    case .sizeSettling: "this pane just changed size, and Codex hasn't redrawn it yet"
    case .inputBoxHidden: "a list or a dialog covers Codex's input box"
    case .inputBoxNotFound: "Corc can't find Codex's input box"
    case .shellCommand: "Codex's input box is set to run a shell command"
    case .noStatusLine: "Codex's status line doesn't show"
    case .statusLineCut: "the pane is too narrow for Codex's status line"
    case .statusLineWrapped: "Codex's status line may continue onto another row"
    case .statusLineSqueezed: "Codex's pane is too narrow to show its status line"
    case .statusLineMoving: "Codex is animating its status line"
    case .keyJustPressed: "a key went to Codex a moment ago, and Codex may still be animating its status line"
    case .labelMissing: "this session has had a sub-agent, and Codex's status line names no conversation"
    case .labelUnclear: "Codex's status line ends with neither the folder nor this conversation's name"
    }
  }
}

/// Reads which conversation a Codex 0.161.0 pane shows, from its screen (CT-122). Shapes from the
/// zero-spend captures (lane-cx9, `docs/evidence/codex-0161-subagent-screen-2026-10-10.md`) and codex-rs
/// rust-v0.161.0:
///
/// - Codex's bottom pane sits at the screen's bottom: the input box (an empty row above and below its
///   text), the status line, then one hint row (`tui/src/bottom_pane/chat_composer/composer_layout.rs`).
///   The input box's first row starts with its prompt — `›`, or `»` at ultra effort, or `!` in
///   shell-command mode (`chat_composer.rs:4927-4953`) — and a wrapped row with two spaces.
/// - A multi-agent V2 sub-agent (a path-backed thread, the default for gpt-6 models) takes no direct
///   input: its empty input box reads `› Viewing sub-agent — direct input is disabled`
///   (`chat_composer.rs:1651`, `app_server_session.rs:387-392`). A V1 sub-agent (gpt-5.5, gpt-5.6-luna)
///   takes input, and its box reads like the main one's.
/// - The status line is `model · folder · thread name` by default (`chatwidget.rs:463`; the name once Codex
///   titled the thread after its first message, live: `GPT-6-Luna default · <cwd> · Fix the login bug`).
///   Once a session has more than one thread, the shown one's label comes LAST (`footer.rs:840-848`, live:
///   `… · Fix the login bug · Main [default]`): `Main [default]` for the main one; a sub-agent's path in
///   backticks, or `name [role]`, `[role]`, a bare nickname (V1, live) or `Agent` (no metadata yet, and a
///   `/side` conversation: `app/side.rs:763-768`) (`multi_agents.rs:85-104`). It shows whatever the input
///   box's mode is (`status_surface.rs`). With one thread there is no label.
/// - A row too long for the pane ends cut short with `…`; a list (the `/subagents` picker) or a dialog
///   hides the cursor; Codex wraps each frame in synchronized output.
/// - When the reasoning effort changes to Max or Ultra (the `/model` picker; ctrl+/ from a `/side`
///   conversation back to main, live), Codex animates the status line for 2.5 s
///   (`bottom_pane/effort_status_line.rs`; lane-cx10's capture,
///   `docs/evidence/codex-0161-effort-animation-2026-10-10.md`): the old row — on a switch, the row of the
///   conversation it left — slides right, the tier's letters show, the new row fades in. Every frame is cut
///   at the width with NO `…`.
///
/// Only positive evidence reads as the main conversation: its label as the last item; or, in a session that
/// never had a second thread (`hasHadSubAgent`, from the rollout, `CodexThreadWatch`), a whole status line of
/// two or more items whose last is a folder or this thread's own name (`threadName`, from Codex's session
/// index). Anything else is `cannotTell`, and Codex writes hold. A status row that doesn't start at its inset
/// is an animation frame; the fade-in's row starts there, so a main reading holds for a moment after the
/// owner's key (`hold(for:lastKeyAt:now:)`). A captured approval overlay reads as itself first (`CodexApprovalShapes`, CX3).
///
/// A cut row (#87) hides the label, and half-width panes cut it after the first turn. It reads as main only with proof from elsewhere on the
/// screen, in a session that never had a second thread: the empty box's own words. A `/side` conversation's are another's and it writes no
/// record (an ephemeral fork: `app/side.rs`, 0.164.0 `side_fork_config`; no rollout, no `task_started`), and a V2 sub-agent's are another's too (`chatwidget.rs:2101-2102`, every
/// frame around each switch replayed in `docs/evidence/codex-narrow-pane-2026-11-03.md`). A V1 sub-agent's box reads like main's: only its spawn record tells them apart. So after a
/// sub-agent a cut row reads as main only when every sub-agent this session had is positively V2 (`isEverySubAgentV2`, live miss 2, 2026-11-03): their boxes are never main's.
/// A goal at its limit ends a cut row with its note: the note comes off first, only on the goal's whole limit screen (#86, `withoutGoalLimitNote`).
///
/// A relaunch (#89): the label rule counts a sub-agent of this launch only. A resumed Codex draws no label, though the rollout holds a spawn: the old threads come back
/// only when its `/subagents` picker loads them, and then the label shows again (0.166.0, live on the stand-in). The cut row's rule still counts every sub-agent the
/// session had: a V1 one comes back when it resumes, and its box reads like main's.
public enum CodexScreenReader {
  /// The folder chooser stands outside any turn and has no approval-overlay shape. This is display
  /// evidence for a pane header only; it does not grant a write or change `read`'s verdict. Anchors are
  /// the full-screen title, trust choice, second choice, and final footer from 0.164/0.169 captures.
  public static func showsTrustDialog(_ screen: PaneScreen?) -> Bool {
    guard let screen, screen.isAlternateScreen, !screen.isRedrawing, screen.view?.isAcrossResize != true else { return false }
    let rows = screen.rows.map { $0.trimmingCharacters(in: .whitespaces) }
    guard let footer = rows.lastIndex(where: { !$0.isEmpty }),
      ["enter continue · esc back", "enter continue · esc quit", "enter continue · esc cancel"].contains(rows[footer])
    else { return false }
    let prior = rows[..<footer]
    guard let title = prior.firstIndex(of: "Folder access"),
      let question = prior.firstIndex(where: { $0.hasPrefix("Trust this folder?") }),
      let trust = prior.firstIndex(where: { $0 == "› 1. Trust and continue" || $0 == "1. Trust and continue" }),
      let leave = prior.firstIndex(where: {
        let choice = $0.hasPrefix("› ") ? String($0.dropFirst(2)) : $0
        return ["2. Quit", "2. Back to Agent Command Center", "2. Keep current directory"].contains(choice)
      }),
      title < question, question < trust, trust < leave
    else { return false }
    return true
  }

  /// The words of a V2 sub-agent's empty input box, after its prompt.
  static let subAgentPlaceholder = "Viewing sub-agent"
  /// The main conversation's label.
  static let mainLabel = "Main [default]"
  /// The prompts of Codex's input box: `›`, and `»` at ultra effort.
  static let inputPrompts: Set<Character> = ["›", "»"]
  /// The prompt of shell-command mode.
  static let shellPrompt: Character = "!"
  /// What the hint row shows while a `/side` conversation is on screen, with text in the box too (`app/side.rs`, `sync_side_thread_ui`).
  static let sideHint = "Side from"
  /// The words of a `/side` conversation's empty box (`chatwidget.rs`, `SIDE_PLACEHOLDER`).
  static let sidePlaceholder = "Ask a follow-up question"
  /// What the hint row shows while a turn runs and the box holds text: it can push `sideHint` off a narrow row (`footer.rs`).
  static let queueHint = "to queue"
  /// The mark Codex ends a cut row with (`line_truncation.rs:76-101`).
  static let cutMark = "…"
  /// The separator between the status line's items, and before the label.
  static let itemSeparator = " · "
  /// The columns before the status line's first item (`FOOTER_INDENT_COLS`, `footer.rs:271-278`).
  static let statusInset = 2
  /// `hasHadSubAgent`: the pane's Codex rollout showed a spawned sub-agent; `threadName`: the name Codex gave
  /// the thread the pane follows, if Corc could read it (`AgentPaneSignals.codexThread`). `ownWriteStart`: this write's first word, once its first byte went in on a
  /// main reading (`MonitorInjectionPane`): from there the box holds the write and never its empty words, so a cut row stands on that look while the box starts with that word.
  /// `ownWriteText`: everything this write pasted so far, as the box draws it, so a body past Codex's inline limit is its placeholder (`MonitorInjectionPane.drawn`, CX8h). Codex caps its box in a short pane and scrolls, so the first word is gone from view: there the box's rows must match that text's end (`isScrolledOwnWrite`, CX8g).
  /// `isEverySubAgentV2`: `CodexThreadWatch.isEverySubAgentV2`; left out, a cut row after a sub-agent holds.
  /// `isEverySubAgentHistory`: every sub-agent the session had is from before this launch (`CodexThreadWatch.hasSubAgentThisLaunch`), so the label rule is off (#89).
  ///
  /// The one rule for a look across a size change (CX8g, live 9 of 9): rows read inside `ViewFacts.redrawSeconds` of one say nothing, neither a problem nor main. A sub-agent or an approval read there still holds as itself.
  public static func read(
    _ screen: PaneScreen?, hasHadSubAgent: Bool, threadName: String?, ownWriteStart: String? = nil, ownWriteText: String? = nil, isEverySubAgentV2: Bool = false,
    isEverySubAgentHistory: Bool = false, folder: String? = nil
  ) -> CodexScreenReading {
    let reading = readRows(
      screen, hasHadSubAgent: hasHadSubAgent, threadName: threadName, ownWriteStart: ownWriteStart, ownWriteText: ownWriteText, isEverySubAgentV2: isEverySubAgentV2,
      isEverySubAgentHistory: isEverySubAgentHistory, folder: folder)
    if screen?.view?.isAcrossResize == true {
      switch reading {
      case .mainConversation, .cannotTell: return .cannotTell(.sizeSettling)
      case .subAgent, .approval: return reading
      }
    }
    // A wrapped footer can put the conversation label on the final physical row, which inputBox
    // treats as a hint. This filter only withdraws a main reading; all other readings keep their
    // original classification.
    guard reading == .mainConversation, let screen, hasWrappedStatusFooter(screen, threadName: threadName, folder: folder) else { return reading }
    return .cannotTell(.statusLineWrapped)
  }

  /// The same, with what a pane knows of its thread: the one way the App and the monitor read (#89).
  public static func read(_ screen: PaneScreen?, thread: CodexThreadWatch, ownWriteStart: String? = nil, ownWriteText: String? = nil) -> CodexScreenReading {
    read(
      screen, hasHadSubAgent: thread.hasSubAgent, threadName: thread.threadName, ownWriteStart: ownWriteStart, ownWriteText: ownWriteText,
      isEverySubAgentV2: thread.isEverySubAgentV2, isEverySubAgentHistory: !thread.hasSubAgentThisLaunch, folder: thread.folder)
  }

  private static func readRows(
    _ screen: PaneScreen?, hasHadSubAgent: Bool, threadName: String?, ownWriteStart: String?, ownWriteText: String?, isEverySubAgentV2: Bool,
    isEverySubAgentHistory: Bool, folder: String?
  ) -> CodexScreenReading {
    guard let screen else { return .cannotTell(.noScreen) }
    guard screen.isAlternateScreen else { return .cannotTell(.notFullScreen) }
    guard !screen.isRedrawing else { return .cannotTell(.redrawing) }
    if let kind = CodexApprovalShapes.kind(on: screen) { return .approval(kind) }
    guard screen.isCursorVisible, let box = inputBox(in: screen) else { return .cannotTell(.inputBoxHidden) }
    if box.prompt == shellPrompt { return .cannotTell(.shellCommand) }
    let label = box.status.map { agentLabel(in: $0, threadName: threadName) } ?? .none
    if box.isSubAgentPlaceholder {
      if case .subAgent(let name) = label { return .subAgent(label: name) }
      return .subAgent(label: nil)
    }
    guard let status = box.status else { return .cannotTell(.noStatusLine) }
    // The effort animation's slide-out and tier letters: the row may be another conversation's (review-cx9
    // DELTA 4, E2).
    if box.isStatusMoving, isModeIndicatorAlone(status) { return .cannotTell(.statusLineSqueezed) }
    if box.isStatusMoving { return .cannotTell(.statusLineMoving) }
    // Codex cuts a long status row at the width less one and adds "…" (`line_truncation.rs:76-101`): what
    // followed the name — a /side conversation's `Agent`, which keeps the source thread's name — may be gone.
    let isCut = status.contains(cutMark)
    // CT-140's label rule, for a sub-agent of this launch (#89). Every other thread shows a label on a whole row: a V2 sub-agent's path, a V1 nickname or role, `/side`'s `Agent`.
    let isLabelRule = hasHadSubAgent && !isEverySubAgentHistory
    // A session with no second thread this launch whose whole status line ends with its own name is the main
    // one, whatever that name looks like: brackets, backticks, `Agent`, ` · ` (review-cx9 LOW-A, MUST-C).
    if !isLabelRule, !isCut, endsWithOwnName(status, threadName) {
      // The thread's name is followed by a separate conversation label in a side view. They can spell the same word.
      if hasItemAfterOwnName(status, threadName) {
        if case .subAgent(let name) = label { return .subAgent(label: name) }
        return .cannotTell(.labelUnclear)
      }
      return .mainConversation
    }
    if case .subAgent(let name) = label { return .subAgent(label: name) }
    if isCut {
      // A goal's limit note after the cut comes off first, only on the goal's whole limit screen (#86, `withoutGoalLimitNote`); every rule here reads what is left.
      let row = withoutGoalLimitNote(status, on: screen, threadName: threadName, folder: folder)
      let isMain = (!hasHadSubAgent || isEverySubAgentV2) && isCutCopyOfOwnRow(row, threadName) && boxProvesMain(box, on: screen, ownWriteStart: ownWriteStart, ownWriteText: ownWriteText)
      return isMain ? .mainConversation : .cannotTell(.statusLineCut)
    }
    if label == .main { return .mainConversation }
    if isLabelRule { return .cannotTell(.labelMissing) }
    let items = items(of: status)
    guard items.count >= 2, let last = items.last else { return .cannotTell(.noStatusLine) }
    return isFolder(last) ? .mainConversation : .cannotTell(.labelUnclear)
  }

  /// The screen shows the main conversation's idle input box, as captured and nothing else: the screen reads as the main conversation,
  /// the cursor's row is the prompt with Codex's placeholder and nothing more, the cursor is right after the prompt, and no `Working` row
  /// shows above it. Used by the look that stands in for a first turn (CX7): only positive evidence counts.
  public static func showsIdleMainBox(
    _ screen: PaneScreen?, hasHadSubAgent: Bool, threadName: String?, isEverySubAgentV2: Bool = false, isEverySubAgentHistory: Bool = false, folder: String? = nil
  ) -> Bool {
    guard let screen,
      read(
        screen, hasHadSubAgent: hasHadSubAgent, threadName: threadName, isEverySubAgentV2: isEverySubAgentV2, isEverySubAgentHistory: isEverySubAgentHistory,
        folder: folder) == .mainConversation,
      let box = inputBox(in: screen), isIdleBox(box, on: screen)
    else { return false }
    return !screen.rows[..<screen.cursorRow].contains(where: isWorkingRow)
  }

  /// The same, with what a pane knows of its thread, its folder included, so this look and `read(_:thread:)` agree (round E, LOW-D1).
  public static func showsIdleMainBox(_ screen: PaneScreen?, thread: CodexThreadWatch) -> Bool {
    showsIdleMainBox(
      screen, hasHadSubAgent: thread.hasSubAgent, threadName: thread.threadName, isEverySubAgentV2: thread.isEverySubAgentV2,
      isEverySubAgentHistory: !thread.hasSubAgentThisLaunch, folder: thread.folder)
  }

  /// A `/side` conversation's input box shows, by its hint or its empty box's words: where a key went (live miss 1). Only a positive read counts: a frame half drawn, a hidden cursor
  /// or a later rewording reads no.
  public static func showsSideBox(_ screen: PaneScreen?) -> Bool {
    guard let screen, screen.isAlternateScreen, !screen.isRedrawing, screen.isCursorVisible, let box = inputBox(in: screen) else { return false }
    return screen.rows[screen.rows.count - 1].contains(sideHint) || box.words.hasPrefix(sidePlaceholder)
  }

  /// Display evidence for a message whose raw Codex verdict already holds. The older one-row status
  /// and current two-row status both leave the complete `/side` footer on the final row at 65 columns.
  /// A draft that happens to say the side placeholder is never evidence here.
  public static func hasAnchoredSideFooterForMessage(_ screen: PaneScreen?) -> Bool {
    guard let screen, screen.isAlternateScreen, !screen.isRedrawing, screen.view?.isAcrossResize != true,
      (screen.view?.feed.framesInFlight ?? 0) == 0,
      screen.isCursorVisible, CodexApprovalShapes.kind(on: screen) == nil,
      !showsTrustDialog(screen)
    else { return false }
    let rows = screen.rows
    guard rows.count >= 5 else { return false }
    let footer = rows.count - 1
    let side = "  Side from main thread · ⌃/ to switch"
    let knownFooters = [side + " · ⌃c to close", side + " · ⌃c to archive", side + "  ⚠ 1 warning · f2 to view"]
    guard knownFooters.contains(rows[footer]) else { return false }

    for statusCount in 1...2 {
      let separator = footer - statusCount - 1
      guard separator > 0, rows[separator].isEmpty else { continue }
      let first = rows[separator + 1]
      guard first.hasPrefix("  "), first.contains(itemSeparator),
        first.contains(itemSeparator + "/") || first.contains(itemSeparator + "~")
      else { continue }
      if statusCount == 2, !rows[separator + 2].hasSuffix(itemSeparator + "Agent") { continue }
      guard screen.cursorRow < separator, screen.cursorColumn >= inputInset,
        let prompt = promptRow(above: screen.cursorRow, in: rows), prompt > 0,
        rows[prompt - 1].isEmpty, let mark = rows[prompt].first, inputPrompts.contains(mark),
        rows[(prompt + 1)..<separator].allSatisfy(isInputRow)
      else { continue }
      return true
    }
    return false
  }

  /// The cursor's row is the prompt with Codex's words for an empty box and nothing more, the cursor right after the prompt.
  private static func isIdleBox(_ box: InputBox, on screen: PaneScreen) -> Bool {
    inputPrompts.contains(box.prompt) && screen.rows[screen.cursorRow] == "\(box.prompt) \(CodexLimitShapes.idleBoxWords)"
      && screen.cursorColumn == 2
  }

  /// What proves a cut row's screen is the main conversation: main's empty box, or a box that holds this write: its first row starts with the write's first word, or the box scrolled and shows the
  /// write's end. Either way no `/side` hint shows. Its absence proves nothing by itself: Codex's queue hint can push it off a narrow row (`footer.rs`; real draw at 40 to 65 columns, `codex/cx8h-message-box-screens.txt`). So a box that holds text
  /// proves nothing beside the queue hint: a turn runs in whichever conversation this is (CX8h). Main's box holds a moment longer there, and main's own turn holds a write in any case. A `/side` turn writes no record, so only this rule stands in its way.
  private static func boxProvesMain(_ box: InputBox, on screen: PaneScreen, ownWriteStart: String?, ownWriteText: String?) -> Bool {
    let hint = screen.rows[screen.rows.count - 1]
    guard !hint.contains(sideHint) else { return false }
    if isIdleBox(box, on: screen) { return true }
    guard let ownWriteStart, !ownWriteStart.isEmpty, !hint.contains(queueHint) else { return false }
    return box.words.hasPrefix(ownWriteStart) || isScrolledOwnWrite(box, on: screen, text: ownWriteText)
  }

  /// The mark Codex draws at the right of a capped box's first row when text runs above it (0.166.0, `codex/cx8g-capped-box-screens.txt`). Its `↓` for text below needs no rule: that mark isn't in the write's text, so rows that hold it never match.
  static let scrolledUpMark = "↑"
  /// The fewest characters of the write's end that prove anything. The shortest box seen shows more than this (40x14: 5 rows), the rotation's request ends with its nonce, and a message's frame ends with its body's.
  static let scrolledProofCharacters = 32
  /// The columns before an input row's text.
  static let inputInset = 2

  /// A capped box that scrolled: its first row's mark says text runs above it, the caret stands right after the last row that holds text, and its rows, in order, are the end of what this write pasted.
  /// Wrapping breaks at any column (`CORC-HANDOFF-` over `BEGIN`), so white space doesn't count, and the marks do. The same strength as the first word's rule: `ownWriteText` exists only once a first byte went in on a
  /// main reading, a key since stops the write by itself (`PasteChecks`), and a cut row after a V1 sub-agent never gets here.
  private static func isScrolledOwnWrite(_ box: InputBox, on screen: PaneScreen, text: String?) -> Bool {
    guard let text, let first = box.rows.first?.trimmingCharacters(in: .whitespaces), first.hasSuffix(scrolledUpMark), let last = box.rows.last else { return false }
    guard isCaretRightAfter(last, box: box, on: screen) else { return false }
    let shown = ([String(first.dropLast(scrolledUpMark.count))] + box.rows.dropFirst()).joined().filter { !$0.isWhitespace }
    return shown.count >= scrolledProofCharacters && text.filter({ !$0.isWhitespace }).hasSuffix(shown)
  }

  /// The caret stands at the end of the last row with text. When that row fills the box's width, Codex puts the caret at the start of the next row instead (live draw: a message at 39 columns, `codex/cx8h-message-box-screens.txt`). That width is the pane's, less the mark's column. With no view to ask, a scrolled box's prompt row spans it, and a box that didn't scroll wraps short of it, so it can't say (CX8j: 39x30).
  private static func isCaretRightAfter(_ last: String, box: InputBox, on screen: PaneScreen) -> Bool {
    if screen.cursorRow == box.lastTextRow { return screen.cursorColumn == last.count }
    let width = screen.view?.columns ?? screen.rows[box.promptRow].count
    return last.count == width - scrolledUpMark.count && screen.cursorRow == box.lastTextRow + 1 && screen.cursorColumn == inputInset
  }

  /// This write stands whole in the box, by its rows: the echo's proof when the output's bytes have holes (CX8j, `EchoCheck`). Codex draws by cell diff, so a cell that already holds the right character gets no byte, and every copy of a nonce can break, at any width.
  /// The box holds all of `text` (with Deliver Now, after what the owner left there), or it scrolled and shows the end of `text`, with the caret right after it. `/side`'s hint and the queue hint refuse, as they do in `boxProvesMain`. Only a look that already reads as main may ask.
  static func boxHoldsOwnWrite(_ screen: PaneScreen, text: String, takesTextBefore: Bool) -> Bool {
    guard let box = inputBox(in: screen), inputPrompts.contains(box.prompt), let last = box.rows.last else { return false }
    let hint = screen.rows[screen.rows.count - 1]
    guard !hint.contains(sideHint), !hint.contains(queueHint) else { return false }
    if isScrolledOwnWrite(box, on: screen, text: text) { return true }
    guard isCaretRightAfter(last, box: box, on: screen) else { return false }
    let shown = box.rows.joined().filter { !$0.isWhitespace }
    let own = text.filter { !$0.isWhitespace }
    return takesTextBefore ? shown.hasSuffix(own) : shown == own
  }

  /// A row Codex cut that can be this thread's own, by the whole row's rule: it breaks off in a folder item, after another item; or in this
  /// thread's name, or in main's label (a hidden `/side`: `… · name · Main [default]`). A bare nickname, `Agent` or another thread's name can't.
  private static func isCutCopyOfOwnRow(_ status: String, _ threadName: String?) -> Bool {
    let row = withoutModeNote(status.trimmingCharacters(in: .whitespaces))
    guard row.hasSuffix(cutMark) else { return false }
    let shown = String(row.dropLast(cutMark.count))
    let all = items(of: shown)
    if all.count >= 2, let last = all.last, isFolder(last) { return true }
    let label = itemSeparator + mainLabel
    let wholes = [ownName(threadName).map { itemSeparator + $0 + label }, label].compactMap { $0 }
    var from = shown.startIndex
    while let found = shown.range(of: itemSeparator, range: from..<shown.endIndex) {
      let tail = shown[found.lowerBound...]
      if tail.count > itemSeparator.count, wholes.contains(where: { $0.hasPrefix(tail) }) { return true }
      from = found.upperBound
    }
    return false
  }

  /// Codex's status row while a turn runs, under any header and on any frame of its bullet: `• Working (3s • esc to interrupt)` (#86 F7). With its hint hidden or another key, or a
  /// long header cut before the hint, only its elapsed time shows: `• Working (3s)`, `• Working (1m 03s • ctrl + x to interrupt)`. The same shape in a transcript row only keeps a
  /// box from reading as idle, which holds.
  private static func isWorkingRow(_ row: String) -> Bool {
    if row.contains("esc to interrupt") { return true }
    let text = row.trimmingCharacters(in: .whitespaces)
    guard let bullet = text.first, !bullet.isLetter, !bullet.isNumber, text.dropFirst().first == " ", text.contains(" (") else { return false }
    return text.range(of: #" \((\d+[hms] ?)+( |\)|…|$)"#, options: .regularExpression) != nil
  }

  /// The mode indicators Codex draws at the right of the status row.
  static let modeIndicators = ["Plan mode"]
  /// What follows an indicator when the row has room (0.166.0, `codex/cx8h-plan-mode-screens.txt`).
  static let modeKeyHint = " (⇧tab to cycle)"
  /// The other notes Codex draws at the status row's right: a goal's state (`footer.rs` `goal_status_indicator_line`, 0.166.0 :581-613), shown when no mode's note
  /// is, then ` · IDE context` (`status_line_right_indicator_line`, :615-641). A label with a usage part (`Pursuing goal (0s)`, `Goal unmet (…)`, `Goal achieved (…)`)
  /// is matched on its fixed words. The goal's limit note has its own rule (`CodexLimitShapes.goalNote`); so does the owner's pause (`goalPausedNote`).
  static let rightNotes = [
    "Pursuing goal", "Goal paused (/goal resume)", "Goal stalled (/goal resume)", "Goal unmet", "Goal abandoned", "Goal achieved", "IDE context",
  ]

  /// A cut row with the goal's usage-limit note off (#86). Codex draws the note at the row's right, `CodexLimitShapes.rightInset` short of the width, and cuts the items in
  /// front of it, so the row ends in the note, not in the `…` the cut row's rule reads (`footer.rs` `max_left_width_for_right`, `chat_composer/status_surface.rs`,
  /// `line_truncation.rs`; docs/evidence/codex-narrow-goal-2026-11-12.md). The note comes off only when all of these hold:
  /// - the limit's own reader reads the goal's whole limit screen on this same frame (`CodexLimitShapes.read`): the limit's sentence alone over the box, the box, a hint
  ///   row at rest, and the note whole in its captured place. That place leaves the items exactly the W−41 columns Codex's own cut gives them;
  /// - the row ends in the cut form: the `…`, one column, the note. A wide character at the cut leaves two columns, and holds;
  /// - by what the row draws: where it draws any of the thread's name (text after its folder item, `drawnName`), only a name Corc read stands for it, one that holds
  ///   neither the note's words nor a `…` (such a name can draw what looks like a cut and a note) and whose start the drawn text is. An unread name holds. A row cut in
  ///   or before its folder item draws no name, so no name can have drawn the note there (review-narrowgoal LOW-1, LOW-A);
  /// - where the folder item is the last thing the row draws, only the folder Corc read from the rollout (`CodexThreadWatch.folder`) stands for it: one that holds
  ///   neither the note's words nor a `…`, whose start the drawn text is, as Codex draws it (`~/…` under the home folder, or the whole path). An unread folder holds
  ///   (round D).
  /// What is left goes through every rule of a cut row. A `/side` conversation draws no note, and its hint row isn't at rest. Anything else is left as it is, and holds.
  private static func withoutGoalLimitNote(_ status: String, on screen: PaneScreen, threadName: String?, folder: String?) -> String {
    let tail = cutMark + " " + CodexLimitShapes.goalNote
    guard status.hasSuffix(tail), case .goalLimitShown = CodexLimitShapes.read(screen) else { return status }
    let row = String(status.dropLast(tail.count - cutMark.count))
    switch drawnTail(ofCutRow: row) {
    case .neither:
      return row
    case .name(let drawn):
      guard let name = ownName(threadName), !name.contains(CodexLimitShapes.goalNoteWords), !name.contains(cutMark),
        (name + itemSeparator + mainLabel).hasPrefix(drawn)
      else { return status }
      return row
    case .folder(let drawn):
      guard let folder, !folder.contains(CodexLimitShapes.goalNoteWords), !folder.contains(cutMark),
        drawnForms(ofFolder: folder).contains(where: { ($0 + itemSeparator).hasPrefix(drawn) })
      else { return status }
      return row
    }
  }

  /// What a cut row draws last, up to its cut.
  private enum DrawnTail: Equatable {
    /// Some of the thread's name, or after it of main's label: whatever follows the row's first folder item.
    case name(String)
    /// The folder item, whole or cut, with nothing of a name after it.
    case folder(String)
    /// Neither: the cut falls in the first item, and no folder item shows.
    case neither
  }

  /// Codex's own row is `model · folder · name`; an owner's `tui.status_line` can draw the name right after the folder or the model. The name is whatever follows the
  /// first folder item; with no folder item, whatever follows the first item (review-narrowgoal LOW-A). Where nothing follows the folder item, it is the last thing drawn.
  private static func drawnTail(ofCutRow row: String) -> DrawnTail {
    let items = row.trimmingCharacters(in: .whitespaces).dropLast(cutMark.count).components(separatedBy: itemSeparator)
    let folderAt = items.firstIndex(where: isFolder)
    let anchor = folderAt ?? 0
    let after = anchor + 1 < items.count ? items[(anchor + 1)...].joined(separator: itemSeparator) : ""
    if !after.isEmpty { return .name(after) }
    return folderAt.map { .folder(items[$0]) } ?? .neither
  }

  /// `folder` as Codex's status line draws it (`format_directory_display`, tui/src/status/helpers.rs): `~/…` under the home folder, else the whole path. Both forms count,
  /// with this process's home: Codex's is the pane's, which Corc gives its own.
  private static func drawnForms(ofFolder folder: String) -> [String] {
    var forms = [folder]
    for home in [ProcessInfo.processInfo.environment["HOME"], NSHomeDirectory()].compactMap({ $0 }) where !home.isEmpty {
      if folder == home { forms.append("~") } else if folder.hasPrefix(home + "/") { forms.append("~" + folder.dropFirst(home.count)) }
    }
    return forms
  }

  /// A cut row with its mode note off: on a cut row Codex draws the indicator alone, one column after the cut (`… · Run sleep c… Plan mode`). Exactly that: anything else is left as it is, and holds.
  private static func withoutModeNote(_ row: String) -> String {
    guard let note = modeIndicators.first(where: { row.hasSuffix(cutMark + " " + $0) }) else { return row }
    return String(row.dropLast(note.count + 1))
  }

  /// The status row's own note says Plan mode, which no record says until the next turn (CX8h, F5: Shift-Tab, and a built handoff with no turn since). Only a positive read counts: a hidden cursor, a frame half drawn or a look across a size change says no, and the records' word stands. A `/side` conversation and a V2 sub-agent draw no note. A thread whose own name ends in the same words isn't a note, nor is a folder's (`isFolderNamedLikeANote`).
  public static func showsPlanMode(_ screen: PaneScreen?, threadName: String?) -> Bool {
    guard let screen, screen.isAlternateScreen, !screen.isRedrawing, screen.isCursorVisible, screen.view?.isAcrossResize != true, let status = inputBox(in: screen)?.status else { return false }
    let trimmed = status.trimmingCharacters(in: .whitespaces)
    if modeIndicators.contains(where: { trimmed == $0 + modeKeyHint || trimmed.hasSuffix(" " + $0 + modeKeyHint) }) { return true }
    if let name = ownName(threadName), trimmed.hasSuffix(itemSeparator + name) { return false }
    return modeIndicators.contains { indicator in
      (trimmed == indicator || trimmed.hasSuffix(" " + indicator)) && !isFolderNamedLikeANote(status, row: trimmed, indicator: indicator, view: screen.view)
    }
  }

  /// A row with no thread name yet ends in a folder, and that folder's own name can end in the note's words: `GPT-6-Luna low · …/My Plan mode` (CX8j). One column after a folder item is the one place the two look alike. A cut (`… Plan mode`) or a wider gap is the note. There, what tells them apart is where the row ends: Codex draws the note at the right, its last column `statusInset` from the edge (all 23 rows of `codex/cx8h-plan-mode-screens.txt`, and every width in `codex/cx8j-plan-folder-screens.txt`), and a folder ends where it ends. At the one width where that is the same column it reads as Plan: it holds Continue and says so, the safe direction. With no width to compare, it isn't a positive read.
  private static func isFolderNamedLikeANote(_ status: String, row: String, indicator: String, view: ViewFacts?) -> Bool {
    let before = row.dropLast(indicator.count + 1)
    guard let last = before.last, last != " ", String(last) != cutMark, let item = items(of: row).last, isFolder(item) || item.hasPrefix(cutMark + "/") else { return false }
    return view.map { status.count != $0.columns - statusInset } ?? true
  }

  /// The row holds only a known mode indicator, with its key hint if it has one, and no item: the shape of a
  /// pane so narrow that the status line's left part got no width. A slide-out frame holds the old row's items.
  private static func isModeIndicatorAlone(_ status: String) -> Bool {
    let row = status.trimmingCharacters(in: .whitespaces)
    return modeIndicators.contains { row == $0 || (row.hasPrefix($0 + " (") && row.hasSuffix(")")) }
      && !row.contains(itemSeparator)
  }

  private static func hasItemAfterOwnName(_ status: String, _ threadName: String?) -> Bool {
    endsWithOwnName(items(of: status).dropLast().joined(separator: itemSeparator), threadName)
  }

  /// The status row ends with ` · <threadName>` — the row's tail, so a name holding ` · ` still matches —
  /// alone or with a right-hand note after it that holds no separator and nothing a label holds.
  private static func endsWithOwnName(_ status: String, _ threadName: String?) -> Bool {
    guard let threadName = ownName(threadName) else { return false }
    let row = status.trimmingCharacters(in: .whitespaces)
    let marker = itemSeparator + threadName
    guard let found = row.range(of: marker, options: .backwards) else { return false }
    let note = row[found.upperBound...]
    if note.isEmpty { return true }
    return note.hasPrefix(" ") && !note.contains(itemSeparator) && !note.contains("[") && !note.contains("`")
  }

  /// How long after the owner's last key in a Codex pane its screen doesn't read as the main conversation:
  /// the effort animation's 2.5 s, which starts at Codex's next frame (live: 2 ms to 4 ms after the key, its
  /// last frame 2.53 s after it), and room for a slow first frame.
  public static let keyAnimationSeconds: TimeInterval = 3.5

  /// The verdict's hold for a Codex pane's reading; a pane with no reading holds as `noScreen`. A main reading
  /// holds too within `keyAnimationSeconds` of the owner's last key in the pane (`lastKeyAt`), Deliver Now
  /// included: the key may have started the effort animation, whose fade-in row starts at the inset but is
  /// cut at the width with no `…` — `… · <name> ·` reads as main, and a cut can hide a `/side` or V1 label
  /// (review-cx9 DELTA 4, E3).
  static func hold(for reading: CodexScreenReading?, lastKeyAt: Date?, now: Date) -> InjectionHold? {
    let reading = reading ?? .cannotTell(.noScreen)
    if reading == .mainConversation, let key = lastKeyAt, now.timeIntervalSince(key) < keyAnimationSeconds {
      return .codexScreenUnclear(.keyJustPressed)
    }
    return reading.hold
  }

  /// Codex's input box around the cursor, and the status line under it.
  private struct InputBox {
    let prompt: Character
    /// The prompt row's text, after the prompt.
    let words: String
    /// The box's rows, from the prompt row to the last that holds text: that row after its prompt, the others as drawn. An empty row inside the text stays: every message's frame has one, and a paragraph break makes more (CX8h).
    let rows: [String]
    /// The screen rows of the prompt, and of the last of `rows`.
    let promptRow: Int
    let lastTextRow: Int
    let isSubAgentPlaceholder: Bool
    /// The status line, or the hint row when it holds a label alone; nil when neither shows.
    let status: String?
    /// The status line doesn't start at its inset.
    let isStatusMoving: Bool
  }

  /// The input box the cursor is in, read from the screen's bottom: the hint row is the last row; the
  /// row above it is the status line when it has text, else the input box's empty bottom row. Between
  /// the cursor and the box's empty bottom row there are only input rows, and up from the cursor to the
  /// prompt too — as many as the screen holds: Corc's own inline body can fill it (review-cx9
  /// SHOULD-C). Nil for anything else.
  private static func inputBox(in screen: PaneScreen) -> InputBox? {
    let rows = screen.rows
    guard rows.count >= 3, rows.indices.contains(screen.cursorRow) else { return nil }
    let hint = rows.count - 1
    let hasStatusLine = !rows[hint - 1].isEmpty
    let bottom = hasStatusLine ? hint - 2 : hint - 1
    guard bottom > screen.cursorRow, rows[bottom].isEmpty else { return nil }
    guard rows[(screen.cursorRow + 1)..<bottom].allSatisfy(isInputRow) else { return nil }
    guard let promptRow = promptRow(above: screen.cursorRow, in: rows), let prompt = rows[promptRow].first else {
      return nil
    }
    let words = rows[promptRow].dropFirst(2)
    let drawn = [String(words)] + rows[(promptRow + 1)..<bottom]
    let text = Array(drawn[...(drawn.lastIndex { !$0.isEmpty } ?? 0)])
    let status = hasStatusLine ? rows[hint - 1] : isLabelAlone(rows[hint]) ? rows[hint] : nil
    let isMoving = hasStatusLine && rows[hint - 1].prefix(statusInset + 1).allSatisfy { $0 == " " }
    return InputBox(
      prompt: prompt, words: String(words), rows: text, promptRow: promptRow, lastTextRow: promptRow + text.count - 1, isSubAgentPlaceholder: words.hasPrefix(subAgentPlaceholder), status: status,
      isStatusMoving: isMoving)
  }

  /// The last physical row can continue the status row that inputBox reads, even when the break
  /// lands inside a folder or on either side of an item separator. Only this main-reading filter
  /// uses the joined row: a visible main label is already positive evidence, while a further
  /// conversation label or an unresolved folder continuation withdraws a main reading.
  private static func hasWrappedStatusFooter(_ screen: PaneScreen, threadName: String?, folder: String?) -> Bool {
    let rows = screen.rows
    let inset = String(repeating: " ", count: statusInset)
    guard rows.count >= 2, rows[rows.count - 2].hasPrefix(inset), rows[rows.count - 1].hasPrefix(inset) else { return false }
    let status = rows[rows.count - 2]
    guard items(of: status).contains(where: isFolder) else { return false }
    let continuation = String(rows[rows.count - 1].dropFirst(statusInset))
    let hint = continuation.trimmingCharacters(in: .whitespaces)
    // A separator on the next row means even "Main [default]" may be the thread's title before its real label.
    if agentLabel(in: status, threadName: threadName) == .main, !hint.hasPrefix("· ") { return false }
    // A right-aligned warning count can be the only hint while the owner or Corc has text in the box.
    if hint.hasPrefix(CodexLimitShapes.warningMark),
      hint.range(of: #"^⚠ [0-9]+ warnings? · f2 to view$"#, options: .regularExpression) != nil { return false }
    guard !hint.isEmpty,
      !hint.hasPrefix(sideHint), !hint.contains(queueHint),
      !hint.hasPrefix("←"), !hint.hasPrefix("?"), !hint.hasPrefix("esc ")
    else { return false }

    let joined = status + (status.hasSuffix("·") ? " " : "") + continuation
    let all = items(of: joined)
    guard let shownFolder = all.first(where: isFolder) else { return false }
    let label = agentLabel(in: joined, threadName: threadName)
    if label == .main { return false }
    // A title may itself read "Agent" or a role. It takes a further item after that title
    // (or a label that is plainly not the title) to identify a second conversation.
    // Older Codex versions also use bare agent nicknames. Any extra item after the known
    // title leaves the conversation uncertain unless the explicit main label above settled it.
    if hasItemAfterOwnName(joined, threadName) { return true }
    if case .subAgent = label, !endsWithOwnName(joined, threadName) { return true }
    if let folder, !drawnForms(ofFolder: folder).contains(shownFolder) { return false }

    // A split folder with a known title is a status continuation even if the label is absent.
    // Its final row is not enough to prove the conversation when the status already wrapped.
    let last = items(of: status).last ?? ""
    return isFolder(last) && continuation.contains(itemSeparator) && endsWithOwnName(joined, threadName)
  }

  /// The prompt row at or above `cursorRow`, over input rows only.
  static func promptRow(above cursorRow: Int, in rows: [String]) -> Int? {
    for row in stride(from: cursorRow, through: 0, by: -1) {
      if isPromptRow(rows[row]) { return row }
      guard isInputRow(rows[row]) else { return nil }
    }
    return nil
  }

  private static func isPromptRow(_ text: String) -> Bool {
    guard let first = text.first, inputPrompts.contains(first) || first == shellPrompt else { return false }
    return text.count == 1 || text.dropFirst().first == " "
  }

  /// An input row that is not the prompt's: empty, or text that starts at the box's third column.
  private static func isInputRow(_ text: String) -> Bool {
    text.isEmpty || text.hasPrefix("  ")
  }

  /// A hint row that holds a label alone (`tui.status_line = []`, the input box idle).
  private static func isLabelAlone(_ text: String) -> Bool {
    let item = text.trimmingCharacters(in: .whitespaces)
    return !item.isEmpty && !item.contains(itemSeparator) && agentLabel(in: item, threadName: nil) != .none
  }

  private static func items(of status: String) -> [String] {
    status.trimmingCharacters(in: .whitespaces).components(separatedBy: itemSeparator)
  }

  /// A folder item of the status line (`current-dir`): an absolute path or one from the home folder.
  private static func isFolder(_ item: String) -> Bool {
    item.hasPrefix("/") || item.hasPrefix("~")
  }

  /// `item` is `text`, alone or with a right-hand note one column or more after it (`footer.rs:110`).
  private static func isItem(_ item: String, _ text: String) -> Bool {
    item == text || item.hasPrefix(text + " ")
  }

  /// `item` is this thread's own name (`thread-name`), as Codex's session index has it.
  private static func isName(_ item: String, _ threadName: String?) -> Bool {
    guard let threadName = ownName(threadName) else { return false }
    return isItem(item, threadName)
  }

  /// The thread's name as Codex shows it: trimmed (`chatwidget.rs:186-189`), nil when that leaves none
  /// (review-cx9 LOW-B).
  private static func ownName(_ threadName: String?) -> String? {
    guard let name = threadName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
    return name
  }

  private enum AgentLabel: Equatable {
    case main
    case subAgent(String)
    case none
  }

  /// The conversation label in a status row. A sub-agent's label anywhere wins (fail closed); the main
  /// one counts only as the LAST item, where Codex puts the label (`footer.rs:840-848`), so a thread name
  /// that reads `Main [default]` can't fake it (review-cx9 SHOULD-B). A folder is never a label, whatever
  /// brackets its name holds; nor is this thread's own name before the last item.
  private static func agentLabel(in status: String, threadName: String?) -> AgentLabel {
    let all = items(of: status)
    for (index, item) in all.enumerated() where !isFolder(item) {
      if index < all.count - 1, isName(item, threadName) { continue }
      if item.hasPrefix("`"), let close = item.dropFirst().firstIndex(of: "`") {
        return .subAgent(String(item[...close]))
      }
      if isItem(item, "Agent") { return .subAgent("Agent") }
      if let role = roleLabel(item), role != mainLabel { return .subAgent(role) }
    }
    return all.last.map { isItem($0, mainLabel) } == true ? .main : .none
  }

  /// `name [role]` or `[role]` at the start of an item, up to its first `]`.
  private static func roleLabel(_ item: String) -> String? {
    guard let open = item.firstIndex(of: "["), let close = item[open...].firstIndex(of: "]") else { return nil }
    let name = item[..<open]
    let role = item[item.index(after: open)..<close]
    guard !role.isEmpty, !role.contains("["), !name.contains("]"), name.isEmpty || name.hasSuffix(" ") else {
      return nil
    }
    return String(item[...close])
  }
}
