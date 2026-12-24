import Foundation
import XCTest

@testable import CommandOSShell

/// CX0 review LOW-6: a Debug test-home run pins `CODEX_HOME` over the login environment, so every child has it: every
/// way of reading the environment shows it, a caller's override still goes on top, and with nothing pinned the answers
/// stay as they were.
final class ProcessLaunchEnvironmentPinnedTests: XCTestCase {
  private struct Fixed: UserEnvironmentResolving {
    func resolve() -> UserEnvironmentResolution {
      UserEnvironmentResolution(environment: ["PATH": "/usr/bin", "CODEX_HOME": "/from/the/login/shell"])
    }
  }

  private static let pin = ["CODEX_HOME": "/private/tmp/cx0-fixture/test-home"]

  /// ⟲ Every read of a pinned environment has the pin over what the login shell said; the rest is untouched.
  func testEveryReadHasThePin() async {
    let environment = ProcessLaunchEnvironment(resolver: Fixed(), pinned: Self.pin)
    let expected = ["PATH": "/usr/bin", "CODEX_HOME": "/private/tmp/cx0-fixture/test-home"]
    XCTAssertEqual(environment.baseEnvironment, expected)
    XCTAssertEqual(environment.childEnvironment(), expected)
    let resolution = await environment.resolution()
    XCTAssertEqual(resolution.environment, expected)
    let final = await environment.finalResolution()
    XCTAssertEqual(final.environment, expected)
    XCTAssertEqual(environment.answer?.environment, expected)
  }

  /// A given base is pinned the same way, and a caller's override still goes on top.
  func testAGivenBaseIsPinnedAndAnOverrideGoesOnTop() {
    let environment = ProcessLaunchEnvironment(base: ["A": "1"], pinned: Self.pin)
    XCTAssertEqual(environment.baseEnvironment, ["A": "1", "CODEX_HOME": "/private/tmp/cx0-fixture/test-home"])
    XCTAssertEqual(environment.childEnvironment(overriding: ["CODEX_HOME": "/an/account"])["CODEX_HOME"], "/an/account")
  }

  /// ⟲ With nothing pinned every read is the login shell's, as always.
  func testNothingPinnedChangesNothing() async {
    let environment = ProcessLaunchEnvironment(resolver: Fixed())
    XCTAssertEqual(environment.baseEnvironment["CODEX_HOME"], "/from/the/login/shell")
    let resolution = await environment.resolution()
    XCTAssertEqual(resolution, Fixed().resolve())
  }
}
