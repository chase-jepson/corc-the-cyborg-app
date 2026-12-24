import SettingsCore
import XCTest

/// #70 (CT-262, CT-267): the editor's font family and indentation settings. VS Code's own defaults.
@MainActor
final class EditorIndentationSettingsTests: XCTestCase {
  private var suite: TestDefaults!
  private var store: SettingsStore!

  override func setUpWithError() throws {
    suite = try TestDefaults("EditorIndentationSettingsTests")
    store = SettingsStore(defaults: suite.defaults)
  }

  override func tearDown() { suite.remove() }

  func testDefaultsAreVSCodes() {
    XCTAssertEqual(store.editorTabSize, 4)
    XCTAssertTrue(store.editorInsertSpaces)
    XCTAssertTrue(store.editorDetectIndentation)
    XCTAssertEqual(store.editorFont, .automatic)
  }

  func testChoicesSurviveANewStoreAndResetBringsBackTheDefaults() {
    store.editorFont = .family("Menlo")
    store.editorTabSize = 2
    store.editorInsertSpaces = false
    store.editorDetectIndentation = false
    let second = SettingsStore(defaults: suite.defaults)
    XCTAssertEqual(second.editorFont, .family("Menlo"))
    XCTAssertEqual(second.editorTabSize, 2)
    XCTAssertFalse(second.editorInsertSpaces)
    XCTAssertFalse(second.editorDetectIndentation)
    second.reset()
    XCTAssertEqual(second.editorFont, .automatic)
    XCTAssertEqual(second.editorTabSize, 4)
    XCTAssertTrue(second.editorInsertSpaces)
    XCTAssertTrue(second.editorDetectIndentation)
  }

  func testTabSizeIsClampedAndABlankFontIsAutomatic() {
    store.editorTabSize = 99
    XCTAssertEqual(store.editorTabSize, SettingDefaults.tabSizeRange.upperBound)
    store.editorTabSize = 0
    XCTAssertEqual(store.editorTabSize, SettingDefaults.tabSizeRange.lowerBound)
    store.editorFont = .family("  ")
    XCTAssertEqual(store.editorFont, .automatic)
  }

  func testWrongTypedStoredValuesReadAsDefaults() {
    suite.defaults.set("wide", forKey: SettingKey.editorTabSize.rawValue)
    suite.defaults.set(3, forKey: SettingKey.editorInsertSpaces.rawValue)
    suite.defaults.set(true, forKey: SettingKey.editorFontFamily.rawValue)
    let fresh = SettingsStore(defaults: suite.defaults)
    XCTAssertEqual(fresh.editorTabSize, 4)
    XCTAssertTrue(fresh.editorInsertSpaces)
    XCTAssertEqual(fresh.editorFont, .automatic)
  }
}

final class EditorSettingsImportTests: XCTestCase {
  private let base = VSCodeImportPlan.Current(
    editorFontSize: 13, terminalFontSize: 13, wrapsLines: true, showsLineNumbers: true, terminalFont: .automatic,
    editorFont: .automatic, tabSize: 4, insertsSpaces: true, detectsIndentation: true)

  private func plan(_ text: String, installed: Set<String> = ["Menlo", "Courier New"]) throws -> VSCodeImportPlan {
    let values = try JSONCReader.read(Data(text.utf8)).get()
    return VSCodeImportPlan.make(from: values, current: base, installedFamily: { installed.contains($0) ? $0 : nil })
  }

  private func row(_ plan: VSCodeImportPlan, _ key: SettingKey) -> VSCodeImportChange? {
    plan.changes.first { $0.key == key }
  }

