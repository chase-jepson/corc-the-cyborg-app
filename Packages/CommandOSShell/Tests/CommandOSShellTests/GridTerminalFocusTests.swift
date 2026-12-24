import AppKit
import XCTest

@testable import CommandOSShell

/// lane-hosthop (2026-10-02): SwiftUI builds a new host for the grid's focused cell whenever the grid's
/// structure changes (scroll mode, Grid ↔ Single, maximize, a banner). A rebuilt host keeps focus its
/// terminal had and never takes it; the user choosing a pane, or the grid's focus moving to it, does.
/// Off-screen windows that are never shown. Each rebuild runs in both orders SwiftUI may use: the old
/// host leaves first, or the new host takes the terminal while the old one is still in the window.
@MainActor
final class GridTerminalFocusTests: XCTestCase {
  private var window: NSWindow!
  private var other: NSWindow!
  /// Where the grid's cells are.
  private var cells: NSView!
  private var editor: NSTextView!
  private var terminal: Terminal!
  private var host: Host!
  private var rule: GridTerminalFocus!
  private var claim: NewPaneFocus?
  private let paneID = UUID()
  private let otherPaneID = UUID()

  /// A stand-in for SwiftTerm's view.
  final class Terminal: NSView {
    override var acceptsFirstResponder: Bool { true }
  }

  /// The App's `PaneHostView`, as far as focus goes: it tells the rule before its terminal leaves it,
  /// and before it leaves the window. The App shows the terminal after each update (`show`).
  final class Host: NSView {
    let rule: GridTerminalFocus
    weak var terminal: NSView?

    init(rule: GridTerminalFocus) {
      self.rule = rule
      super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    }

    required init?(coder: NSCoder) { nil }

    func embed(_ view: NSView) {
      terminal = view
      guard view.superview !== self else { return }
      rule.terminalWillLeave(view)
      view.removeFromSuperview()
      addSubview(view)
    }

    func releaseTerminal() {
      guard let terminal, terminal.superview === self else { return }
      rule.terminalWillLeave(terminal)
      terminal.removeFromSuperview()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow !== window, let terminal, terminal.superview === self {
        rule.terminalWillLeave(terminal)
      }
    }
  }

  /// How SwiftUI replaces a cell's host.
  enum Rebuild: CaseIterable {
    /// The old host leaves the window and is torn down, then the new one is built.
    case oldHostLeavesFirst
    /// The new host is built and takes the terminal while the old one is still in the window.
    case newHostTakesFirst
  }

  /// The grid's focused cell, before the user chooses again.
  private var focusedCell: GridTerminalFocus.Request { .init(paneID: paneID, choice: 0) }

  override func setUp() async throws {
    try await super.setUp()
    _ = NSApplication.shared
    window = Self.offScreenWindow()
    other = Self.offScreenWindow()
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    window.contentView = content
    cells = NSView(frame: NSRect(x: 0, y: 300, width: 800, height: 300))
    content.addSubview(cells)
    editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    content.addSubview(editor)
    rule = GridTerminalFocus()
    terminal = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    host = Host(rule: rule)
    host.embed(terminal)
    cells.addSubview(host)
    // The cell was focused as the grid was built: its terminal took focus.
    XCTAssertTrue(rule.show(terminal, request: focusedCell, claim: nil))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  override func tearDown() async throws {
    claim?.cancel()
    claim = nil
    window.close()
    other.close()
    window = nil
    other = nil
    try await super.tearDown()
  }

  private static func offScreenWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    return window
  }

  /// The user clicked into the file.
  private func typeInTheEditor() {
    XCTAssertTrue(window.makeFirstResponder(editor))
  }

  /// SwiftUI replaces `old`'s cell with a new host, in `cells` (another window's, for a sheet), and
  /// shows the terminal there after the update. Returns the new host and what `show` said.
  @discardableResult
  private func rebuild(
    _ old: Host, _ order: Rebuild, into cells: NSView? = nil, request: GridTerminalFocus.Request?
  ) -> (host: Host, tookFocus: Bool) {
    let cells = cells ?? self.cells!
    let terminal = old.terminal!
    let new = Host(rule: old.rule)
    switch order {
    case .oldHostLeavesFirst:
      old.removeFromSuperview()
      old.releaseTerminal()
      new.embed(terminal)
      cells.addSubview(new)
    case .newHostTakesFirst:
      new.embed(terminal)
      cells.addSubview(new)
      old.removeFromSuperview()
      old.releaseTerminal()
    }
    return (new, new.rule.show(terminal, request: request, claim: nil))
  }

