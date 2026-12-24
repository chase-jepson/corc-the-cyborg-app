import Foundation
import GitPanelCore
import XCTest

final class GitOutputTests: XCTestCase {
  func testOnlyTheLineBreakThatGitAddedGoes() {
    for (output, line) in [
      ("/a/b\n", "/a/b"), ("/a/b\n\n", "/a/b\n"), ("/a/b\r\n", "/a/b\r"), ("/a/b\u{2028}\n", "/a/b\u{2028}"), ("\n/a\n", "\n/a"),
      ("/a/b", "/a/b"), ("\n", ""), ("", ""),
    ] {
      XCTAssertEqual(GitOutput.line(Data(output.utf8)), line, output.debugDescription)
    }
  }
}
