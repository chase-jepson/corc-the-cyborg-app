import XCTest
@testable import SessionAllocation

/// Plan S4 #5: a moved session takes the target provider's default model from Settings; a default the
/// target does not list (or a blank one) takes the target's built-in default. A move within one
/// provider keeps the session's model (P1-Q7).
final class FailoverModelMappingTests: XCTestCase {
  private func mapping(codexDefault: String = "gpt-6-luna", codexListed: Set<String>? = nil) -> FailoverModelMapping {
    FailoverModelMapping(
      claude: ProviderModelDefaults(settingsDefault: "sonnet", builtInDefault: "opus"),
      codex: ProviderModelDefaults(
        settingsDefault: codexDefault, builtInDefault: "gpt-6-sol", listedModels: codexListed))
  }

  /// ⟲ A move to the other provider takes that provider's default from Settings, not the session's model.
  func testAMoveToTheOtherProviderTakesItsSettingsDefault() {
    XCTAssertEqual(mapping().model(sessionModel: "opus", from: .claude, to: .codex), "gpt-6-luna")
    XCTAssertEqual(mapping().model(sessionModel: "gpt-6-sol", from: .codex, to: .claude), "sonnet")
  }

  /// ⟲ A Settings default the target's own list does not have becomes the target's built-in default.
  func testADefaultTheTargetDoesNotListTakesItsBuiltInDefault() {
    let listed: Set<String> = ["gpt-6-sol", "gpt-6-astra"]
    XCTAssertEqual(
      mapping(codexDefault: "gpt-6-luna", codexListed: listed).model(sessionModel: "opus", from: .claude, to: .codex),
      "gpt-6-sol")
    XCTAssertEqual(
      mapping(codexDefault: "gpt-6-astra", codexListed: listed).model(sessionModel: "opus", from: .claude, to: .codex),
      "gpt-6-astra")
  }

  /// No list known (Claude has none): the Settings default stands.
  func testNoKnownListKeepsTheSettingsDefault() {
    XCTAssertEqual(mapping(codexListed: nil).model(sessionModel: "opus", from: .claude, to: .codex), "gpt-6-luna")
  }

  /// A blank Settings default is no model: the built-in default.
  func testABlankDefaultTakesTheBuiltInDefault() {
    XCTAssertEqual(mapping(codexDefault: "  ").model(sessionModel: "opus", from: .claude, to: .codex), "gpt-6-sol")
  }

  /// ⟲ P1-Q7: a move to another account of the same provider keeps the session's model.
  func testAMoveWithinOneProviderKeepsTheSessionsModel() {
    XCTAssertEqual(mapping().model(sessionModel: "opus[1m]", from: .claude, to: .claude), "opus[1m]")
    XCTAssertEqual(mapping().model(sessionModel: " ", from: .claude, to: .claude), "sonnet", "blank = no model")
  }
}