  // MARK: - A rebuild never takes focus

  /// Closing the last tab folds the editor and the grid grows out of scroll mode; opening the first
  /// file shrinks it into scroll mode (R1). Neither hands typing to the session.
  func testARebuiltFocusedCellLeavesTypingInTheEditor() {
    for order in Rebuild.allCases {
      typeInTheEditor()

      let rebuilt = rebuild(host, order, request: focusedCell)

      XCTAssertFalse(rebuilt.tookFocus, "\(order)")
      XCTAssertTrue(window.firstResponder === editor, "\(order): the rebuilt cell took typing")
      host = rebuilt.host
    }
  }

  /// Closing the last tab can leave focus on the window itself ("it stays where it is"): the rebuild as
  /// the grid grows leaves it there too. Typing never goes to a session it was not in.
  func testARebuildWhileFocusIsOnTheWindowLeavesItThere() {
    for order in Rebuild.allCases {
      window.makeFirstResponder(nil)
      XCTAssertTrue(window.firstResponder === window)

      let rebuilt = rebuild(host, order, request: focusedCell)

      XCTAssertFalse(rebuilt.tookFocus, "\(order)")
      XCTAssertTrue(window.firstResponder === window, "\(order): the rebuilt cell took typing")
      host = rebuilt.host
    }
  }

  /// Grid ↔ Single or maximize while typing in the session: the typing stays in the session.
  func testARebuiltFocusedCellKeepsFocusItsTerminalHad() {
    for order in Rebuild.allCases {
      XCTAssertTrue(window.firstResponder === terminal)

      let rebuilt = rebuild(host, order, request: focusedCell)

      XCTAssertTrue(rebuilt.tookFocus, "\(order)")
      XCTAssertTrue(window.firstResponder === terminal, "\(order): typing was left on the window")
      host = rebuilt.host
    }
  }

  /// A kept focus is kept once (review-hosthop R1). After the keep the user goes to the file, then
  /// closing the last tab leaves focus on the window: the next status tick must not hand typing to the
  /// session.
  func testAKeptFocusIsKeptOnlyOnce() {
    host = rebuild(host, .oldHostLeavesFirst, request: focusedCell).host
    XCTAssertTrue(window.firstResponder === terminal)
    typeInTheEditor()
    window.makeFirstResponder(nil)
    XCTAssertTrue(window.firstResponder === window)

    XCTAssertFalse(rule.show(terminal, request: focusedCell, claim: nil), "a status tick took typing")
    XCTAssertTrue(window.firstResponder === window)
  }

  /// SwiftUI may build the new host before it is in the window: it keeps focus once it lands there.
  func testANewHostNotYetInTheWindowKeepsFocusOnceThere() {
    let new = Host(rule: rule)
    host.removeFromSuperview()
    host.releaseTerminal()
    new.embed(terminal)

    XCTAssertFalse(rule.show(terminal, request: focusedCell, claim: nil))

    cells.addSubview(new)
    XCTAssertTrue(rule.show(terminal, request: focusedCell, claim: nil))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  /// Something took focus between the old host leaving and the new one showing (a sheet's commit handing
  /// it to the file): it keeps it.
  func testFocusTakenDuringARebuildStaysTaken() {
    host.removeFromSuperview()
    host.releaseTerminal()
    typeInTheEditor()
    let new = Host(rule: rule)
    new.embed(terminal)
    cells.addSubview(new)

    XCTAssertFalse(rule.show(terminal, request: focusedCell, claim: nil))
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// Single mode hid the pane while the user went on (⌘2, then closing the last tab left focus on the
  /// window): back in Grid mode, its unfocused cell does not take back the focus it had then.
  func testAPaneShownAgainUnfocusedDoesNotTakeBackOldFocus() {
    host.removeFromSuperview()
    host.releaseTerminal()
    let second = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    let secondHost = Host(rule: rule)
    secondHost.embed(second)
    cells.addSubview(secondHost)
    XCTAssertTrue(rule.show(second, request: .init(paneID: otherPaneID, choice: 1), claim: nil))
    window.makeFirstResponder(nil)
    XCTAssertTrue(window.firstResponder === window)

    let new = Host(rule: rule)
    new.embed(terminal)
    cells.addSubview(new)

    XCTAssertFalse(rule.show(terminal, request: nil, claim: nil))
    XCTAssertTrue(window.firstResponder === window, "an unfocused session took typing")
  }

  /// Focus is kept only in the window the terminal had it in: moved into another window, it takes none
  /// there, even where that window's focus is lost.
  func testFocusIsKeptOnlyInTheWindowItWasIn() {
    let otherCells = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    other.contentView = otherCells
    other.makeFirstResponder(nil)

    rebuild(host, .newHostTakesFirst, into: otherCells, request: focusedCell)

    XCTAssertTrue(other.firstResponder === other)
  }

  /// Closing a window deallocates it with the focused terminal's host still in it: the host leaves the
  /// window during the deallocation. The rule must not hold on to that window (a weak reference to a
  /// window being deallocated crashes the app).
  func testAWindowDeallocatedWithAFocusedTerminalIsSafe() {
    autoreleasepool {
      var closing: NSWindow? = Self.offScreenWindow()
      let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
      closing?.contentView = content
      let closingHost = Host(rule: rule)
      closingHost.embed(Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300)))
      content.addSubview(closingHost)
      XCTAssertTrue(closing?.makeFirstResponder(closingHost.terminal) == true)
      closing?.close()
      closing = nil
    }

    typeInTheEditor()
    XCTAssertTrue(rule.show(terminal, request: .init(paneID: paneID, choice: 1), claim: nil))
  }

