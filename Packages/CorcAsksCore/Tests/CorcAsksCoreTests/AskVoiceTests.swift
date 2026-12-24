import Foundation
import XCTest
@testable import CorcAsksCore

/// Step 6 A1 #7 (LOW-5, voice guide "Light"): an ask is plain words only — no toad touch — and every ✓/✗ label has a
/// plain verb, never "OK" or "Cancel" alone. The checks read the TEMPLATES, never the filled-in words.
final class AskVoiceTests: XCTestCase {
  /// The toad touch the guide allows only in casual lines.
  static let toadWords = ["pond", "hop", "calm", "croak", "ribbit"]
  /// The verbs a label may start with.
  static let verbs: Set<String> = [
    "Rotate", "Cancel", "Start", "Try", "Show", "Hand", "Turn", "Do", "Allow", "Keep", "Review", "Open", "Dismiss", "Retry",
    "Send",
  ]
  /// The guide's own ✗ words ("✗ Not now", "✗ Later").
  static let guidesNoWords: Set<String> = ["Not now", "Later"]

  static func words(of text: String) -> [String] {
    text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
  }

  func testNoAskTemplateHoldsAToadWord() {
    let templates = CorcAskWords.Template.allCases.map(\.rawValue) + CorcAskWords.Label.allCases.map(\.rawValue)
    for template in templates {
      let found = Set(Self.words(of: template)).intersection(Self.toadWords)
      XCTAssertTrue(found.isEmpty, "\"\(template)\" holds \(found.sorted())")
    }
  }

  func testEveryLabelHasAVerbAndIsNeverOKOrCancelAlone() {
    for label in CorcAskWords.Label.allCases.map(\.rawValue) {
      XCTAssertFalse(["OK", "Cancel", "Yes", "No"].contains(label), "\"\(label)\" alone says nothing")
      let first = label.split(separator: " ").first.map(String.init) ?? ""
      XCTAssertTrue(
        Self.verbs.contains(first) || Self.guidesNoWords.contains(label), "\"\(label)\" has no verb")
    }
  }

  /// The checks are on the templates: a pane called "shop" or "pond" is its name, not Corc's voice.
  func testAFilledInNameIsNeverChecked() throws {
    let ask = try XCTUnwrap(Ask.only(Ask.sources([Ask.pane(Ask.web, "pond shop", waiting: true)])))
    XCTAssertEqual(ask.words, "Pane \"pond shop\" is waiting for you. Show it?")
    XCTAssertTrue(CorcAskWords.Template.allCases.allSatisfy { !$0.rawValue.contains("pond") })
  }

  /// Every button an ask shows comes from a label template (so the checks above cover it).
  func testEveryShownLabelComesFromALabelTemplate() throws {
    let labels = Set(CorcAskWords.Label.allCases.map { $0.rawValue.replacingOccurrences(of: "{target}", with: "Codex") })
    var sources = Ask.sources([Ask.pane(board: Ask.board([
      Ask.limit(isUsageOn: false),
      try XCTUnwrap(Ask.rotation(Ask.pending(.contextFull, wait: .goalKeepsWorking, isContextFull: true), hasHandoff: true)),
      Ask.messageLoop(),
    ])), Ask.pane(Ask.web, "web", waiting: true)])
    sources.failedMessages = [AskFailedMessage(id: Ask.message, recipientName: "api", state: .failed, closedThisRun: true, sendAgain: .offered)]
    sources.uncertainMessages = [AskUncertainMessage(id: UUID(), recipientName: "web")]
    sources.isNotificationsOffNoticeVisible = true
    for ask in CorcAskFeed.asks(from: sources) {
      for button in ask.buttons { XCTAssertTrue(labels.contains(button.label), "\"\(button.label)\"") }
    }
  }

  /// A name is never read as a slot: a pane called "{percent}" keeps its name.
  func testAFilledValueIsNeverFilledAgain() {
    XCTAssertEqual(
      CorcAskWords.fill("Pane \"{pane}\" is almost full ({percent}%).", ["pane": "{percent}", "percent": "{pane}"]),
      "Pane \"{percent}\" is almost full ({pane}%).")
    XCTAssertEqual(CorcAskWords.fill("{nothing} here", [:]), "{nothing} here")
  }

  /// A filled ask has no slot left over.
  func testEveryAskFillsEverySlot() throws {
    let banners: [PaneAutomationBannerFixture] = PaneAutomationBannerFixture.all
    for fixture in banners {
      for ask in CorcAskFeed.asks(from: Ask.showing(fixture.banner)) {
        XCTAssertFalse(ask.words.contains("{"), "\(fixture.name): \(ask.words)")
        XCTAssertFalse(ask.buttons.contains { $0.label.contains("{") }, fixture.name)
      }
    }
  }
}
