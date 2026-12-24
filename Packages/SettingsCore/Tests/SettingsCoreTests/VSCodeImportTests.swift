import SettingsCore
import XCTest

final class VSCodeImportPlanTests: XCTestCase {
  private let base = VSCodeImportPlan.Current(
    editorFontSize: 13, terminalFontSize: 13, wrapsLines: true, showsLineNumbers: true, terminalFont: .automatic,
      editorFont: .automatic, tabSize: 4, insertsSpaces: true, detectsIndentation: true)

  private func plan(
    _ text: String, current: VSCodeImportPlan.Current? = nil, installed: Set<String> = []
  ) throws -> VSCodeImportPlan {
    let values = try JSONCReader.read(Data(text.utf8)).get()
    return VSCodeImportPlan.make(from: values, current: current ?? base, installedFamily: { installed.contains($0) ? $0 : nil })
  }

  private func row(_ plan: VSCodeImportPlan, _ key: SettingKey) -> VSCodeImportChange? {
    plan.changes.first { $0.key == key }
  }

  func testDefaultPathIsUnderTheGivenHome() {
    let url = VSCodeSettingsLocation.defaultURL(home: URL(fileURLWithPath: "/private/tmp/h"))
    XCTAssertEqual(url.path, "/private/tmp/h/Library/Application Support/Code/User/settings.json")
  }

  func testEveryMappedKeyConverts() throws {
    let text = """
      {"editor.fontSize": 16, "terminal.integrated.fontSize": 18, "editor.wordWrap": "off",
       "editor.lineNumbers": "off", "terminal.integrated.fontFamily": "'Fira Code'"}
      """
    let result = try plan(text)
    XCTAssertEqual(row(result, .editorFontSize)?.new, "16")
    XCTAssertEqual(row(result, .terminalFontSize)?.new, "18")
    XCTAssertEqual(row(result, .editorWrapLines)?.new, "Off")
    XCTAssertEqual(row(result, .editorWrapLines)?.current, "On")
    XCTAssertEqual(row(result, .editorLineNumbers)?.new, "Off")
    XCTAssertEqual(row(result, .terminalFontFamily)?.new, "Fira Code")
    XCTAssertEqual(row(result, .terminalFontFamily)?.current, "Automatic")
    XCTAssertEqual(result.notImportedCount, 0)
  }

  func testWordWrapAndLineNumbersOnlyMapOnAndOff() throws {
    let text = """
      {"editor.wordWrap": "wordWrapColumn", "editor.lineNumbers": "relative"}
      """
    let result = try plan(text)
    XCTAssertTrue(result.changes.isEmpty)
    XCTAssertEqual(result.notImportedCount, 2)
    let on = try plan(#"{"editor.wordWrap": "on", "editor.lineNumbers": "on"}"#)
    XCTAssertTrue(on.changes.isEmpty, "On matches Corc's defaults")
    XCTAssertEqual(on.notImportedCount, 0)
  }

  func testNonConvertingValuesAreSkippedAndCounted() throws {
    let text = """
      {"editor.fontSize": 14.5, "terminal.integrated.fontSize": "big",
       "terminal.integrated.fontFamily": "Menlo, monospace", "editor.wordWrap": true}
      """
    let result = try plan(text)
    XCTAssertTrue(result.changes.isEmpty)
    XCTAssertEqual(result.notImportedCount, 4)
  }

  func testUnchangedValuesAreLeftOut() throws {
    let result = try plan(#"{"editor.fontSize": 13, "terminal.integrated.fontSize": 20}"#)
    XCTAssertEqual(result.changes.map(\.key), [.terminalFontSize])
    let empty = try plan(#"{"editor.fontSize": 13}"#)
    XCTAssertTrue(empty.isEmpty)
    XCTAssertEqual(empty.notImportedCount, 0)
  }

  func testSizesAreShownClamped() throws {
    let result = try plan(#"{"editor.fontSize": 400, "terminal.integrated.fontSize": 2}"#)
    XCTAssertEqual(row(result, .editorFontSize)?.new, "\(SettingDefaults.fontSizeRange.upperBound)")
    XCTAssertEqual(row(result, .terminalFontSize)?.new, "\(SettingDefaults.fontSizeRange.lowerBound)")
  }

  func testUnknownKeysAreCountedAndTheirValuesNeverKept() throws {
    let secret = ["fake", "secret", "value", "1234"].joined(separator: "-")
    let text = """
      {"editor.fontSize": 15, "[python]": {"editor.fontSize": 30}, "github.token": "\(secret)",
       "terminal.integrated.profiles.osx": {"x": {"path": "\(secret)"}}, "editor.fontFamily": "\(secret)",
       "workbench.colorTheme": "Default Dark Modern", "editor.formatOnSave": true}
      """
    let result = try plan(text)
    XCTAssertEqual(result.changes.map(\.key), [.editorFontSize])
    XCTAssertEqual(result.notImportedCount, 6)
    XCTAssertEqual(result.notImportedNote, "6 other settings were not imported.")
    XCTAssertFalse("\(result)".contains(secret))
    XCTAssertFalse("\(result)".contains("github"))
  }

  func testNoteWording() throws {
    XCTAssertNil(try plan("{}").notImportedNote)
    XCTAssertEqual(try plan(#"{"x": 1}"#).notImportedNote, "1 other setting was not imported.")
  }
}

@MainActor
final class VSCodeImportApplyTests: XCTestCase {
  func testApplyWritesThroughTheSettersWithTheirClamps() throws {
    let suite = try TestDefaults("VSCodeImportApplyTests")
    defer { suite.remove() }
    let store = SettingsStore(defaults: suite.defaults)
    let values = try JSONCReader.read(
      Data(
        #"{"editor.fontSize": 400, "editor.wordWrap": "off", "terminal.integrated.fontFamily": "Fira Code"}"#.utf8)
    ).get()
    let plan = VSCodeImportPlan.make(from: values, current: store, installedFamily: { $0 })
    XCTAssertEqual(plan.apply(to: store), 3)
    XCTAssertEqual(store.editorFontSize, SettingDefaults.fontSizeRange.upperBound)
    XCTAssertFalse(store.editorWrapsLines)
    XCTAssertEqual(store.terminalFont, .family("Fira Code"))
    XCTAssertTrue(VSCodeImportPlan.make(from: values, current: store, installedFamily: { $0 }).isEmpty, "a second plan finds nothing to change")
  }
}