  // MARK: - A choice or a focus move takes focus

  /// ⌘1–9, a click on the pane's header, Go to: the user chose the pane that is already focused, so
  /// typing goes to it — once; a rebuild after that leaves typing where the user puts it.
  func testChoosingTheFocusedPaneAgainTakesFocus() {
    typeInTheEditor()
    let chosen = GridTerminalFocus.Request(paneID: paneID, choice: 1)

    XCTAssertTrue(rule.show(terminal, request: chosen, claim: nil))
    XCTAssertTrue(window.firstResponder === terminal, "the chosen pane did not take typing")

    typeInTheEditor()
    for order in Rebuild.allCases {
      host = rebuild(host, order, request: chosen).host
      XCTAssertTrue(window.firstResponder === editor, "\(order)")
    }
  }

  /// A click on another pane, or the grid's focus moving to the next pane as the focused one closes:
  /// its terminal takes typing, once.
  func testFocusMovingToAnotherPaneTakesFocusOnce() {
    typeInTheEditor()
    let second = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    let secondHost = Host(rule: rule)
    secondHost.embed(second)
    cells.addSubview(secondHost)
    XCTAssertFalse(rule.show(second, request: nil, claim: nil), "an unfocused cell took typing")
    XCTAssertTrue(window.firstResponder === editor)
    let moved = GridTerminalFocus.Request(paneID: otherPaneID, choice: 0)

    XCTAssertTrue(rule.show(second, request: moved, claim: nil))
    XCTAssertTrue(window.firstResponder === second)

    typeInTheEditor()
    rebuild(secondHost, .oldHostLeavesFirst, request: moved)
    XCTAssertTrue(window.firstResponder === editor)
  }

  /// Outside a grid (the Agents sheet) each host has its own rule: its terminal takes focus as the host
  /// first shows it.
  func testAHostsOwnRuleTakesFocusAsItFirstShowsTheTerminal() {
    typeInTheEditor()
    let own = GridTerminalFocus()

    XCTAssertTrue(own.show(terminal, request: .init(paneID: paneID), claim: nil))
    XCTAssertTrue(window.firstResponder === terminal)
  }

  // MARK: - The app moving the grid's focus on its own

  /// The next pane's terminal and its host, in the grid but unfocused.
  private func secondCell() -> Terminal {
    let second = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    let secondHost = Host(rule: rule)
    secondHost.embed(second)
    cells.addSubview(secondHost)
    XCTAssertFalse(rule.show(second, request: nil, claim: nil))
    return second
  }

  /// The focused pane goes — its own ×, Stop in the Agents sheet, or pruned — while the user types in
  /// the file: only the border moves to the next pane. Typing stays in the file (review INFO-7).
  func testThePaneGoingWhileTypingInTheFileMovesOnlyTheBorder() {
    let second = secondCell()
    typeInTheEditor()
    let move = rule.beginAppMove(from: paneID, terminal: terminal)
    host.removeFromSuperview()
    host.releaseTerminal()
    let next = GridTerminalFocus.Request(paneID: otherPaneID)

    rule.finish(move, at: next)

    XCTAssertFalse(rule.show(second, request: next, claim: nil))
    XCTAssertTrue(window.firstResponder === editor, "the next pane took typing from the file")
  }

