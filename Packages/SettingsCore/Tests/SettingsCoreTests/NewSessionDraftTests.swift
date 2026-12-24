import SessionAllocation
import SettingsCore
import XCTest

/// The New Session draft (shared by every project) re-picks the account whenever its provider changes —
/// picked in the form, or following a new Settings default. Review LOW (2026-09-30): the re-pick ran
/// only in an open project's pane, so a default provider changed while no project was open moved the
/// provider and model but kept the old provider's account.
@MainActor
final class NewSessionDraftTests: XCTestCase {
  private var suite: TestDefaults?
  private var defaults: UserDefaults!

  override func setUp() async throws {
    try await super.setUp()
    suite = try TestDefaults("NewSessionDraftTests")
    defaults = suite?.defaults
  }

  override func tearDown() async throws {
    suite?.remove()
    defaults = nil
    try await super.tearDown()
  }

  /// Claude has a work and a personal account on this Mac, Codex only personal; usage advises nothing
  /// unless a test says so. The seed keeps the old pick's side when the new provider has it.
  private func makeDraft(
    settings: SettingsStore, suggestion: Workspace? = nil
  ) -> NewSessionDraft {
    let accounts: [Provider: [Workspace]] = [.claude: [.work, .personal], .codex: [.personal]]
    return NewSessionDraft(
      settings: settings, selection: LaunchSelectionState(provider: settings.defaultProvider, workspace: .work),
      accounts: NewSessionAccounts(
        seed: { provider, current in
          let available = accounts[provider] ?? []
          return current.flatMap { available.contains($0) ? $0 : nil } ?? available.first
        },
        suggestion: { _, _, _ in suggestion }))
  }

  func testANewDefaultProviderRepicksTheAccountWithNoProjectOpen() {
    let settings = SettingsStore(defaults: defaults)
    let draft = makeDraft(settings: settings)
    XCTAssertEqual(draft.selection.workspace, .work)

    settings.defaultProvider = .codex

    XCTAssertEqual(draft.provider, .codex)
    XCTAssertEqual(draft.model, settings.model(for: .codex))
    XCTAssertEqual(draft.selection.workspace, .personal, "Codex has no work account on this Mac")
  }

  func testPickingAProviderRepicksTheAccountAndModel() {
    let settings = SettingsStore(defaults: defaults)
    let draft = makeDraft(settings: settings)
    draft.model = "sonnet"

    draft.provider = .codex

    XCTAssertEqual(draft.selection.workspace, .personal)
    XCTAssertEqual(draft.model, settings.model(for: .codex), "a new provider takes its default model")
  }

  func testTheAdvicesSuggestionWinsOverTheSeed() {
    let settings = SettingsStore(defaults: defaults)
    let draft = makeDraft(settings: settings, suggestion: .personal)

    draft.provider = .codex

    XCTAssertEqual(draft.selection.workspace, .personal)
    XCTAssertEqual(draft.selection.suggestedWorkspace, .personal)
  }

  func testPickingTheSameProviderKeepsTheModelAndAccount() {
    let settings = SettingsStore(defaults: defaults)
    let draft = makeDraft(settings: settings)
    draft.model = "sonnet"

    draft.provider = .claude

    XCTAssertEqual(draft.model, "sonnet")
    XCTAssertEqual(draft.selection.workspace, .work)
  }

  /// A picked provider no longer follows the default, so a new default changes neither it nor the pick.
  /// Picked away and back: picking the provider already shown is no pick (R14).
  func testANewDefaultLeavesAPickedProviderAndItsAccount() {
    let settings = SettingsStore(defaults: defaults)
    let draft = makeDraft(settings: settings)
    draft.provider = .codex
    draft.provider = .claude
    draft.selection.picked(.work)

    settings.defaultProvider = .codex

    XCTAssertEqual(draft.provider, .claude)
    XCTAssertEqual(draft.selection.workspace, .work)
  }

  /// With the provider unchanged, a new default model still reaches an untouched model.
  func testANewDefaultModelFollowsWhileTheProviderStays() {
    let settings = SettingsStore(defaults: defaults)
    let draft = makeDraft(settings: settings)

    _ = settings.setModel("sonnet", for: .claude)

    XCTAssertEqual(draft.model, "sonnet")
    XCTAssertEqual(draft.selection.workspace, .work)
  }
}
