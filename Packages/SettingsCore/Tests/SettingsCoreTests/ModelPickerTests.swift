import SettingsCore
import XCTest

/// The Settings ▸ Agents model pickers (presets + Custom): Claude's since A11, Codex's since PP7, one
/// rule for both (review-pp7 L3). The saved name selects its preset; any other name shows Custom;
/// Custom stays open while its field is edited.
final class ModelPickerTests: XCTestCase {
  private let presets = ["gpt-6-sol", "gpt-6-astra", "gpt-6-luna"]

  /// ⟲ A saved preset selects it, and the field stays closed.
  func testASavedPresetSelectsIt() {
    var picker = ModelPicker(presets: presets)
    picker.refill(saved: "gpt-6-astra")

    XCTAssertEqual(picker.choice(saved: "gpt-6-astra"), .preset("gpt-6-astra"))
  }

  /// ⟲ Any other saved name shows Custom, with today's free-text field — also before any refill.
  func testAnyOtherSavedNameShowsCustom() {
    var picker = ModelPicker(presets: presets)
    XCTAssertEqual(picker.choice(saved: "sol"), .custom)

    picker.refill(saved: "gpt-9-new")
    XCTAssertEqual(picker.choice(saved: "gpt-9-new"), .custom)
  }

  /// ⟲ Picking a preset returns it to save at once and leaves Custom.
  func testPickingAPresetReturnsItToSave() {
    var picker = ModelPicker(presets: presets)
    picker.refill(saved: "sol")

    XCTAssertEqual(picker.choose(.preset("gpt-6-luna")), "gpt-6-luna")
    XCTAssertEqual(picker.choice(saved: "gpt-6-luna"), .preset("gpt-6-luna"))
  }

  /// ⟲ Picking Custom saves nothing and opens the field, even on a preset name.
  func testPickingCustomSavesNothingAndOpensTheField() {
    var picker = ModelPicker(presets: presets)
    picker.refill(saved: "gpt-6-sol")

    XCTAssertNil(picker.choose(.custom))
    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .custom)
  }

  /// ⟲ A preset name saved from the Custom field keeps the field open until the next refill.
  func testCustomStaysOpenUntilARefill() {
    var picker = ModelPicker(presets: presets)
    picker.refill(saved: "sol")

    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .custom, "the field must not vanish while it is edited")
    picker.refill(saved: "gpt-6-sol")
    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .preset("gpt-6-sol"))
  }

  /// ⟲ The account's models replace the list, and the saved name selects from it.
  func testANewListSelectsFromIt() {
    var picker = ModelPicker(presets: CodexModelCatalog.builtIn)

    picker.replacePresets(["gpt-0-alpha", "gpt-0-beta"], saved: "gpt-0-beta")
    XCTAssertEqual(picker.presets, ["gpt-0-alpha", "gpt-0-beta"])
    XCTAssertEqual(picker.choice(saved: "gpt-0-beta"), .preset("gpt-0-beta"))

    picker.replacePresets(["gpt-0-alpha"], saved: "gpt-6-sol")
    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .custom, "a saved name the account lacks shows as Custom")
  }

  /// ⟲ Review-pp7 L1: Custom picked as the tab opens, before the account's list is read, stays open
  /// when the list comes — the store did not change. Only a refill from the store closes it.
  func testANewListKeepsACustomPick() {
    var picker = ModelPicker(presets: CodexModelCatalog.builtIn)
    picker.refill(saved: "gpt-6-sol")
    XCTAssertNil(picker.choose(.custom))

    picker.replacePresets(["gpt-6-sol", "gpt-0-alpha"], saved: "gpt-6-sol")
    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .custom, "the new list closed a Custom pick")

    picker.refill(saved: "gpt-6-sol")
    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .preset("gpt-6-sol"))
  }

  /// ⟲ A name that is not a preset is never saved by a pick.
  func testPickingANameThatIsNotAPresetSavesNothing() {
    var picker = ModelPicker(presets: presets)
    picker.refill(saved: "gpt-6-sol")

    XCTAssertNil(picker.choose(.preset("sol")))
    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .preset("gpt-6-sol"))
  }

  /// ⟲ Review-lows LOW-3: a saved model Custom showed for only because the old list lacked it selects its
  /// preset once the account's list has it. Only a Custom pick outlives a new list.
  func testANewListThatHasTheSavedModelSelectsIt() {
    var picker = ModelPicker(presets: CodexModelCatalog.builtIn)
    picker.refill(saved: "gpt-6-nova")
    XCTAssertEqual(picker.choice(saved: "gpt-6-nova"), .custom)

    picker.replacePresets(CodexModelCatalog.builtIn + ["gpt-6-nova"], saved: "gpt-6-nova")
    XCTAssertEqual(picker.choice(saved: "gpt-6-nova"), .preset("gpt-6-nova"), "a stale Custom outlived the new list")
  }

  /// ⟲ A new list is a refill against it, a Custom pick aside: a saved name the new list lacks opens the
  /// field, which stays open on a preset name committed from it until the store refills the picker.
  func testANewListThatLacksTheSavedModelKeepsItsFieldOpenWhileEdited() {
    var picker = ModelPicker(presets: CodexModelCatalog.builtIn)
    picker.refill(saved: "gpt-6-sol")

    picker.replacePresets(["gpt-0-alpha"], saved: "gpt-6-sol")
    XCTAssertEqual(picker.choice(saved: "gpt-6-sol"), .custom)
    XCTAssertEqual(picker.choice(saved: "gpt-0-alpha"), .custom, "the field must not vanish while it is edited")
    picker.refill(saved: "gpt-0-alpha")
    XCTAssertEqual(picker.choice(saved: "gpt-0-alpha"), .preset("gpt-0-alpha"))
  }

  // MARK: Claude's picker (A11)

  /// ⟲ Claude's picker offers haiku, sonnet, opus in that order. A saved name selects one only when it
  /// is exactly that alias — "Opus" or a full model id shows Custom, as before the move (review-pp7 L3).
  func testTheClaudePickerSelectsOnlyAnExactAlias() {
    var picker = ModelPicker.claude
    XCTAssertEqual(picker.presets, ["haiku", "sonnet", "opus"])

    picker.refill(saved: "opus")
    XCTAssertEqual(picker.choice(saved: "opus"), .preset("opus"))
    for name in ["Opus", "claude-opus-4-1", "opus "] {
      XCTAssertEqual(ModelPicker.claude.choice(saved: name), .custom, "before a refill: \(name)")
      picker.refill(saved: name)
      XCTAssertEqual(picker.choice(saved: name), .custom, name)
    }
  }

  /// ⟲ Claude's picker: a preset pick saves its alias at once; Custom saves nothing and opens the field,
  /// which stays open on a preset name until the store refills it — as `isClaudeCustom` did.
  func testTheClaudePickerSavesAPickAndKeepsCustomOpen() {
    var picker = ModelPicker.claude
    picker.refill(saved: "claude-sonnet-4-5")

    XCTAssertEqual(picker.choose(.preset("sonnet")), "sonnet")
    XCTAssertEqual(picker.choice(saved: "sonnet"), .preset("sonnet"))
    XCTAssertNil(picker.choose(.custom))
    XCTAssertEqual(picker.choice(saved: "sonnet"), .custom)
    XCTAssertEqual(picker.choice(saved: "haiku"), .custom, "a preset name saved from the field keeps it open")
    picker.refill(saved: "haiku")
    XCTAssertEqual(picker.choice(saved: "haiku"), .preset("haiku"))
  }
}