  /// Closing the last tab left focus on the window, then the user closes the focused pane with its ×:
  /// nothing had typing, so the next pane takes it (corc, review "a") — keys would drop until a click.
  func testThePaneGoingWhileNothingHasTypingGivesTheNextPaneTyping() {
    let second = secondCell()
    window.makeFirstResponder(nil)
    let move = rule.beginAppMove(from: paneID, terminal: terminal)
    host.removeFromSuperview()
    host.releaseTerminal()
    let next = GridTerminalFocus.Request(paneID: otherPaneID)

    rule.finish(move, at: next)

    XCTAssertTrue(rule.show(second, request: next, claim: nil))
    XCTAssertTrue(window.firstResponder === second, "keys would drop until a click")
  }

  /// The border-only move is decided once: a later status tick, after the user left focus on the window,
  /// does not hand typing to the pane.
  func testABorderOnlyMoveIsDecidedOnce() {
    let second = secondCell()
    typeInTheEditor()
    let move = rule.beginAppMove(from: paneID, terminal: terminal)
    host.removeFromSuperview()
    host.releaseTerminal()
    let next = GridTerminalFocus.Request(paneID: otherPaneID)
    rule.finish(move, at: next)
    XCTAssertFalse(rule.show(second, request: next, claim: nil))
    window.makeFirstResponder(nil)

    XCTAssertFalse(rule.show(second, request: next, claim: nil), "a status tick took typing")
    XCTAssertTrue(window.firstResponder === window)
  }

  /// The user closes the pane they were typing in (or it goes while they type in it): typing follows to
  /// the next pane, as before.
  func testTypingFollowsFromThePaneThatWent() {
    let second = secondCell()
    XCTAssertTrue(window.firstResponder === terminal)
    let move = rule.beginAppMove(from: paneID, terminal: terminal)
    host.removeFromSuperview()
    host.releaseTerminal()
    let next = GridTerminalFocus.Request(paneID: otherPaneID)

    rule.finish(move, at: next)

    XCTAssertTrue(rule.show(second, request: next, claim: nil))
    XCTAssertTrue(window.firstResponder === second, "typing was left on the window")
  }

  /// Typing follows from the pane that went whatever order its terminal goes in: still in its cell, with
  /// typing, as the next pane shows, it does not count as a view that has typing.
  func testTypingFollowsWhileTheOldTerminalIsStillGoing() {
    let second = secondCell()
    XCTAssertTrue(window.firstResponder === terminal)
    let move = rule.beginAppMove(from: paneID, terminal: terminal)
    let next = GridTerminalFocus.Request(paneID: otherPaneID)

    rule.finish(move, at: next)

    XCTAssertTrue(rule.show(second, request: next, claim: nil))
    XCTAssertTrue(window.firstResponder === second, "typing stayed in the pane that went")
  }

  /// The user types in the Agents sheet's own terminal for the grid's focused pane, then stops that pane
  /// from the sheet: typing was in the sheet's window, not the grid's. Only the border moves in the
  /// workspace window, where typing stays in the file.
  func testTypingInTheSheetsTerminalIsNotTypingInTheGrid() {
    let second = secondCell()
    typeInTheEditor()
    let sheetContent = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    other.contentView = sheetContent
    let sheetHost = Host(rule: GridTerminalFocus())
    sheetHost.embed(terminal)
    sheetContent.addSubview(sheetHost)
    XCTAssertTrue(other.makeFirstResponder(terminal))
    let move = rule.beginAppMove(from: paneID, terminal: terminal)
    sheetHost.removeFromSuperview()
    sheetHost.releaseTerminal()
    let next = GridTerminalFocus.Request(paneID: otherPaneID)

    rule.finish(move, at: next)

    XCTAssertFalse(rule.show(second, request: next, claim: nil))
    XCTAssertTrue(window.firstResponder === editor, "typing in the sheet counted as typing in the grid")
  }

