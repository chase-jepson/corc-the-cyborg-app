import Darwin
import XCTest
@testable import CommandOSShell

/// H2: a fallback to the app's own environment is never silent. One log line says why — names only —
/// and Settings ▸ Agents shows a short note with the same reason.
final class LoginShellFallbackTests: XCTestCase {
  private let reasons: [LoginShellFallback] = [
    .couldNotStart(errorCode: ENOENT), .timedOut(after: 10), .timedOut(after: 1.5),
    .endedWithoutEnvironment(.exited(0)), .endedWithoutEnvironment(.exited(3)),
    .endedWithoutEnvironment(.signaled(SIGKILL)),
  ]

  /// ⟲ Each reason reads as its own plain sentence, in the log line and in the Settings note.
  func testEachReasonIsSaid() {
    let expected = [
      "could not start (error 2)", "did not report its environment within 10 seconds",
      "did not report its environment within 1.5 seconds", "ended without reporting its environment",
      "exited with status 3 before reporting its environment",
      "was ended by signal 9 before reporting its environment",
    ]
    for (fallback, reason) in zip(reasons, expected) {
      XCTAssertEqual(
        fallback.logMessage(shell: "/bin/zsh"),
        "Login shell zsh: \(reason). Agents, shells and git use the app's own environment.")
      XCTAssertTrue(fallback.settingsNote.hasPrefix("Your login shell \(reason), so "), fallback.settingsNote)
    }
  }

  /// ⟲ The log line names the shell by its file name only: no folder of the path (which can hold a
  /// user name) reaches the log.
  func testTheLogLineNamesTheShellWithoutItsFolder() {
    for fallback in reasons {
      let message = fallback.logMessage(shell: "/private/tmp/commandos-test/someone/bin/fish")
      XCTAssertTrue(message.hasPrefix("Login shell fish: "), message)
      XCTAssertFalse(message.contains("someone"), message)
      XCTAssertFalse(message.contains("/"), message)
    }
  }

  /// The note tells the user what it costs and what to do, for every reason.
  func testTheSettingsNoteSaysWhatItCostsAndWhatToDo() {
    for fallback in reasons {
      XCTAssertTrue(fallback.settingsNote.contains("PATH and your profile's exports may be missing"))
      XCTAssertTrue(fallback.settingsNote.hasSuffix("Check your shell startup files, then restart Corc."))
    }
  }
}
