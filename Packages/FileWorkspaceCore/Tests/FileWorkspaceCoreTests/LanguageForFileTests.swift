import XCTest

@testable import FileWorkspaceCore

final class LanguageForFileTests: XCTestCase {
  func testMapsKnownExtensionsToHighlighterLanguageNames() {
    XCTAssertEqual(LanguageForFile.language(for: URL(fileURLWithPath: "/a/b.swift")), "swift")
    XCTAssertEqual(LanguageForFile.language(for: URL(fileURLWithPath: "/a/b.py")), "python")
    XCTAssertEqual(LanguageForFile.language(for: URL(fileURLWithPath: "/a/b.md")), "markdown")
    XCTAssertEqual(LanguageForFile.language(for: URL(fileURLWithPath: "/a/b.json")), "json")
  }

  func testIsCaseInsensitiveOnTheExtension() {
    XCTAssertEqual(LanguageForFile.language(for: URL(fileURLWithPath: "/a/B.SWIFT")), "swift")
  }

  func testReturnsNilForAnUnknownExtension() {
    XCTAssertNil(LanguageForFile.language(for: URL(fileURLWithPath: "/a/b.zzz")))
  }

  func testReturnsNilForNoExtension() {
    XCTAssertNil(LanguageForFile.language(for: URL(fileURLWithPath: "/a/README")))
  }

  // MARK: - Syntax

  private func syntax(_ path: String) -> SyntaxLanguage {
    LanguageForFile.syntax(for: URL(fileURLWithPath: path))
  }

  func testAKnownExtensionIsHighlightedAsItsLanguage() {
    XCTAssertEqual(syntax("/p/src/app.swift"), .named("swift"))
    XCTAssertEqual(syntax("/p/fix.diff"), .named("diff"))
    XCTAssertEqual(syntax("/p/fix.patch"), .named("diff"))
  }

  /// A guess colors ordinary prose words ("brown", "jumps") and numbers as code.
  func testTextLogAndExtensionlessFilesStayPlain() {
    for path in [
      "/p/src/long.txt", "/p/NOTES.TXT", "/p/build.log", "/p/readme.text", "/p/README", "/p/Makefile",
      "/p/.gitignore",
    ] {
      XCTAssertEqual(syntax(path), .plainText, path)
    }
  }

  func testAnUnknownExtensionIsGuessed() {
    XCTAssertEqual(syntax("/p/main.zzz"), .autoDetect)
    XCTAssertEqual(syntax("/p/app.conf"), .autoDetect)
  }
}
