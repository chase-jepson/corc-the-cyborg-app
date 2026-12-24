import Foundation
import HelpCore
import XCTest

/// Step 6 U4: `corc.md` and `settings.md` say only what the code does. Each fact is found in the source text
/// (HelpCore has no dependency on the other packages) and in the Help line that states it, by content, never by
/// line number. A changed default, label, model or word fails here until the Help is checked.
final class HelpCorcFactsTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HelpCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // HelpCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let settings = "Packages/SettingsCore/Sources/SettingsCore/CorcSettings.swift"
  private static let tab = "App/Sources/Settings/CorcSettingsTab.swift"
  private static let answer = "Packages/CorcAnswerCore/Sources/CorcAnswerCore/CorcAnswer.swift"
  private static let claudeLeg = "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Calls/CorcClaudeLeg.swift"
  private static let limits = "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Calls/CorcCallLimits.swift"
  private static let grounding = "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Help/CorcHelp.swift"
  private static let gate = "Packages/PlaybookCore/Sources/PlaybookCore/PlaybookTunables.swift"
  private static let director = "Packages/CorcAvatarCore/Sources/CorcAvatarHost/CorcDirector.swift"
  private static let cues = "Packages/CorcAvatarCore/Sources/CorcAvatarHost/Sounds/CorcSound.swift"
  private static let settingsView = "App/Sources/Settings/SettingsView.swift"

  private static func source(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  private static func topic(_ id: String) throws -> String {
    try XCTUnwrap(HelpCatalog.bundledTopics().first { $0.id == id }, "no topic \(id)").markdown
  }

  /// ⟲ The seven settings: label, default and effect in the Help table match the tab and `CorcSettings.standard`.
  func testTheSettingsTableMatchesTheTabAndTheDefaults() throws {
    let corc = try Self.topic("corc")
    let tab = try Self.source(Self.tab)
    let defaults = try Self.source(Self.settings)
    let rows: [(label: String, control: String, help: String)] = [
      ("Show Corc", #"Toggle("Show Corc""#, "| Show Corc | On |"),
      ("Corc size", #"Picker("Corc size""#, "| Corc size | Medium |"),
      ("Animate Corc", #"Toggle("Animate Corc""#, "| Animate Corc | On |"),
      (
        "Float when the main window is minimized", #"Toggle("Float when the main window is minimized""#,
        "| Float when the main window is minimized | On |"
      ),
      ("Always on top while floating", #"Toggle("Always on top while floating""#, "| Always on top while floating | On |"),
      ("Show asks in Corc's bubble", #"Toggle("Show asks in Corc's bubble""#, "| Show asks in Corc's bubble | On |"),
      ("Sounds", #"Toggle("Sounds""#, "| Sounds | Off |"),
    ]
    for row in rows {
      XCTAssertTrue(tab.contains(row.control), "the tab has no \(row.label)")
      XCTAssertTrue(corc.contains(row.help), "corc.md does not give \(row.label) its default")
    }
    XCTAssertTrue(
      defaults.contains(
        "shows: true, floatsWhenMinimized: true, staysOnTopWhileFloating: true, showsAsksInBubble: true,\n    soundsEnabled: false, animates: true, size: .medium)"),
      "a Corc default changed: check the table in corc.md")
  }

  /// ⟲ Small 64, Medium 100, Large 150 (points high).
  func testTheSizesMatchTheCode() throws {
    let code = try Self.source(Self.settings)
    for line in ["case .small: 64", "case .medium: 100", "case .large: 150"] {
      XCTAssertTrue(code.contains(line), line)
    }
    XCTAssertTrue(try Self.topic("corc").contains("Corc is 64, 100 or 150 points high"))
  }

  /// ⟲ Settings has eight tabs, including Files and Corc; settings.md says so and lists each.
  func testSettingsTopicCountsTheTabsTheWindowShows() throws {
    let view = try Self.source(Self.settingsView)
    XCTAssertTrue(view.contains("static let isCorcTabShown = true"))
    let cases = try XCTUnwrap(view.range(of: "case general, agents, automation, terminal, editor, files, notifications, corc"))
    XCTAssertEqual(view[cases].split(separator: ",").count, 8)
    let settings = try Self.topic("settings")
    XCTAssertTrue(settings.contains("It has eight tabs."))
    XCTAssertFalse(settings.contains("seven tabs"))
    XCTAssertTrue(settings.contains("| Files |"))
    XCTAssertTrue(settings.contains("| Corc |"))
  }

  /// ⟲ The model that answers: Haiku on Claude, and no Codex answers while the audit gate is closed.
  func testTheModelAndTheCodexGateMatchTheCode() throws {
    XCTAssertTrue(try Self.source(Self.claudeLeg).contains(#"static let model = "haiku""#))
    XCTAssertTrue(try Self.source(Self.gate).contains("public static let isCodexAllowed = false"))
    let corc = try Self.topic("corc")
    XCTAssertTrue(corc.contains("Claude answers, with the Haiku model."))
    XCTAssertTrue(corc.contains("Corc does not use Codex for answers yet"))
  }

  /// ⟲ The words Corc shows when no model answers are the code's own, character for character.
  func testTheLocalLookupWordsAreTheCodesOwn() throws {
    let code = try Self.source(Self.answer)
    let corc = try Self.topic("corc")
    for words in [
      "No model is signed in.", "Every signed-in account is at its usage limit.", "I can't use Codex for answers yet.",
      "These Help pages match:", "Sign in to Claude or Codex for typed answers.",
      "That did not work. Try again in a moment.",
    ] {
      XCTAssertTrue(code.contains("\"\(words)\""), "the code no longer says: \(words)")
      XCTAssertTrue(corc.contains(words), "corc.md no longer says: \(words)")
    }
  }

  /// ⟲ The limits Help gives: 30 seconds for Claude, about 6,000 tokens of Help text, 10 minutes to sleep.
  func testTheNumbersMatchTheCode() throws {
    XCTAssertTrue(try Self.source(Self.limits).contains("claudeTimeLimit: 30,"))
    XCTAssertTrue(try Self.source(Self.grounding).contains("public static let sectionBudget = 24_000"))
    XCTAssertTrue(try Self.source(Self.director).contains("inactivityBeforeSleep: TimeInterval = 10 * 60"))
    let corc = try Self.topic("corc")
    XCTAssertTrue(corc.contains("A call stops after 30 seconds."))
    XCTAssertTrue(corc.contains("up to about 6,000 tokens of Help text"))
    XCTAssertTrue(corc.contains("After about 10 minutes with no typing"))
  }

  /// ⟲ Three sounds: a chirp for a new ask, a blip for a ready answer, a low tone for a failed call.
  func testTheSoundsAreTheThreeCues() throws {
    let code = try Self.source(Self.cues)
    for cue in ["case newAsk", "case answerReady", "case failed"] { XCTAssertTrue(code.contains(cue), cue) }
    XCTAssertEqual(code.components(separatedBy: "    case ").count - 1, 3, "a fourth sound needs a line in corc.md")
    let corc = try Self.topic("corc")
    XCTAssertTrue(corc.contains("A new ask plays a short rising chirp. A ready answer plays a soft blip. A failed call plays a low tone."))
  }

  /// ⟲ corc.md names no pane, path or account name of the owner, and says what never goes to the model.
  func testWhatGoesToTheModelNamesTheLimits() throws {
    let corc = try Self.topic("corc")
    XCTAssertTrue(corc.contains("## What goes to the model"))
    XCTAssertTrue(corc.contains("Corc never puts names, paths or contents in what it sends."))
    XCTAssertTrue(corc.contains("Claude adds its own details to every call"))
    XCTAssertTrue(corc.contains("Corc runs each question with no tools"))
  }

  /// ⟲ The question steps say what a click on Corc does (Chase's ruling, 2026-10-29: one click opens the field with
  /// the cursor in it, and a click that keeps it open puts the cursor back), the stack limit is the model's, and only
  /// the swept notices are named.
  func testTheQuestionAndAskLinesMatchTodaysBehaviour() throws {
    let corc = try Self.topic("corc")
    XCTAssertTrue(corc.contains("1. Click Corc. A field opens with the cursor in it: \"Ask Corc a question\"."))
    XCTAssertTrue(corc.contains("2. Type a question and press Return."))
    XCTAssertTrue(corc.contains("If something is typed or waiting, the click puts the cursor back in the field."))
    XCTAssertFalse(corc.contains("If something is, the click"))
    // Fix round 1 (CT-257): the keyboard line is true where the item 4 limit remains.
    XCTAssertTrue(
      corc.contains(
        "- Corc takes the keyboard when its question field opens. Esc, or a click in a session, gives the typing back. "
          + "With another app in front, the keys can stay with Corc after the field closes. Click where you want to type."))
    XCTAssertFalse(corc.contains("Corc takes the keyboard only while you type in its question field."))
    XCTAssertFalse(corc.contains("Corc takes the keyboard while its question field is open."), "the fix-round-1 words")
    for twoClicks in ["Click in the field", "click in the field", "Until you click in the field"] {
      XCTAssertFalse(corc.contains(twoClicks), "corc.md still asks for a second click: \(twoClicks)")
    }
    let tour = try Self.topic("getting-started")
    XCTAssertTrue(tour.contains("click Corc in the window's bottom-right corner, type the question and press Return"))
    XCTAssertFalse(tour.contains("click in the field"))
    let click = try Self.source("App/Sources/Corc/Panel/CorcPanelService.swift")
    XCTAssertTrue(click.contains("bubbleMeasure?.focusTextInput(bubble?.isQuestionOpen == true)"), "the click no longer focuses")
    XCTAssertTrue(try Self.source("Packages/CorcAsksCore/Sources/CorcAsksCore/CorcBubbleModel.swift").contains("expandedLimit = 4"))
    XCTAssertTrue(corc.contains("see up to four asks at once"))
    let sweep = "A rotation, usage-limit or failed-message notice goes away when its ask is answered"
    XCTAssertTrue(corc.contains(sweep))
    XCTAssertTrue(try Self.topic("notifications").contains(sweep))
    XCTAssertFalse(corc.contains("Codex update goes away"))
  }

  /// ⟲ The other topics point at the Corc topic.
  func testOtherTopicsLinkToCorc() throws {
    for id in ["getting-started", "notifications", "settings"] {
      XCTAssertTrue(try Self.topic(id).contains("(corc.md)"), "\(id).md has no link to the Corc topic")
    }
  }
}
