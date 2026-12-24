import CommandOSShell
import Foundation
import XCTest

@testable import ProjectMoveCore

/// MV2's settings refusal is terminal-ready: one `defaults delete` line per key, each word quoted so a shell gives
/// back the key exactly (a real shell checks each one).
final class ProjectMoveWordsTests: XCTestCase {
  func testTheSettingsLinesNameTheDomainAndEachKey() {
    XCTAssertEqual(
      ProjectMoveWords.settingsNamingOldFolders(
        domain: "dev.example.app", keys: ["NSNavLastRootDirectory", "a b"], owned: [], then: ProjectMoveWords.dryRunAgain),
      [
        "These settings of Corc the Cyborg name the old folders, and the re-key does not change them. "
          + "With Corc the Cyborg quit, run:",
        #"  defaults delete dev.example.app "NSNavLastRootDirectory""#,
        #"  defaults delete dev.example.app "a b""#,
        "Then run the dry run again.",
      ])
  }

  /// ⟲ (mutant: "!" dropped from the double-quote list) An interactive zsh or bash expands "!" inside double
  /// quotes (history), so a key with one goes in single quotes.
  func testAKeyWithABangGoesInSingleQuotes() {
    XCTAssertEqual(ProjectMoveWords.shellWord("a!b", alwaysQuoted: true), "'a!b'")
  }

  /// ⟲ (mutant: every key safe to paste) A key with a control or invisible character gets no line to run (a
  /// terminal would not show it as it is): it is named, escaped, for corc. "\r\n" is one Swift Character.
  func testAKeyThatIsNotSafeToPasteIsNamedNotRun() {
    let unsafe = ["a\r\nb", "tab\there", "esc\u{1B}[1m", "zero\u{200B}width"]
    let lines = ProjectMoveWords.settingsNamingOldFolders(
      domain: "dev.example.app", keys: ["ok"] + unsafe, owned: [], then: ProjectMoveWords.goAgain)
    XCTAssertEqual(lines.filter { $0.contains("defaults delete") }, [#"  defaults delete dev.example.app "ok""#])
    XCTAssertTrue(lines.contains(
      #"The setting "a\r\nb" names the old folders, but its name holds a character that is not safe to paste; ask corc to remove it."#))
    for key in unsafe {
      XCTAssertTrue(lines.contains { $0.hasPrefix("The setting \(key.debugDescription) names") && $0.hasSuffix("ask corc to remove it.") }, key)
    }
    XCTAssertEqual(lines.last, "Then run --go again.")
  }

  /// ⟲ (mutant: owned keys treated as any other) A key the mode itself rewrites never gets a delete line.
  func testAnOwnedKeyIsNamedNotDeleted() {
    XCTAssertEqual(
      ProjectMoveWords.settingsNamingOldFolders(
        domain: "dev.example.app", keys: ["commandos.recentProjectPaths"], owned: ["commandos.recentProjectPaths"],
        then: ProjectMoveWords.dryRunAgain),
      [
        "The setting commandos.recentProjectPaths names the old folders even after the re-key changes it; ask corc to look at it.",
        "Then run the dry run again.",
      ])
  }

  /// ⟲ (mutant: every word in double quotes) Each key, and a domain with a space, comes back exactly from a shell.
  func testEachWordComesBackExactlyFromAShell() async throws {
    let words = [
      ("NSNavLastRootDirectory", true), ("a b", true), (#"say "hi""#, true), ("it's $HOME", true),
      ("back\\slash `x` !", true), ("/private/tmp/a b/suite", false), ("dev.example.app", false),
    ]
    for (word, quoted) in words {
      let spec = BoundedProcessSpec(
        executableURL: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "printf '%s' " + ProjectMoveWords.shellWord(word, alwaysQuoted: quoted)],
        environment: ["PATH": "/usr/bin:/bin", "HOME": "/private/tmp/nowhere"],
        workingDirectory: URL(fileURLWithPath: "/", isDirectory: true), standardInput: Data(), inputEnd: .afterInput,
        timeout: 20, killGrace: 1, stdoutLimit: 1 << 12, stderrLimit: 1 << 12)
      let result = await BoundedProcess().run(spec)
      XCTAssertEqual(result.exitStatus, 0, word)
      XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), word)
    }
  }
}
