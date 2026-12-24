import XCTest

@testable import FileWorkspaceCore

@MainActor
final class EditorHighlightControllerTests: XCTestCase {
  /// The readable pair: xcode on the light text background, github-dark on the dark one.
  func testEachAppearancePicksItsOwnReadableTheme() {
    XCTAssertEqual(EditorAppearance.light.syntaxTheme.names, ["xcode"])
    XCTAssertEqual(EditorAppearance.dark.syntaxTheme.names, ["github-dark"])
  }

  func testTheDefaultEditorFontIsTheSystemMonospacedFontAt13Points() {
    XCTAssertEqual(EditorStyle.defaultFontSize, 13)
    XCTAssertEqual(
      EditorStyle.font(ofSize: EditorStyle.defaultFontSize),
      NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
  }

  func testSettingAppearanceReportsAChangeOnlyWhenItDiffers() {
    let controller = EditorHighlightController(
      highlighter: FakeSyntaxHighlighter(), style: EditorStyle(appearance: .light))

    XCTAssertFalse(controller.setAppearance(.light))
    XCTAssertTrue(controller.setAppearance(.dark))
    XCTAssertEqual(controller.style, EditorStyle(appearance: .dark))
    XCTAssertFalse(controller.setAppearance(.dark))
  }

  func testAHighlightRequestedInDarkUsesTheDarkTheme() async {
    let fake = FakeSyntaxHighlighter()
    fake.result = NSAttributedString(string: "x")
    let controller = EditorHighlightController(
      highlighter: fake, style: EditorStyle(appearance: .dark), debounceInterval: .zero)

    let delivered = expectation(description: "highlight delivered")
    controller.highlight("x", language: .named("swift")) { _ in delivered.fulfill() }
    await fulfillment(of: [delivered], timeout: 5)

    XCTAssertEqual(fake.calls.map(\.theme), [.dark])
  }

  /// The light highlight is requested, then the appearance flips to dark before its result lands —
  /// the window in which cancellation can no longer help. Only the dark result may reach the editor.
  func testALightResultThatLandsAfterTheSwitchToDarkIsDiscarded() async throws {
    let requested = expectation(description: "light and dark highlights requested")
    requested.expectedFulfillmentCount = 2
    let scheduler = ManualHighlightScheduler { requested.fulfill() }
    let controller = EditorHighlightController(
      scheduler: scheduler, style: EditorStyle(appearance: .light))
    var shown: [String] = []

    controller.highlight("let x = 1", language: .named("swift")) { shown.append($0.string) }
    XCTAssertTrue(controller.setAppearance(.dark))
    controller.highlight("let x = 1", language: .named("swift")) { shown.append($0.string) }
    await fulfillment(of: [requested], timeout: 5)

    let requests = scheduler.requests
    let light = try XCTUnwrap(requests.first { $0.style.appearance == .light })
    let dark = try XCTUnwrap(requests.first { $0.style.appearance == .dark })
    light.deliver(NSAttributedString(string: "light result"))
    dark.deliver(NSAttributedString(string: "dark result"))

    XCTAssertEqual(shown, ["dark result"])
  }
}
