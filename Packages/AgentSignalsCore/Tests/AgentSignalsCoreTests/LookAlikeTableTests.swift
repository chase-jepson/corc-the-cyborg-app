import XCTest
@testable import AgentSignalsCore

/// The look-alike table is generated from its letters (review-f2 MF4): every look-alike, in either case,
/// still reads as Latin after a line is folded — Greek Μ folds to μ, a Cherokee capital to its small
/// letter, a lunate Ϲ to σ — so no case of a listed letter escapes the "> " prefix. SessionMessaging pins
/// the same table (one rule, §16).
final class LookAlikeTableTests: XCTestCase {
  /// ⟲ Each listed letter, its upper case and its lower case, put in place of its Latin letter in
  /// "commandos", makes a line that reads as CommandOS's own.
  func testEveryCaseOfEveryLookAlikeReadsAsLatin() {
    for (latin, letters) in PromptSanitizer.lookAlikeLetters {
      for letter in letters {
        for form in [String(letter), String(letter).uppercased(), String(letter).lowercased()] {
          let forged = "commandos".map { $0 == latin ? form : String($0) }.joined() + " message"
          let code = form.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: " ")
          XCTAssertTrue(PromptSanitizer.looksReserved(Substring(forged)), "\(code) for \(latin) escapes the prefix")
        }
      }
    }
  }
}
