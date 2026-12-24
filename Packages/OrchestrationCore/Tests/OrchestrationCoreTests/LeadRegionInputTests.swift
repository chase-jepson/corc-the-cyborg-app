import AgentSignalsCore
import Foundation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// cl5b: the App's two notes into a pane's lead region — the owner's writes and CommandOS's injector writes — read
/// SessionPaneCore's verdict in the watch's terms.
final class LeadRegionInputTests: XCTestCase {
  /// ⟲ Harmless notes nothing; proven-harmless is harmless only where proven; anything else may scroll anywhere.
  func testTheVerdictsMapOneToOne() {
    var classifier = PaneInputClassifier()
    func scroll(_ text: String) -> ClaudeLeadRegionWatch.InputScroll? {
      let bytes = Data(text.utf8)
      return LeadRegionInput.scroll(bytes, kind: classifier.classify(bytes))
    }
    XCTAssertNil(scroll("abc"))
    XCTAssertEqual(scroll("\u{1B}[A"), .unlessProven)
    XCTAssertEqual(scroll("\u{1B}[<64;10;5M"), .anywhere)
    XCTAssertEqual(scroll("\u{1B}[5~"), .anywhere)
  }

  /// ⟲ Every write CommandOS's injector makes notes nothing (lane-v1p Z7): the line and the body pastes, the CR, and the
  /// lone paste end after a timed-out paste.
  func testTheInjectorsWritesNoteNothing() {
    for write in ["\u{1B}[200~Corc message A1B2\u{1B}[201~", "\u{1B}[200~body\nlines\u{1B}[201~", "\r", "\u{1B}[201~"] {
      XCTAssertNil(LeadRegionInput.scroll(ofAutomationWrite: Data(write.utf8)), write)
    }
  }
}
