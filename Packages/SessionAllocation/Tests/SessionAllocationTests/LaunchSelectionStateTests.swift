import XCTest
@testable import SessionAllocation

/// S4.2 — pre-select timing (A9): advice sets the account only when the bar opens or the provider
/// changes, never mid-view, never over a hand pick, and the pick is labelled "suggested".
final class LaunchSelectionStateTests: XCTestCase {
  // MARK: Bar opens

  func testOpeningTakesTheSuggestionAndLabelsIt() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: .work)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertEqual(state.suggestedWorkspace, .work)
  }

  func testOpeningWithNoSuggestionKeepsTheSeededPickUnlabelled() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: nil)
    XCTAssertEqual(state.workspace, .personal)
    XCTAssertNil(state.suggestedWorkspace)
  }

  func testReopeningNeverOverridesAHandPick() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.picked(.personal)
    state.barOpened(suggestion: .work)
    XCTAssertEqual(state.workspace, .personal)
    XCTAssertNil(state.suggestedWorkspace)
  }

  // MARK: Never mid-view

  func testNewAdviceWhileOpenNeverMovesTheSelection() {
    // The bar opened before facts were exact (no suggestion); facts arrive later.
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: nil)
    state.adviceChanged(suggestion: .work)
    XCTAssertEqual(state.workspace, .personal)
    XCTAssertNil(state.suggestedWorkspace)
  }

  func testNewAdviceNeverMovesAStandingSuggestion() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: .personal)
    state.adviceChanged(suggestion: .work)
    XCTAssertEqual(state.workspace, .personal)
  }

  func testLabelDropsWhenTheAdviceStopsBackingThePick() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: .personal)
    state.adviceChanged(suggestion: nil)  // e.g. the reading went stale, or usage was turned off
    XCTAssertEqual(state.workspace, .personal)
    XCTAssertNil(state.suggestedWorkspace)
    state.adviceChanged(suggestion: .personal)
    XCTAssertNil(state.suggestedWorkspace, "a dropped label does not come back mid-view")
  }

  func testLabelStaysWhileTheAdviceStillBacksThePick() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: .personal)
    state.adviceChanged(suggestion: .personal)
    XCTAssertEqual(state.suggestedWorkspace, .personal)
  }

  // MARK: Hand pick

  func testHandPickWinsAndIsNotLabelled() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: .personal)
    state.picked(.work)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertNil(state.suggestedWorkspace)
  }

  func testHandPickOfTheSuggestedAccountMakesItChasesPick() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: .personal)
    state.picked(.personal)
    XCTAssertNil(state.suggestedWorkspace)
    state.barOpened(suggestion: .work)
    XCTAssertEqual(state.workspace, .personal)
  }

  // MARK: Provider changes

  func testProviderChangeTakesTheSuggestion() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.providerChanged(to: .codex, seeded: .personal, suggestion: .work)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertEqual(state.suggestedWorkspace, .work)
  }

  func testProviderChangeWithNoSuggestionTakesTheSeededPickUnlabelled() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.barOpened(suggestion: .personal)
    state.providerChanged(to: .codex, seeded: .work, suggestion: nil)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertNil(state.suggestedWorkspace)
  }

  func testProviderChangeIsANewDecisionAfterAHandPick() {
    // A hand pick was for the old provider's account; the new provider gets the advice.
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.picked(.personal)
    state.providerChanged(to: .codex, seeded: .personal, suggestion: .personal)
    XCTAssertEqual(state.suggestedWorkspace, .personal)
    state.barOpened(suggestion: .work)
    XCTAssertEqual(state.workspace, .work, "no hand pick for this provider yet")
  }

  func testARepeatedReportOfOneProviderChangeIsOneDecision() {
    // A view can report one provider change more than once. The repeat already sees the new pick as
    // its anchor (and so a different suggestion); it must not decide again.
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.providerChanged(to: .codex, seeded: .personal, suggestion: .work)
    state.providerChanged(to: .codex, seeded: .work, suggestion: nil)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertEqual(state.suggestedWorkspace, .work)
  }

  func testChangingTheProviderBackIsANewDecision() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.providerChanged(to: .codex, seeded: .personal, suggestion: nil)
    state.providerChanged(to: .claude, seeded: .work, suggestion: .work)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertEqual(state.suggestedWorkspace, .work)
  }

  func testProviderWithNoAccountsSelectsNothing() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.providerChanged(to: .codex, seeded: nil, suggestion: nil)
    XCTAssertNil(state.workspace)
    XCTAssertNil(state.suggestedWorkspace)
  }

  // MARK: New Session keeps the last pick (owner ruling 2026-09-30)

  func testTheFirstOpeningTakesTheSuggestion() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.opened(suggestion: .work)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertEqual(state.suggestedWorkspace, .work)
  }

  func testLaterOpeningsKeepTheLastPickWhateverUsageSuggests() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.opened(suggestion: nil)
    state.opened(suggestion: .work)
    XCTAssertEqual(state.workspace, .personal)
    XCTAssertNil(state.suggestedWorkspace)
  }

  func testAHandPickSurvivesEveryLaterOpening() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.opened(suggestion: .personal)
    state.picked(.work)
    state.opened(suggestion: .personal)
    XCTAssertEqual(state.workspace, .work)
  }

  /// A provider change clears the hand-pick flag, so only the first-opening rule keeps the pick it made
  /// from a later suggestion (review LOW-9: the test above passes without that rule).
  func testThePickAProviderChangeMadeSurvivesLaterOpenings() {
    var state = LaunchSelectionState(provider: .claude, workspace: .personal)
    state.opened(suggestion: nil)
    state.picked(.personal)
    state.providerChanged(to: .codex, seeded: .work, suggestion: nil)
    XCTAssertEqual(state.workspace, .work)
    state.opened(suggestion: .personal)
    XCTAssertEqual(state.workspace, .work)
    XCTAssertNil(state.suggestedWorkspace)
  }
}
