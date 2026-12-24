import XCTest

@testable import SettingsCore

/// New Session keeps the last pick (owner ruling 2026-09-30), but a field Chase never touched follows
/// the Settings default when it changes.
final class DefaultFollowingTests: XCTestCase {
  func testAnUntouchedValueFollowsTheDefault() {
    var shell = DefaultFollowing(default: "zsh")
    shell.defaultChanged(to: "fish")
    XCTAssertEqual(shell.value, "fish")
  }

  func testAPickIsKeptWhenTheDefaultChanges() {
    var shell = DefaultFollowing(default: "zsh")
    shell.pick("bash")
    shell.defaultChanged(to: "fish")
    XCTAssertEqual(shell.value, "bash")
  }

  /// A model picked for one provider does not carry to the next: the reset value follows defaults again.
  func testAResetValueFollowsTheDefaultAgain() {
    var model = DefaultFollowing(default: "opus")
    model.pick("haiku")
    model.reset(to: "gpt-6-sol")
    model.defaultChanged(to: "gpt-6")
    XCTAssertEqual(model.value, "gpt-6")
  }
}
