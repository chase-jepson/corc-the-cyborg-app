import AppKit
import Observation
import SettingsCore
import SwiftTerm
import ThemeCore
import XCTest

@testable import TerminalTheming

/// Settings ▸ Terminal against real SwiftTerm 1.18.0 views in off-screen windows (settings plan SH2,
/// A6/A7): what a new pane starts with, what a live pane changes, and the SIGWINCH guard — nothing but
/// a font change ever resizes a terminal. A resize is counted where SwiftTerm reports it
/// (`sizeChanged`), which is what the app's coordinator turns into the child's SIGWINCH.
@MainActor
final class TerminalPreferencesTests: XCTestCase {
  private struct Cells: Equatable {
    let columns: Int
    let rows: Int
  }

  private final class Capture: NSObject, TerminalViewDelegate {
    var sizes: [Cells] = []
    /// What the view sent back to the program: its answers to queries.
    var sent = Data()
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
      sizes.append(Cells(columns: newCols, rows: newRows))
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
  }

  /// Set from an observation's `onChange`, which is `@Sendable`.
  private final class Flag: @unchecked Sendable {
    var isSet = false
  }

  private var suite: TestDefaults?
  private var defaults: UserDefaults!
  private var windows: [NSWindow] = []
  private var liveViews: [TerminalView] = []
  private var captures: [Capture] = []

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("TerminalPreferencesTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    for window in windows { window.close() }
    windows = []
    liveViews = []
    captures = []
    suite?.remove()
    defaults = nil
    try await super.tearDown()
  }

  /// With this Mac's fonts, or with `font` in place of them.
  private func preferences(
    _ settings: SettingsStore, font: (@MainActor (TerminalFontSetting, CGFloat) -> NSFont)? = nil
  ) -> TerminalPreferences {
    let preferences: TerminalPreferences
    if let font {
      preferences = TerminalPreferences(settings: settings, minimumColumns: 8, minimumRows: 2, resolveFont: font)
    } else {
      preferences = TerminalPreferences(settings: settings, minimumColumns: 8, minimumRows: 2)
    }
    preferences.follow(liveViews: { [unowned self] in liveViews })
    return preferences
  }

