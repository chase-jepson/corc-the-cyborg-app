import XCTest
@testable import OrchestrationCore

/// review-f3 B9: Rotate To picks a model from the names CommandOS knows, with the session's own model
/// picked; no free text.
final class RotateToModelsTests: XCTestCase {
  private let claude = ["haiku", "sonnet", "opus"]

  /// ⟲ A listed model keeps the list's order and shows once.
  func testAListedModelKeepsItsPlace() {
    XCTAssertEqual(RotateToModels.names(current: "sonnet", known: claude), ["haiku", "sonnet", "opus"])
  }

  /// ⟲ A model the list lacks still shows, first, so the picker can hold the session's own model.
  func testAModelTheListLacksComesFirst() {
    XCTAssertEqual(
      RotateToModels.names(current: "claude-opus-5-5", known: claude), ["claude-opus-5-5", "haiku", "sonnet", "opus"])
  }

  func testBlanksAndRepeatsAreDropped() {
    XCTAssertEqual(RotateToModels.names(current: " ", known: ["gpt-6-sol", "", "gpt-6-sol", "gpt-6-luna"]), ["gpt-6-sol", "gpt-6-luna"])
    XCTAssertEqual(RotateToModels.names(current: " opus ", known: claude), claude)
  }
}