  /// A pane launched from the Agents sheet, or elsewhere, lands in an empty grid: it gets the border,
  /// not the typing.
  func testTheFirstPaneOfAnEmptyGridGetsOnlyTheBorder() {
    let empty = GridTerminalFocus()
    typeInTheEditor()
    let move = empty.beginAppMove(from: nil, terminal: nil)
    let first = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    let firstHost = Host(rule: empty)
    firstHost.embed(first)
    cells.addSubview(firstHost)
    let request = GridTerminalFocus.Request(paneID: otherPaneID)

    empty.finish(move, at: request)

    XCTAssertFalse(empty.show(first, request: request, claim: nil))
    XCTAssertTrue(window.firstResponder === editor, "the new pane took typing from the file")
  }

  /// The first pane lands in an empty grid while nothing has typing: it takes it.
  func testTheFirstPaneOfAnEmptyGridTakesTypingWhenNothingHasIt() {
    let empty = GridTerminalFocus()
    window.makeFirstResponder(nil)
    let move = empty.beginAppMove(from: nil, terminal: nil)
    let first = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    let firstHost = Host(rule: empty)
    firstHost.embed(first)
    cells.addSubview(firstHost)
    let request = GridTerminalFocus.Request(paneID: otherPaneID)

    empty.finish(move, at: request)

    XCTAssertTrue(empty.show(first, request: request, claim: nil))
    XCTAssertTrue(window.firstResponder === first)
  }

  /// After a border-only move, the user choosing the pane still sends typing to it.
  func testChoosingThePaneAfterABorderOnlyMoveTakesTyping() {
    let second = secondCell()
    typeInTheEditor()
    let move = rule.beginAppMove(from: paneID, terminal: terminal)
    host.removeFromSuperview()
    host.releaseTerminal()
    rule.finish(move, at: .init(paneID: otherPaneID))
    XCTAssertFalse(rule.show(second, request: .init(paneID: otherPaneID), claim: nil))

    XCTAssertTrue(rule.show(second, request: .init(paneID: otherPaneID, choice: 1), claim: nil))
    XCTAssertTrue(window.firstResponder === second)
  }

  /// A refresh that leaves the focus where it was (another pane went) between the user's choice and its
  /// cell's update does not use up the choice: the chosen terminal still takes typing.
  func testAMoveThatLeavesTheFocusKeepsAChoiceNotShownYet() {
    typeInTheEditor()
    let chosen = GridTerminalFocus.Request(paneID: paneID, choice: 1)
    let move = rule.beginAppMove(from: paneID, terminal: terminal)

    rule.finish(move, at: chosen)

    XCTAssertTrue(rule.show(terminal, request: chosen, claim: nil))
    XCTAssertTrue(window.firstResponder === terminal, "the choice was used up")
  }

  // MARK: - A new pane's claim decides

  /// R2: a pane just started takes focus through its claim.
  func testAClaimTakesFocus() {
    typeInTheEditor()
    claim = NewPaneFocus()
    let started = GridTerminalFocus.Request(paneID: otherPaneID)
    let second = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    cells.addSubview(second)

    XCTAssertTrue(rule.show(second, request: started, claim: claim))
    XCTAssertTrue(window.firstResponder === second)
  }

  /// The user moved on before the new pane was there: its claim keeps focus where it is, and the cell
  /// never takes focus on its own after, even once the grid lets the claim go.
  func testAfterAClaimTheCellNeverTakesFocusOnItsOwn() {
    typeInTheEditor()
    claim = NewPaneFocus()
    claim?.cancel()
    let started = GridTerminalFocus.Request(paneID: otherPaneID)
    let second = Terminal(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
    cells.addSubview(second)

    XCTAssertFalse(rule.show(second, request: started, claim: claim))
    XCTAssertFalse(rule.show(second, request: started, claim: nil))
    XCTAssertTrue(window.firstResponder === editor, "the new pane took typing after the user moved on")
  }

  /// A claim that is over but that the grid still keeps (it lets go on its next 1 s refresh) does not
  /// stop a rebuilt host keeping focus its terminal had (review-hosthop R4).
  func testARebuildKeepsFocusWhileAnOverClaimIsStillKept() {
    claim = NewPaneFocus()
    claim?.cancel()
    XCTAssertTrue(window.firstResponder === terminal)
    let new = Host(rule: rule)
    host.removeFromSuperview()
    host.releaseTerminal()
    new.embed(terminal)
    cells.addSubview(new)

    XCTAssertTrue(rule.show(terminal, request: focusedCell, claim: claim))
    XCTAssertTrue(window.firstResponder === terminal, "typing was left on the window")
  }
}
