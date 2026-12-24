import CommandOSShell
import Foundation
import XCTest

@testable import SessionPaneCore

/// Owner ruling R4: the launcher is built once, at app launch, from the shared launch environment.
/// When a second try at a slow login shell gets the login shell's environment, the SAME launcher's
/// next shell or agent starts with it; a configuration built before keeps the basic one.
final class SessionLauncherSecondTryTests: XCTestCase {
  private let basic = ["PATH": "/usr/bin:/bin"]
  private let full = ["PATH": "/private/tmp/commandos-test/full/bin:/usr/bin:/bin", "FROM_RC": "1"]

  /// ⟲ A launch during the second try gets the basic environment at once (it never waits for the
  /// second try, which may take a minute); a launch after it gets the login shell's; the earlier
  /// configuration is unchanged.
  func testALaunchAfterTheSecondTryGetsTheLoginShellsEnvironment() throws {
    let second = GatedResolver(answer: UserEnvironmentResolution(environment: full))
    defer { second.open() }
    let first = FirstTry(
      answer: UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 10)), secondTry: second)
    let environment = ProcessLaunchEnvironment(resolver: first)
    let launcher = SessionLauncher(
      launchEnvironment: environment, pathResolver: { _, _ in "/bin/zsh" }, isExecutableFile: { _ in true },
      directoryExists: { _ in true })
    let request = SessionLaunchRequest(commandName: "zsh", projectDirectory: "/private/tmp")
    XCTAssertTrue(second.waitUntilAsked(within: 2), "no second try started")

    let start = Date()
    let before = try launcher.makeConfiguration(for: request)
    let elapsed = Date().timeIntervalSince(start)
    second.open()
    let final = try XCTUnwrap(waitForFinal(environment), "the second try never answered")
    XCTAssertNil(final.fallback)
    let after = try launcher.makeConfiguration(for: request)

    XCTAssertLessThan(elapsed, 2, "a launch waited for the second try")
    XCTAssertEqual(before.environment, basic)
    XCTAssertEqual(after.environment, full)
  }

  /// ⟲ Review-envretry L2: a launch whose caller already read the base (the agent banner rule and a
  /// shell's rule are built from that read) is built over THAT read, even when the base has switched
  /// since — never a mix of two reads. With no base given, it reads the current one.
  func testALaunchIsBuiltOverTheBaseItsCallerRead() throws {
    let launcher = SessionLauncher(
      launchEnvironment: ProcessLaunchEnvironment(base: full), pathResolver: { _, _ in "/bin/zsh" },
      isExecutableFile: { _ in true }, directoryExists: { _ in true })
    let request = SessionLaunchRequest(
      commandName: "zsh", projectDirectory: "/private/tmp", environmentOverrides: ["A": "1"])

    let overRead = try launcher.makeConfiguration(for: request, baseEnvironment: basic)
    let overCurrent = try launcher.makeConfiguration(for: request)

    XCTAssertEqual(overRead.environment, ["PATH": "/usr/bin:/bin", "A": "1"])
    XCTAssertEqual(overCurrent.environment["FROM_RC"], "1")
    XCTAssertEqual(overCurrent.environment["A"], "1")
  }

  /// `finalResolution()`'s answer, waited for at most 5 s.
  private func waitForFinal(_ environment: ProcessLaunchEnvironment) -> UserEnvironmentResolution? {
    let done = DispatchSemaphore(value: 0)
    let box = Box()
    Task.detached {
      box.set(await environment.finalResolution())
      done.signal()
    }
    return done.wait(timeout: .now() + 5) == .success ? box.value : nil
  }
}

/// Answers at once, with a second try.
private struct FirstTry: UserEnvironmentResolving {
  let answer: UserEnvironmentResolution
  let secondTry: (any UserEnvironmentResolving)?

  func resolve() -> UserEnvironmentResolution { answer }
}

/// Answers only once the test opens it.
private final class GatedResolver: UserEnvironmentResolving, @unchecked Sendable {
  private let answer: UserEnvironmentResolution
  private let gate = DispatchSemaphore(value: 0)
  private let asked = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var isOpen = false

  init(answer: UserEnvironmentResolution) {
    self.answer = answer
  }

  func resolve() -> UserEnvironmentResolution {
    asked.signal()
    _ = gate.wait(timeout: .now() + 30)
    return answer
  }

  /// Idempotent.
  func open() {
    let wasOpen = lock.withLock {
      defer { isOpen = true }
      return isOpen
    }
    if !wasOpen { gate.signal() }
  }

  func waitUntilAsked(within seconds: TimeInterval) -> Bool {
    asked.wait(timeout: .now() + seconds) == .success
  }
}

private final class Box: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: UserEnvironmentResolution?

  func set(_ value: UserEnvironmentResolution) { lock.withLock { stored = value } }
  var value: UserEnvironmentResolution? { lock.withLock { stored } }
}
