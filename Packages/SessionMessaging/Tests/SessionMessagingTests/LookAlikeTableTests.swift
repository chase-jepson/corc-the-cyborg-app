import XCTest

@testable import SessionMessaging

/// The look-alike table is generated from its letters (review-f2 MF4), the same table and rule as
/// AgentSignalsCore's `PromptSanitizer` (§16): no case of a listed letter escapes the "> " prefix.
final class LookAlikeTableTests: XCTestCase {
  /// ⟲ Each listed letter, its upper case and its lower case, put in place of its Latin letter in
  /// "commandos", makes a line that reads as CommandOS's own.
  func testEveryCaseOfEveryLookAlikeReadsAsLatin() {
    for (latin, letters) in MessageBody.lookAlikeLetters {
      for letter in letters {
        for form in [String(letter), String(letter).uppercased(), String(letter).lowercased()] {
          let forged = "commandos".map { $0 == latin ? form : String($0) }.joined() + " message"
          let code = form.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ")
          XCTAssertTrue(MessageBody.looksReserved(Substring(forged)), "\(code) for \(latin) escapes the prefix")
        }
      }
    }
  }
}
