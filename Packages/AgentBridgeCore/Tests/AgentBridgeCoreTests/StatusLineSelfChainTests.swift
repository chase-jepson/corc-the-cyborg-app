import Foundation
import XCTest

@testable import AgentBridgeCore

/// Spotting a status-line command that is the helper itself (plan §3.3 #2, S5 #7).
final class StatusLineSelfChainTests: XCTestCase {
  func testShellWordsFollowQuotesAndOperators() {
    XCTAssertEqual(ShellWords.split(#"node "/a b/statusline.js""#), ["node", "/a b/statusline.js"])
    XCTAssertEqual(ShellWords.split(#"'it'\''s' "a \"b\"" c\ d"#), ["it's", #"a "b""#, "c d"])
    XCTAssertEqual(ShellWords.split("a;b&&c|d (e)\nf"), ["a", "b", "c", "d", "e", "f"])
    XCTAssertEqual(ShellWords.split(#"x "$y" '\n'"#), ["x", "$y", #"\n"#])
  }

  /// ⟲ Words split on Unicode scalars, as `sh` reads bytes: a quote followed by a combining mark still
  /// opens and closes a quoted word.
  func testShellWordsSplitOnScalars() {
    let mark = String(Unicode.Scalar(0x301)!)
    let words = ShellWords.split("'a b'" + mark + " c")
    XCTAssertEqual(words.map { Array($0.unicodeScalars.map(\.value)) }, [Array(("a b" + mark).unicodeScalars.map(\.value)), [0x63]])
  }

  func testTheHelperAsTheCommandIsSpotted() {
    let quoted = HelperInvocation(
      subcommand: .statusline, dataRoot: "/private/tmp/a b", socketPath: "/private/tmp/s", agent: TestAgents.a,
      command: "node x.js"
    ).shellCommand(helperPath: "/private/tmp/App 'x'.app/Contents/Helpers/commandos-agent")
    let spotted = [
      quoted,
      "commandos-agent statusline -- 'echo x'",
      "exec /opt/commandos-agent statusline",
      "FOO=1 commandos-agent statusline --data-root /x",
      "true; \"/a b/commandos-agent\" statusline",
      // Conservative: a mention counts too. A false match only drops a status line; a missed one chains.
      "echo commandos-agent statusline",
    ]
    for command in spotted {
      XCTAssertTrue(StatusLineSelfChain.isHelperStatusLine(command, ownExecutablePath: nil), command)
    }
    let allowed = ["node ~/.claude/hooks/statusline.js", "commandos-agent mcp", "statusline", ""]
    for command in allowed {
      XCTAssertFalse(StatusLineSelfChain.isHelperStatusLine(command, ownExecutablePath: nil), command)
    }
  }

  /// The helper under another name is spotted by its file.
  func testTheHelperUnderAnotherNameIsSpottedByItsFile() throws {
    let scratch = try Scratch()
    defer { scratch.remove() }
    let link = scratch.file("renamed-helper")
    XCTAssertEqual(symlink(probeURL.path, link.path), 0)
    XCTAssertTrue(StatusLineSelfChain.isHelperStatusLine("'\(link.path)' statusline", ownExecutablePath: probeURL.path))
    XCTAssertFalse(StatusLineSelfChain.isHelperStatusLine("'\(link.path)' statusline", ownExecutablePath: "/bin/sh"))
  }
}