  func testAFontListImportsItsFirstNameWithQuotesTrimmed() throws {
    let list = try plan(#"{"editor.fontFamily": "Menlo, Monaco, 'Courier New', monospace"}"#)
    XCTAssertEqual(row(list, .editorFontFamily)?.new, "Menlo")
    XCTAssertEqual(row(list, .editorFontFamily)?.current, "Automatic")
    let quoted = try plan(#"{"editor.fontFamily": "'Courier New', Menlo"}"#)
    XCTAssertEqual(row(quoted, .editorFontFamily)?.new, "Courier New")
    let comma = try plan(#"{"editor.fontFamily": "\"Odd, Name\", Menlo"}"#, installed: ["Odd, Name"])
    XCTAssertTrue(comma.changes.isEmpty, "a comma inside quotes is not a name Corc keeps")
  }

  func testAFontThatIsNotInstalledIsSkippedAndCounted() throws {
    let result = try plan(#"{"editor.fontFamily": "Fira Code, Menlo"}"#)
    XCTAssertTrue(result.changes.isEmpty)
    XCTAssertEqual(result.notImportedCount, 1)
    XCTAssertEqual(result.importableCount, 0)
    XCTAssertEqual(result.notImportedNote, "1 other setting was not imported.")
  }

  func testAFamilyMatchesCaseInsensitivelyAndImportsTheInstalledSpelling() throws {
    let values = try JSONCReader.read(Data(#"{"editor.fontFamily": "menlo, monospace"}"#.utf8)).get()
    let result = VSCodeImportPlan.make(
      from: values, current: base, installedFamily: { $0.caseInsensitiveCompare("Menlo") == .orderedSame ? "Menlo" : nil })
    XCTAssertEqual(row(result, .editorFontFamily)?.new, "Menlo")
  }

  func testAGenericFirstNameIsSkipped() throws {
    let result = try plan(#"{"editor.fontFamily": "monospace, Menlo"}"#)
    XCTAssertTrue(result.changes.isEmpty)
    XCTAssertEqual(result.notImportedCount, 1)
  }

  func testIndentationKeysConvert() throws {
    let result = try plan(
      #"{"editor.tabSize": 2, "editor.insertSpaces": false, "editor.detectIndentation": false}"#)
    XCTAssertEqual(row(result, .editorTabSize)?.new, "2")
    XCTAssertEqual(row(result, .editorTabSize)?.current, "4")
    XCTAssertEqual(row(result, .editorInsertSpaces)?.new, "Off")
    XCTAssertEqual(row(result, .editorDetectIndentation)?.new, "Off")
    XCTAssertEqual(result.notImportedCount, 0)
  }

  func testIndentationValuesWithNoCorcMeaningAreSkipped() throws {
    let result = try plan(
      #"{"editor.tabSize": "auto", "editor.insertSpaces": "auto", "editor.detectIndentation": "yes"}"#)
    XCTAssertTrue(result.changes.isEmpty)
    XCTAssertEqual(result.notImportedCount, 3)
    let big = try plan(#"{"editor.tabSize": 400}"#)
    XCTAssertEqual(row(big, .editorTabSize)?.new, "\(SettingDefaults.tabSizeRange.upperBound)")
  }

  func testValuesThatMatchAreLeftOut() throws {
    let result = try plan(#"{"editor.tabSize": 4, "editor.insertSpaces": true, "editor.detectIndentation": true}"#)
    XCTAssertTrue(result.isEmpty)
    XCTAssertEqual(result.importableCount, 3)
  }
}

@MainActor
final class EditorSettingsImportApplyTests: XCTestCase {
  func testApplyWritesTheEditorSettings() throws {
    let suite = try TestDefaults("EditorSettingsImportApplyTests")
    defer { suite.remove() }
    let store = SettingsStore(defaults: suite.defaults)
    let values = try JSONCReader.read(
      Data(
        #"{"editor.fontFamily": "Menlo, monospace", "editor.tabSize": 2, "editor.insertSpaces": false, "editor.detectIndentation": false}"#
          .utf8)
    ).get()
    let plan = VSCodeImportPlan.make(from: values, current: store, installedFamily: { $0.caseInsensitiveCompare("Menlo") == .orderedSame ? "Menlo" : nil })
    XCTAssertEqual(plan.apply(to: store), 4)
    XCTAssertEqual(store.editorFont, .family("Menlo"))
    XCTAssertEqual(store.editorTabSize, 2)
    XCTAssertFalse(store.editorInsertSpaces)
    XCTAssertFalse(store.editorDetectIndentation)
  }
}
