import SettingsCore
import XCTest

final class JSONCReaderTests: XCTestCase {
  private func read(_ text: String) -> Result<[String: JSONCValue], JSONCReadError> {
    JSONCReader.read(Data(text.utf8))
  }

  func testReadsPlainTopLevelValues() throws {
    let text = #"{"a": 12.5, "b": "x", "c": true, "d": false, "e": null}"#
    let values = try read(text).get()
    XCTAssertEqual(values["a"], .number(12.5))
    XCTAssertEqual(values["b"], .string("x"))
    XCTAssertEqual(values["c"], .bool(true))
    XCTAssertEqual(values["d"], .bool(false))
    XCTAssertEqual(values["e"], .null)
  }

  func testLineAndBlockCommentsAreIgnored() throws {
    let text = "{\n// one\n\"a\": 1, /* two */ \"b\": /* three */ 2 // four\n}"
    let values = try read(text).get()
    XCTAssertEqual(values["a"], .number(1))
    XCTAssertEqual(values["b"], .number(2))
  }

  func testTrailingCommasAreAccepted() throws {
    let values = try read(#"{"a": 1, "b": [1, 2,], "c": {"x": 1,},}"#).get()
    XCTAssertEqual(values.count, 3)
    XCTAssertEqual(values["b"], .skipped)
  }

  func testNestedBlocksAreSkippedWholeAndTheirContentNeverKept() throws {
    let text = #"{"[python]": {"editor.fontSize": 99, "s": "}"}, "a": [1, {"k": "]"}], "editor.fontSize": 14}"#
    let values = try read(text).get()
    XCTAssertEqual(values["[python]"], .skipped)
    XCTAssertEqual(values["a"], .skipped)
    XCTAssertEqual(values["editor.fontSize"], .number(14))
    XCTAssertEqual(values.count, 3)
  }

  func testSlashesInsideStringsAreNotComments() throws {
    let values = try read(#"{"url": "http://x.test/a//b", "b": "/* no */"}"#).get()
    XCTAssertEqual(values["url"], .string("http://x.test/a//b"))
    XCTAssertEqual(values["b"], .string("/* no */"))
  }

  func testStringEscapes() throws {
    let values = try read(#"{"a": "q\"\\\nA"}"#).get()
    XCTAssertEqual(values["a"], .string("q\"\\\nA"))
  }

  func testMalformedFilesGiveTheClearErrorAndDoNotCrash() {
    let bad = [
      "", "[]", "{", #"{"a": }"#, #"{"a" 1}"#, #"{"a": 1 "b": 2}"#, #"{"a": "x}"#, #"{"a": 1} extra"#,
      "{ /* open", #"{"a": tru}"#, #"{"a": "\q"}"#, #"{"a": [1, 2}"#,
    ]
    for text in bad {
      XCTAssertEqual(read(text), .failure(.malformed), "input: \(text)")
    }
    XCTAssertEqual(JSONCReadError.malformed.message, "Corc could not read this settings file.")
  }

  func testRefusesFilesOverOneMegabyte() {
    let padding = String(repeating: " ", count: JSONCReader.maxBytes)
    XCTAssertEqual(read("{}" + padding), .failure(.tooLarge))
    XCTAssertNoThrow(try read("{}" + String(repeating: " ", count: JSONCReader.maxBytes - 2)).get())
  }

  func testByteOrderMarkIsAccepted() throws {
    XCTAssertEqual(try read("\u{FEFF}{\"a\": 1}").get()["a"], .number(1))
  }
}