  /// A pane's view as the app makes it, laid out at a pane's size in its own off-screen window, with a
  /// delegate that counts resizes from here on.
  @discardableResult
  private func addLivePane(_ preferences: TerminalPreferences, width: CGFloat = 480) -> (TerminalView, Capture) {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: width, height: 240)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    windows.append(window)
    let view = preferences.makeTerminalView()
    window.contentView?.addSubview(view)
    view.frame = frame
    view.layoutSubtreeIfNeeded()
    let capture = Capture()
    view.terminalDelegate = capture
    liveViews.append(view)
    captures.append(capture)
    return (view, capture)
  }

  /// The view's answers to `query`, as the program reading them gets them.
  private func answers(of view: TerminalView, _ capture: Capture, to query: String) -> String {
    capture.sent = Data()
    view.feed(text: query)
    return String(decoding: capture.sent, as: UTF8.self)
  }

  private func cells(of view: TerminalView) -> Cells {
    Cells(columns: view.getTerminal().cols, rows: view.getTerminal().rows)
  }

  private static func menlo(_ setting: TerminalFontSetting, _ size: CGFloat) -> NSFont {
    NSFont(name: "Menlo-Regular", size: size)!
  }

  // MARK: New panes

  func testAnUntouchedSuiteGivesTodaysPaneWithTheLargerScrollback() {
    let view = preferences(SettingsStore(defaults: defaults)).makeTerminalView()

    XCTAssertEqual(view.font.pointSize, NSFont.systemFontSize, "13 pt, SwiftTerm's size before Settings")
    XCTAssertEqual(view.getTerminal().options.scrollback, 10_000, "P3/A6: up from SwiftTerm's 500")
    XCTAssertTrue(view.optionAsMetaKey, "Option is Meta (owner ruling 2026-09-29)")
  }

  func testANewPaneStartsWithTheTerminalSettingsOfTheMomentItIsMade() {
    let settings = SettingsStore(defaults: defaults)
    let preferences = preferences(settings, font: Self.menlo)
    settings.terminalFontSize = 16
    settings.terminalScrollbackLines = 20_000
    settings.terminalOptionKey = .compose

    let view = preferences.makeTerminalView()

    XCTAssertEqual(view.font.fontName, "Menlo-Regular")
    XCTAssertEqual(view.font.pointSize, 16)
    XCTAssertEqual(view.getTerminal().options.scrollback, 20_000)
    XCTAssertFalse(view.optionAsMetaKey)
  }

  // MARK: The SIGWINCH guard (A7)

  /// Every other setting, a reset, and a theme switch: no live pane resizes, and the pane font and its
  /// cell (which size the grid's rows) do not even notify their observers.
  func testNoSettingButTheFontAndNoThemeSwitchEverResizesALivePane() {
    let settings = SettingsStore(defaults: defaults)
    let preferences = preferences(settings)
    let (first, _) = addLivePane(preferences)
    let (second, _) = addLivePane(preferences)
    let before = [cells(of: first), cells(of: second)]
    let metricsChanged = Flag()
    withObservationTracking {
      _ = preferences.font
      _ = preferences.cellSize
    } onChange: {
      metricsChanged.isSet = true
    }

    settings.launchKind = .agent
    settings.setShellProgram("fish")
    settings.appTheme = .claudeDark
    settings.defaultProvider = .codex
    settings.setModel("sonnet", for: .claude)
    settings.setModel("gpt-6-sol-mini", for: .codex)
    settings.terminalScrollbackLines = 30_000
    settings.terminalOptionKey = .compose
    settings.editorFontSize = 20
    settings.editorTheme = .dark
    settings.editorWrapsLines = false
    settings.editorShowsLineNumbers = false
    settings.waitingAlertsEnabled = false
    for view in liveViews {
      TerminalThemeApplier.apply(.claudeDark, to: view, defaults: .capture())
    }
    settings.reset()

    XCTAssertEqual(captures.map(\.sizes), [[], []], "an unrelated change resized a pane (a SIGWINCH)")
    XCTAssertEqual([cells(of: first), cells(of: second)], before)
    XCTAssertFalse(metricsChanged.isSet, "the pane font or cell notified over an unrelated change")
  }

  /// Picking the family Automatic already uses changes nothing on screen, so it must not resize either:
  /// SwiftTerm's font setter resizes (and soft-resets) even for the font the view already has.
  func testAFontSettingThatResolvesToTheSameFontLeavesLivePanesAlone() {
    let settings = SettingsStore(defaults: defaults)
    let preferences = preferences(settings, font: Self.menlo)
    let (view, capture) = addLivePane(preferences)

    settings.terminalFont = .family("Menlo")

    XCTAssertEqual(capture.sizes, [])
    XCTAssertEqual(view.font.fontName, "Menlo-Regular")
  }

  // MARK: Live font changes

  /// A size change reaches every live pane, and each ends at the size a frame change would give it
  /// (the scroller's room left out), so the child hears one final size — a later layout pass finds
  /// nothing new to send.
  func testAFontSizeChangeResizesEveryLivePaneToItsFinalSize() {
    let settings = SettingsStore(defaults: defaults)
    let preferences = preferences(settings)
    let (first, firstCapture) = addLivePane(preferences)
    let (second, secondCapture) = addLivePane(preferences)
    let before = cells(of: first)
    let cellBefore = preferences.cellSize

    settings.terminalFontSize = 18

    for (view, capture) in [(first, firstCapture), (second, secondCapture)] {
      XCTAssertEqual(view.font.pointSize, 18)
      XCTAssertEqual(capture.sizes, [cells(of: view)], "one resize, to the size the view has")
      let heard = capture.sizes.count
      view.setFrameSize(view.frame.size)
      XCTAssertEqual(capture.sizes.count, heard, "the next layout pass resized the pane again")
    }
    XCTAssertLessThan(cells(of: first).columns, before.columns)
    XCTAssertLessThan(cells(of: first).rows, before.rows)
    XCTAssertGreaterThan(preferences.cellSize.height, cellBefore.height)
    XCTAssertEqual(preferences.cellSize, TerminalFontResolver.cellSize(of: first.font))
  }

  /// SwiftTerm's font setter soft-resets a terminal that has a frame (DECSTR). A running program would
  /// lose what it set: a hidden cursor would show inside Claude, Codex or vim; autowrap would come back
  /// on; the keypad and cursor keys would turn normal; its saved cursor and the colors it set would go.
  /// A font change keeps every one of them, and resizes once.
  func testAFontChangeKeepsWhatTheProgramSetInTheTerminal() {
    let settings = SettingsStore(defaults: defaults)
    let preferences = preferences(settings)
    let (view, capture) = addLivePane(preferences)
    // As a full-screen program would: cursor keys and keypad in application mode, autowrap off,
    // reverse wrap and insert mode on, cursor hidden, mouse and bracketed paste on, a saved cursor, and
    // its own color 1.
    view.feed(text: "\u{1B}[?1h\u{1B}=\u{1B}[?7l\u{1B}[?45h\u{1B}[4h\u{1B}[?25l\u{1B}[?1000h\u{1B}[?2004h")
    view.feed(text: "\u{1B}[3;5H\u{1B}7\u{1B}[1;1H\u{1B}]4;1;rgb:12/34/56\u{7}")
    let modes = ["?1", "?66", "?7", "?45", "4", "?25", "?1000", "?2004"].map { "\u{1B}[\($0)$p" }.joined()
    let colorQuery = "\u{1B}]4;1;?\u{7}"
    let modesBefore = answers(of: view, capture, to: modes)
    let colorBefore = answers(of: view, capture, to: colorQuery)
    XCTAssertTrue(modesBefore.contains("[?25;2$y"), "precondition: the cursor is hidden — \(modesBefore)")
    XCTAssertTrue(modesBefore.contains("[?7;2$y"), "precondition: autowrap is off — \(modesBefore)")
    XCTAssertTrue(colorBefore.contains("1212/3434/5656"), "precondition: color 1 is the program's — \(colorBefore)")
    capture.sizes = []

    settings.terminalFontSize = 16

    XCTAssertEqual(answers(of: view, capture, to: modes), modesBefore)
    XCTAssertEqual(answers(of: view, capture, to: colorQuery), colorBefore)
    view.feed(text: "\u{1B}8")
    let cursor = view.getTerminal().getCursorLocation()
    XCTAssertEqual([cursor.x, cursor.y], [4, 2], "ESC 8 goes back to the saved cursor")
    XCTAssertEqual(capture.sizes, [cells(of: view)], "one resize")
  }

  /// The largest font in a narrow pane: SwiftTerm would squeeze the view under the smallest usable size
  /// (a 110 pt pane went from 11 to 6 columns at 24 pt). The child never hears that size, so it would
  /// draw for 11 columns into 6, and the buffer would re-wrap at 6. The view keeps the smallest usable
  /// size instead — its host clips the rest, as it does for a squeezed pane — until the host has room.
  func testALargeFontNeverShrinksALivePaneBelowItsSmallestUsableSize() {
    let settings = SettingsStore(defaults: defaults)
    let preferences = preferences(settings)
    let (view, capture) = addLivePane(preferences, width: 110)
    XCTAssertGreaterThanOrEqual(cells(of: view).columns, 8, "precondition: usable at 13 pt")

    settings.terminalFontSize = 24

    XCTAssertGreaterThanOrEqual(cells(of: view).columns, 8)
    XCTAssertGreaterThanOrEqual(cells(of: view).rows, 2)
    XCTAssertEqual(capture.sizes, [cells(of: view)], "one resize, to a usable size")
    XCTAssertGreaterThan(view.frame.width, 110, "wider than the pane; the host clips it")
  }

  // MARK: Scrollback (A6) and the Option key (A7)

  func testALivePaneScrollbackOnlyGrows() {
    XCTAssertEqual(TerminalPreferences.liveScrollback(current: 10_000, requested: 20_000), 20_000)
    XCTAssertNil(TerminalPreferences.liveScrollback(current: 10_000, requested: 10_000))
    XCTAssertNil(TerminalPreferences.liveScrollback(current: 10_000, requested: 5_000))
  }

  /// Raising the setting grows live panes; lowering it never trims a running session's lines — it
  /// reaches new panes only.
  func testScrollbackChangesGrowLivePanesAndReachNewOnes() {
    let settings = SettingsStore(defaults: defaults)
    settings.terminalScrollbackLines = 2_000
    let preferences = preferences(settings)
    let (view, _) = addLivePane(preferences)
    view.feed(text: (1...3_000).map { "line \($0)" }.joined(separator: "\r\n"))

    settings.terminalScrollbackLines = 5_000
    XCTAssertEqual(view.getTerminal().options.scrollback, 5_000)

    settings.terminalScrollbackLines = 1_000
    XCTAssertEqual(view.getTerminal().options.scrollback, 5_000, "lowering trimmed a live pane")
    XCTAssertEqual(preferences.makeTerminalView().getTerminal().options.scrollback, 1_000)
  }

  /// A7: the Option setting is what a NEW pane starts with; it never overwrites a pane's own ⌥⌘O state.
  func testTheOptionKeySettingReachesNewPanesOnly() {
    let settings = SettingsStore(defaults: defaults)
    let preferences = preferences(settings)
    let (view, _) = addLivePane(preferences)
    view.optionAsMetaKey = false  // ⌥⌘O in that pane

    settings.terminalOptionKey = .compose
    settings.terminalOptionKey = .meta

    XCTAssertFalse(view.optionAsMetaKey)
    XCTAssertTrue(preferences.makeTerminalView().optionAsMetaKey)
    settings.terminalOptionKey = .compose
    XCTAssertFalse(preferences.makeTerminalView().optionAsMetaKey)
  }

  // MARK: Font resolution

  func testAnInstalledFamilyIsUsedAndAMissingOneFallsBackToAutomatic() {
    let installed = ["Courier", "Menlo", "Hack Nerd Font Mono"]
    func make(_ family: String) -> NSFont? {
      family == "Hack Nerd Font Mono" ? NSFont(name: "Courier", size: 14) : NSFont(name: "\(family)-Regular", size: 14)
    }

    let menlo = TerminalFontResolver.font(for: .family("Menlo"), size: 14, installedFamilies: installed, make: make)
    let missing = TerminalFontResolver.font(
      for: .family("Not Installed Mono"), size: 14, installedFamilies: installed, make: make)
    let automatic = TerminalFontResolver.font(for: .automatic, size: 14, installedFamilies: installed, make: make)
    let noNerdFont = TerminalFontResolver.font(for: .automatic, size: 14, installedFamilies: ["Menlo"], make: make)

    XCTAssertEqual(menlo.fontName, "Menlo-Regular")
    XCTAssertEqual(missing, automatic, "a family that is gone falls back to Automatic")
    XCTAssertEqual(automatic.fontName, "Courier", "Automatic takes the installed Nerd Font")
    XCTAssertEqual(noNerdFont, NSFont.monospacedSystemFont(ofSize: 14, weight: .regular))
  }

  func testThePickerListsInstalledMonospacedFamiliesOnly() {
    let families = TerminalFontResolver.monospacedFamilies()

    XCTAssertTrue(families.contains("Menlo"), "Menlo ships with macOS")
    XCTAssertFalse(families.contains("Helvetica"), "a proportional family")
    XCTAssertFalse(families.contains { $0.hasPrefix(".") }, "a hidden system family")
    XCTAssertEqual(families, families.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
  }
}
