import UsageCore
import XCTest

final class CodexVersionTests: XCTestCase {
  func testReadsAReleaseNumber() throws {
    let version = try XCTUnwrap(CodexVersion("0.160.0"))

    XCTAssertEqual(version, CodexVersion(major: 0, minor: 160, patch: 0))
    XCTAssertEqual(version.description, "0.160.0")
  }

  /// ⟲ Only `major.minor.patch` in ASCII digits is a release number.
  func testRefusesAnythingElse() {
    for text in [
      "", "0.160", "0.160.0.1", "0.160.0-alpha.1", "v0.160.0", " 0.160.0", "0.160.0 ", "0..1", "+1.2.3",
      "1.-2.3", "1.2.\u{0663}", "1234567890.0.0", "codex-cli 0.157.1",
    ] {
      XCTAssertNil(CodexVersion(text), text)
    }
  }

  /// ⟲ By number, never by text: "0.10.0" sorts before "0.9.0" as text.
  func testComparesByNumber() throws {
    let older = try XCTUnwrap(CodexVersion("0.9.0"))
    let newer = try XCTUnwrap(CodexVersion("0.10.0"))

    XCTAssertLessThan(older, newer)
    XCTAssertLessThan(try XCTUnwrap(CodexVersion("0.159.2")), try XCTUnwrap(CodexVersion("0.160.0")))
    XCTAssertLessThan(try XCTUnwrap(CodexVersion("0.999.999")), try XCTUnwrap(CodexVersion("1.0.0")))
    XCTAssertFalse(newer < newer)
  }

  func testIsStoredAsItsText() throws {
    let data = try JSONEncoder().encode([CodexVersion(major: 0, minor: 157, patch: 1)])

    XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["0.157.1"]"#)
    XCTAssertEqual(try JSONDecoder().decode([CodexVersion].self, from: data), [CodexVersion(major: 0, minor: 157, patch: 1)])
    XCTAssertThrowsError(try JSONDecoder().decode([CodexVersion].self, from: Data(#"["0.157"]"#.utf8)))
  }
}
