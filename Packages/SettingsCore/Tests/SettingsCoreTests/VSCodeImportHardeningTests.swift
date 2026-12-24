import Foundation
import SettingsCore
import XCTest

private func esc(_ hex: String) -> String { "\\" + "u" + hex }
private func read(_ text: String) -> Result<[String: JSONCValue], JSONCReadError> { JSONCReader.read(Data(text.utf8)) }
private let base = VSCodeImportPlan.Current(
  editorFontSize: 13, terminalFontSize: 13, wrapsLines: true, showsLineNumbers: true, terminalFont: .automatic,
    editorFont: .automatic, tabSize: 4, insertsSpaces: true, detectsIndentation: true)
private func plan(_ text: String, current: VSCodeImportPlan.Current = base) throws -> VSCodeImportPlan {
  VSCodeImportPlan.make(from: try read(text).get(), current: current, installedFamily: { _ in nil })
}

final class JSONCReaderHardeningTests: XCTestCase {
  func testMismatchedBracketKindsAreMalformed() {
    XCTAssertEqual(read(#"{"[python]": {"x": 1], "editor.fontSize": 30}"#), .failure(.malformed))
    XCTAssertEqual(read(#"{"a": [1, 2}, "b": 1}"#), .failure(.malformed))
  }

  func testBareTokensInsideSkippedValuesAreMalformed() {
    XCTAssertEqual(read(#"{"a": {garbage !!}, "b": 1}"#), .failure(.malformed))
    XCTAssertEqual(try read(#"{"a": {"k": [1, -2.5e3, true, false, null, "s"]}}"#).get()["a"], .skipped)
  }

  func testDeepNestingIsDepthSafe() throws {
    let n = 10_000
    let ok = #"{"a": "# + String(repeating: "[", count: n) + String(repeating: "]", count: n) + "}"
    XCTAssertEqual(try read(ok).get()["a"], .skipped)
    XCTAssertEqual(read(#"{"a": "# + String(repeating: "[", count: n) + "}"), .failure(.malformed))
  }

  func testEscapedSurrogatePairJoinsAndLoneHalfIsReplacement() throws {
    let pair = try read(#"{"a": ""# + esc("D83D") + esc("DE00") + #""}"#).get()
    XCTAssertEqual(pair["a"], .string("\u{1F600}"))
    let lone = try read(#"{"a": ""# + esc("D83D") + #"x"}"#).get()
    XCTAssertEqual(lone["a"], .string("\u{FFFD}x"))
  }

  func testLineCommentEndsAtCarriageReturn() throws {
    XCTAssertEqual(try read("{\r// c\r\"a\": 1\r}").get()["a"], .number(1))
  }

  func testTabInsideAStringIsAccepted() throws {
    XCTAssertEqual(try read("{\"a\": \"x\ty\"}").get()["a"], .string("x\ty"))
  }

  func testNumberTooBigForADoubleIsOneSkippedValueNotABadFile() throws {
    let values = try read(#"{"a": 1e400, "b": 2}"#).get()
    XCTAssertEqual(values["a"], .skipped)
    XCTAssertEqual(values["b"], .number(2))
    let result = try plan(#"{"editor.fontSize": 1e400}"#)
    XCTAssertTrue(result.changes.isEmpty)
    XCTAssertEqual(result.notImportedCount, 1)
  }
}

final class VSCodeImportConvertHardeningTests: XCTestCase {
  func testFamilyWithControlOrFormatCharacterIsNotImported() throws {
    for hex in ["0007", "000A", "0000", "202E", "200B"] {
      let result = try plan(#"{"terminal.integrated.fontFamily": "Fira"# + esc(hex) + #"Code"}"#)
      XCTAssertTrue(result.changes.isEmpty, hex)
      XCTAssertEqual(result.notImportedCount, 1, hex)
    }
  }

  func testHugeFamilyNameIsNotImported() throws {
    let long = String(repeating: "A", count: 129)
    XCTAssertTrue(try plan(#"{"terminal.integrated.fontFamily": ""# + long + #""}"#).changes.isEmpty)
    let ok = String(repeating: "A", count: 128)
    XCTAssertEqual(try plan(#"{"terminal.integrated.fontFamily": ""# + ok + #""}"#).changes.count, 1)
  }

  func testGenericCssFamilyNamesAreNotImported() throws {
    for name in ["monospace", "Monospace", "serif", "sans-serif", "ui-monospace", "system-ui", "cursive", "fantasy"] {
      let result = try plan(#"{"terminal.integrated.fontFamily": ""# + name + #""}"#)
      XCTAssertTrue(result.changes.isEmpty, name)
      XCTAssertEqual(result.notImportedCount, 1, name)
    }
  }

  func testFontSizeZeroOrNegativeIsNotImportedNotClamped() throws {
    for raw in ["0", "-0", "-5"] {
      let result = try plan(#"{"editor.fontSize": "# + raw + "}")
      XCTAssertTrue(result.changes.isEmpty, raw)
      XCTAssertEqual(result.notImportedCount, 1, raw)
    }
  }

  func testAFamilyNamedAutomaticIsKeptWhenCurrentIsAutomatic() throws {
    let result = try plan(#"{"terminal.integrated.fontFamily": "Automatic"}"#)
    XCTAssertEqual(result.changes.map(\.key), [.terminalFontFamily])
    XCTAssertEqual(result.changes.first?.familyName, "Automatic")
  }

  func testImportableCountSeparatesNoImportableKeysFromAllMatching() throws {
    let none = try plan(#"{"workbench.colorTheme": "x", "editor.wordWrap": "bounded"}"#)
    XCTAssertEqual(none.importableCount, 0)
    XCTAssertEqual(none.notImportedCount, 2)
    let matching = try plan(#"{"editor.fontSize": 13, "x": 1}"#)
    XCTAssertEqual(matching.importableCount, 1)
    XCTAssertTrue(matching.isEmpty)
    XCTAssertEqual(matching.notImportedNote, "1 other setting was not imported.")
  }
}

final class VSCodeSettingsLoadTests: XCTestCase {
  private var dir: URL!

  override func setUpWithError() throws {
    dir = URL(fileURLWithPath: "/private/tmp/vsci-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: dir)
  }

  func testRegularFileLoads() throws {
    let file = dir.appendingPathComponent("s.json")
    try Data(#"{"editor.fontSize": 14}"#.utf8).write(to: file)
    XCTAssertEqual(try VSCodeSettingsLocation.load(file).get()["editor.fontSize"], .number(14))
  }

  func testSymlinkToAFileOverOneMegabyteIsRefusedAsTooLarge() throws {
    let big = dir.appendingPathComponent("big.json")
    try Data(("{}" + String(repeating: " ", count: 2 * JSONCReader.maxBytes)).utf8).write(to: big)
    let link = dir.appendingPathComponent("link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: big)
    XCTAssertEqual(VSCodeSettingsLocation.load(link), .failure(.tooLarge))
  }

  func testDirectoryIsCouldNotRead() throws {
    let sub = dir.appendingPathComponent("d.json", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    XCTAssertEqual(VSCodeSettingsLocation.load(sub), .failure(.malformed))
    XCTAssertEqual(VSCodeSettingsLocation.load(dir.appendingPathComponent("none.json")), .failure(.malformed))
  }

  func testFifoReturnsAtOnce() throws {
    let fifo = dir.appendingPathComponent("f.json")
    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      _ = VSCodeSettingsLocation.load(fifo)
      done.signal()
    }
    let returned = done.wait(timeout: .now() + 3) == .success
    if !returned {
      let fd = open(fifo.path, O_WRONLY | O_NONBLOCK)
      if fd >= 0 { close(fd) }  // let a blocked reader finish
      _ = done.wait(timeout: .now() + 5)
    }
    XCTAssertTrue(returned, "load blocked on a FIFO")
  }
}
