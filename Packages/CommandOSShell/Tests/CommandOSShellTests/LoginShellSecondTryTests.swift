import Darwin
import Foundation
import XCTest
@testable import CommandOSShell

/// Owner ruling R4 (2026-10-02): a login shell too slow at launch gets ONE second try in the
/// background. Until it answers, everything keeps the basic environment, without waiting; when it gets
/// the login shell's environment, every later read uses it. Fake resolvers here, so no clock or shell
/// runs; `LoginShellSecondTryShellTests` covers a real zsh.
final class LoginShellSecondTryTests: XCTestCase {
  private let basic = ["PATH": "/usr/bin:/bin"]
  private let full = ["PATH": "/private/tmp/commandos-test/full/bin:/usr/bin:/bin", "FROM_RC": "1"]

  /// ⟲ A timed-out first try is in use at once, marked as having a second try ahead; reads during the
  /// second try return at once with the basic environment (nothing waits for it — New Shell's
  /// "Starting shell…" included). When it answers with the login shell's environment, every later
  /// read gets that — through a copy made before (what a launcher or git runner built at app launch
  /// holds) too — and a `finalResolution()` caller already waiting (AppModel's path) is resumed with it.
  func testTheSecondTrysEnvironmentReplacesTheBasicOneForEveryLaterRead() throws {
    let second = FakeResolver(answer: UserEnvironmentResolution(environment: full), isGated: true)
    defer { second.open() }
    let first = FakeResolver(
      answer: UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 10)), secondTry: second)
    let environment = ProcessLaunchEnvironment(resolver: first, answerLimit: 15, uptime: { 0 })
    let builtAtLaunch = environment
    XCTAssertTrue(second.waitUntilAsked(within: 2), "no second try started")

    XCTAssertEqual(
      environment.answer,
      UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 10), secondTry: .running))
    XCTAssertEqual(read { environment.baseEnvironment }, basic, "a read waited for the second try")
    XCTAssertEqual(read { await environment.resolution() }?.environment, basic, "resolution() waited for it")
    let waiter = startFinalResolutionWaiter(environment)
    XCTAssertNil(waiter.take(within: 0.3), "the final answer came before the second try answered")

    second.open()

    XCTAssertEqual(waiter.take(within: 2), UserEnvironmentResolution(environment: full), "the waiter was never resumed")
    XCTAssertEqual(environment.finalResolutionWaiterCount, 0)
    XCTAssertEqual(read { await environment.finalResolution() }, UserEnvironmentResolution(environment: full))
    XCTAssertEqual(environment.answer, UserEnvironmentResolution(environment: full))
    XCTAssertEqual(builtAtLaunch.baseEnvironment, full)
    XCTAssertEqual(builtAtLaunch.childEnvironment(overriding: ["CODEX_HOME": "/x"])["FROM_RC"], "1")
    XCTAssertNil(environment.answer?.settingsNote, "the note stays after the second try worked")
    XCTAssertEqual(first.callCount, 1)
    XCTAssertEqual(second.callCount, 1)
  }

  /// ⟲ A second try that falls back too leaves the basic environment in use, with its own reason and
  /// the final note — and a waiter for the final answer gets it.
  func testASecondTryThatFallsBackTooLeavesTheBasicEnvironmentAndTheFinalNote() throws {
    let second = FakeResolver(
      answer: UserEnvironmentResolution(environment: ["PATH": "/elsewhere"], fallback: .timedOut(after: 60)),
      isGated: true)
    defer { second.open() }
    let first = FakeResolver(
      answer: UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 10)), secondTry: second)
    let environment = ProcessLaunchEnvironment(resolver: first, answerLimit: 15, uptime: { 0 })
    XCTAssertTrue(second.waitUntilAsked(within: 2), "no second try started")
    let waiter = startFinalResolutionWaiter(environment)
    XCTAssertNil(waiter.take(within: 0.3), "the final answer came before the second try answered")

    second.open()

    let final = UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 60), secondTry: .failed)
    XCTAssertEqual(waiter.take(within: 2), final, "the waiter was never resumed")
    XCTAssertEqual(environment.answer, final)
    XCTAssertEqual(environment.baseEnvironment, basic)
    XCTAssertEqual(
      environment.answer?.settingsNote,
      "Your login shell did not report its environment within 60 seconds on a second try, so agents, shells "
        + "and git use Corc's basic environment. PATH and your profile's exports may be missing. Check "
        + "your shell startup files, then restart Corc.")
  }

  /// ⟲ There is never a third try: the second try's own second try is never asked, whatever it says.
  func testThereIsNeverAThirdTry() throws {
    let third = FakeResolver(answer: UserEnvironmentResolution(environment: full))
    let second = FakeResolver(
      answer: UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 60)), secondTry: third)
    let first = FakeResolver(
      answer: UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 10)), secondTry: second)
    let environment = ProcessLaunchEnvironment(resolver: first, answerLimit: 15, uptime: { 0 })

    let final = read { await environment.finalResolution() }

    XCTAssertEqual(final?.secondTry, .failed)
    XCTAssertFalse(third.waitUntilAsked(within: 0.3), "a third try ran")
    XCTAssertEqual(first.callCount, 1)
    XCTAssertEqual(second.callCount, 1)
    XCTAssertEqual(environment.baseEnvironment, basic)
  }

  /// ⟲ Only a shell that was too slow gets a second try. One that answered, could not start, or ended
  /// without its environment keeps its first answer, and its note is today's.
  func testOnlyATimedOutShellGetsASecondTry() throws {
    let answers: [LoginShellFallback?] = [
      nil, .couldNotStart(errorCode: ENOENT), .endedWithoutEnvironment(.exited(3)),
      .endedWithoutEnvironment(.signaled(SIGKILL)),
    ]
    for fallback in answers {
      let second = FakeResolver(answer: UserEnvironmentResolution(environment: full))
      let first = FakeResolver(
        answer: UserEnvironmentResolution(environment: basic, fallback: fallback), secondTry: second)
      let environment = ProcessLaunchEnvironment(resolver: first, answerLimit: 15, uptime: { 0 })

      let final = read { await environment.finalResolution() }

      XCTAssertEqual(final, UserEnvironmentResolution(environment: basic, fallback: fallback), "\(String(describing: fallback))")
      XCTAssertFalse(second.waitUntilAsked(within: 0.1), "a second try ran after \(String(describing: fallback))")
      XCTAssertEqual(final?.settingsNote, fallback?.settingsNote)
    }
  }

  /// ⟲ Never two at once: when reads gave up on a first try that is still running (the 15 s last
  /// resort), the last resort is marked as having a second try ahead, but the second try starts only
  /// once the first try has returned. The first try's late answer is dropped; the second try's is not.
  func testTheSecondTryStartsOnlyOnceTheFirstTryHasReturned() throws {
    let second = FakeResolver(answer: UserEnvironmentResolution(environment: full))
    let first = FakeResolver(
      answer: UserEnvironmentResolution(environment: ["PATH": "/late"], fallback: .timedOut(after: 10)),
      secondTry: second, isGated: true)
    defer { first.open() }
    let clock = ManualClock()
    let environment = ProcessLaunchEnvironment(resolver: first, answerLimit: 15, uptime: { clock.now() })
    XCTAssertTrue(first.waitUntilAsked(within: 2), "the first try never started")
    clock.set(15)

    let lastResort = read { environment.baseEnvironment }

    XCTAssertTrue(lastResort == ProcessInfo.processInfo.environment, "no last resort")
    XCTAssertEqual(environment.answer?.fallback, .timedOut(after: 15))
    XCTAssertEqual(environment.answer?.secondTry, .running)
    XCTAssertFalse(second.waitUntilAsked(within: 0.3), "the second try started while the first still ran")
    first.open()
    XCTAssertTrue(second.waitUntilAsked(within: 2), "the second try never started")
    XCTAssertEqual(read { await environment.finalResolution() }, UserEnvironmentResolution(environment: full))
    XCTAssertEqual(environment.baseEnvironment, full)
  }

  /// ⟲ A given environment (a snapshot run) is final at once: no second try, nothing to wait for.
  func testAGivenEnvironmentIsFinalAtOnce() {
    let environment = ProcessLaunchEnvironment(base: basic)
    XCTAssertEqual(read { await environment.finalResolution() }, UserEnvironmentResolution(environment: basic))
  }

  /// ⟲ The production resolver has a second try, and that one has none of its own.
  func testTheLoginShellResolversSecondTryHasNoSecondTry() throws {
    let resolver = LoginShellEnvironmentResolver(shell: "/bin/zsh", environment: [:])
    let second = try XCTUnwrap(resolver.secondTry, "no second try")
    XCTAssertNil(second.secondTry)
    XCTAssertEqual(LoginShellEnvironmentResolver.defaultSecondTryDeadline, 60)
  }

  // MARK: - Notes (three states)

  /// ⟲ While the second try runs, the note says the basic environment is for now, that CommandOS is
  /// trying once more, and what happens to new and open sessions.
  func testTheNoteWhileTheSecondTryRuns() {
    let running = UserEnvironmentResolution(environment: basic, fallback: .timedOut(after: 10), secondTry: .running)
    XCTAssertEqual(
      running.settingsNote,
      "Your login shell did not report its environment within 10 seconds, so agents, shells and git use "
        + "Corc's basic environment for now. Corc is trying once more in the background. If that "
        + "works, new agents, shells and git get your full environment. Sessions already open keep the basic "
        + "one. If this note stays, check your shell startup files, then restart Corc.")
  }

  /// ⟲ With no second try, the note is today's, word for word.
  func testTheNoteWithNoSecondTryIsUnchanged() {
    let only = UserEnvironmentResolution(environment: basic, fallback: .endedWithoutEnvironment(.exited(3)))
    XCTAssertEqual(
      only.settingsNote,
      "Your login shell exited with status 3 before reporting its environment, so agents, shells and git use "
        + "Corc's basic environment. PATH and your profile's exports may be missing. Check your shell "
        + "startup files, then restart Corc.")
    XCTAssertNil(UserEnvironmentResolution(environment: full).settingsNote)
  }

  // MARK: - Helpers

  /// A `finalResolution()` caller that is already waiting when this returns — registered for the
  /// second try's outcome, as AppModel is — so the test proves it is resumed, not that a later call
  /// finds the answer in.
  private func startFinalResolutionWaiter(_ environment: ProcessLaunchEnvironment) -> Handoff<UserEnvironmentResolution> {
    let waiter = Handoff<UserEnvironmentResolution>()
    let before = environment.finalResolutionWaiterCount
    Task.detached { waiter.put(await environment.finalResolution()) }
    for _ in 0..<200 where environment.finalResolutionWaiterCount == before { usleep(10_000) }
    XCTAssertEqual(environment.finalResolutionWaiterCount, before + 1, "the waiter never started waiting")
    return waiter
  }

  /// What `body` returns, from a thread of its own; nil when it took longer than `seconds`.
  private func read<Value: Sendable>(
    within seconds: TimeInterval = 2, _ body: @escaping @Sendable () async -> Value
  ) -> Value? {
    let handoff = Handoff<Value>()
    Task.detached { handoff.put(await body()) }
    return handoff.take(within: seconds)
  }
}

