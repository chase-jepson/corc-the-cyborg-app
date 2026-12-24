import XCTest

/// Step 6 I0b: the pins of U2's stubs (`App/Sources/Corc/Bubble/`). U2 edits THIS file and no other pin file.
/// Source text only; the App build and the headless tests prove behavior.
final class CorcAsksStubPinTests: XCTestCase {
  private static let asks = "App/Sources/Corc/Bubble/CorcAsksService.swift"
  private static let bubble = "App/Sources/Corc/Bubble/CorcBubbleService.swift"

  func testTheBubbleFilesExist() {
    CorcPin.assertFileExists(Self.asks)
    CorcPin.assertFileExists(Self.bubble)
  }

  /// ⟲ While it holds the marker, each stub does nothing at all.
  func testUnfilledAsksStubsDoNothing() throws {
    try CorcPin.assertStubDoesNothing(Self.asks)
    try CorcPin.assertStubDoesNothing(Self.bubble)
  }

  /// ⟲ A marked stub's init only assigns stored properties.
  func testUnfilledAsksStubsInitOnlyAssign() throws {
    try CorcPin.assertStubInitOnlyAssigns(Self.asks)
    try CorcPin.assertStubInitOnlyAssigns(Self.bubble)
  }

  /// ⟲ U2 filled both stubs (step 6 U2): no `// I0 STUB` marker is left, so neither reads as inert.
  func testTheBubbleStubsAreFilled() throws {
    XCTAssertFalse(try CorcPin.text(Self.asks).contains(CorcPin.marker))
    XCTAssertFalse(try CorcPin.text(Self.bubble).contains(CorcPin.marker))
  }

  /// ⟲ The bubble declares every member added to `CorcBubbleProviding` after I0 (corc1's addendum 4, and
  /// `isQuestionOpen` for Chase's 2026-10-29 ruling), so none falls back to the protocol's silent stub default.
  func testTheBubbleDeclaresEveryNewSeamMember() throws {
    let code = try CorcPin.code(Self.bubble)
    XCTAssertTrue(code.contains("  func avatarClicked() {"), "avatarClicked falls back to the stub default")
    XCTAssertTrue(
      code.contains("  func observeContentChanges(_ onChange: @escaping @MainActor () -> Void) {"),
      "observeContentChanges falls back to the stub default")
    XCTAssertTrue(
      code.contains("  var isQuestionOpen: Bool { asks.bubble.isQuestionOpen }"),
      "isQuestionOpen falls back to the stub default (a click never focuses the field)")
  }

  /// ⟲ The asks service answers U3's open-asks read; the bubble stays a bubble provider.
  func testTheStubsConformToTheirSeams() throws {
    try CorcPin.assertConforms(Self.asks, to: "CorcAsksPublishing, CorcOpenAsksReading")
    try CorcPin.assertConforms(Self.bubble, to: "CorcBubbleProviding")
  }
}