/// A resolver with a fixed answer and second try. A gated one answers only once the test opens it.
private final class FakeResolver: UserEnvironmentResolving, @unchecked Sendable {
  private let fixedAnswer: UserEnvironmentResolution
  private let fixedSecondTry: FakeResolver?
  private let gate = DispatchSemaphore(value: 0)
  private let asked = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var calls = 0
  private var isOpen: Bool

  init(answer: UserEnvironmentResolution, secondTry: FakeResolver? = nil, isGated: Bool = false) {
    fixedAnswer = answer
    fixedSecondTry = secondTry
    isOpen = !isGated
  }

  var secondTry: (any UserEnvironmentResolving)? { fixedSecondTry }

  func resolve() -> UserEnvironmentResolution {
    let mustWait = lock.withLock {
      calls += 1
      return !isOpen
    }
    asked.signal()
    if mustWait { _ = gate.wait(timeout: .now() + 30) }
    return fixedAnswer
  }

  /// Lets a gated resolver answer. Idempotent.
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

  var callCount: Int { lock.withLock { calls } }
}

/// One value from another thread, waited for with a limit.
private final class Handoff<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private let ready = DispatchSemaphore(value: 0)
  private var stored: Value?

  func put(_ value: Value) {
    lock.withLock { stored = value }
    ready.signal()
  }

  /// nil when nothing came within `seconds`.
  func take(within seconds: TimeInterval) -> Value? {
    guard ready.wait(timeout: .now() + seconds) == .success else { return nil }
    return lock.withLock { stored }
  }
}
