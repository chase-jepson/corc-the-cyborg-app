import Foundation
import XCTest
@testable import CommandOSShell

final class ProcessLaunchEnvironmentTests: XCTestCase {
  func testOverridesWinAndBaseIsPreserved() {
    let base = ["PATH": "/usr/bin", "HOME": "/private/tmp/commandos-test/home"]
    let environment = ProcessLaunchEnvironment(base: base)
    let child = environment.childEnvironment(overriding: ["CLAUDE_CONFIG_DIR": "/x", "PATH": "/override"])
    XCTAssertEqual(child["CLAUDE_CONFIG_DIR"], "/x")   // per-subscription override added
    XCTAssertEqual(child["PATH"], "/override")          // override replaces the base value
    XCTAssertEqual(child["HOME"], "/private/tmp/commandos-test/home")  // real base carried through
    XCTAssertEqual(environment.baseEnvironment["PATH"], "/usr/bin")    // base never mutated
  }

  func testEmptyOverridesReturnsBaseUnchanged() {
    let base = ["A": "1", "B": "2"]
    XCTAssertEqual(ProcessLaunchEnvironment(base: base).childEnvironment(), base)
  }

  /// ⟲ App launch never waits for the login shell: `init(resolver:)` returns while the resolver is
  /// still working, a read waits until it answers, and however many reads there are it runs once.
  func testInitReturnsBeforeTheResolverAnswersAndAReadWaitsForIt() throws {
    let resolver = GatedResolver(answer: ["PATH": "/usr/bin"])
    defer { resolver.open() }  // a broken init must not stay blocked after the test
    let made = Handoff<ProcessLaunchEnvironment>()

    Thread.detachNewThread { made.put(ProcessLaunchEnvironment(resolver: resolver)) }

    let environment = try XCTUnwrap(made.take(within: 2), "init waited for the resolver")
    XCTAssertTrue(resolver.waitUntilAsked(within: 2), "the resolver was never started")
    let read = Handoff<[String: String]>()
    Thread.detachNewThread { read.put(environment.baseEnvironment) }
    XCTAssertNil(read.take(within: 0.3), "a read returned before the resolver answered")
    resolver.open()
    XCTAssertEqual(read.take(within: 2), ["PATH": "/usr/bin"])
    XCTAssertEqual(environment.childEnvironment(overriding: ["A": "1"]), ["PATH": "/usr/bin", "A": "1"])
    XCTAssertEqual(resolver.callCount, 1)
  }

  /// ⟲ Why the login shell's environment is not in use reaches the app (Settings ▸ Agents) without a
  /// wait: nothing while the resolver works, its reason once it has answered.
  func testTheFallbackReasonIsKnownOnceTheResolverHasAnsweredAndReadingItNeverWaits() throws {
    let resolver = GatedResolver(answer: ["PATH": "/usr/bin"], fallback: .timedOut(after: 10))
    defer { resolver.open() }
    let environment = ProcessLaunchEnvironment(resolver: resolver)
    XCTAssertTrue(resolver.waitUntilAsked(within: 2), "the resolver was never started")

    XCTAssertNil(environment.loginShellFallback)  // returns at once though the resolver is gated

    resolver.open()
    XCTAssertEqual(environment.baseEnvironment, ["PATH": "/usr/bin"])
    XCTAssertEqual(environment.loginShellFallback, .timedOut(after: 10))
    XCTAssertNil(ProcessLaunchEnvironment(base: ["A": "1"]).loginShellFallback)
  }

  /// ⟲ Review L11: a read waits for the resolver only up to its limit (the resolver's deadline plus a
  /// margin, on the resolver's clock) — a shell that SIGKILL cannot end must not block every reader,
  /// main included, for good. Past the limit a read gets the process environment as a last resort,
  /// with the reason. That answer is the one in use from then on: the resolver's late answer never
  /// replaces it.
  func testAReadGivesUpAtTheLimitAndALateAnswerNeverReplacesTheLastResort() throws {
    let resolver = GatedResolver(answer: ["PATH": "/private/tmp/commandos-test/late"])
    defer { resolver.open() }
    let clock = ManualClock()
    let environment = ProcessLaunchEnvironment(resolver: resolver, answerLimit: 15, uptime: { clock.now() })
    XCTAssertTrue(resolver.waitUntilAsked(within: 2), "the resolver was never started")
    let read = Handoff<[String: String]>()
    Thread.detachNewThread { read.put(environment.baseEnvironment) }
    XCTAssertNil(read.take(within: 0.3), "a read gave up before the limit")
    XCTAssertNil(environment.answer)

    clock.set(15)

    // Bools, not XCTAssertEqual: a failure must not print the whole environment into a log.
    let lastResort = read.take(within: 2)
    XCTAssertNotNil(lastResort, "a read waited past the limit")
    XCTAssertTrue(lastResort == ProcessInfo.processInfo.environment, "the last resort is not the process environment")
    XCTAssertEqual(environment.loginShellFallback, .timedOut(after: 15))
    resolver.open()
    XCTAssertTrue(resolver.waitUntilReturned(within: 2), "the resolver never answered")
    usleep(200_000)  // the late answer is written (or dropped) right after the resolver returns
    XCTAssertTrue(environment.baseEnvironment == ProcessInfo.processInfo.environment, "the late answer replaced it")
    XCTAssertEqual(environment.loginShellFallback, .timedOut(after: 15))
  }

  /// ⟲ Async code waits for the answer on a thread of its own, never the shared pool's: more waiters
  /// than the pool has threads, while the resolver has not answered, and a task started after them
  /// still runs at once. Each waiter then gets the answer.
  func testWaitingForTheAnswerDoesNotStallOtherAsyncWork() throws {
    let resolver = GatedResolver(answer: ["PATH": "/usr/bin"], fallback: .timedOut(after: 10))
    defer { resolver.open() }
    let environment = ProcessLaunchEnvironment(resolver: resolver)
    let waiters = (ProcessInfo.processInfo.activeProcessorCount + 1) * 2
    let answers = AnswerTally()
    for _ in 0..<waiters {
      Task.detached { answers.add(await environment.resolution()) }
    }
    let other = DispatchSemaphore(value: 0)

    Task.detached { other.signal() }

    XCTAssertEqual(other.wait(timeout: .now() + 3), .success, "waiters for the answer stalled the pool")
    XCTAssertNil(environment.answer)  // never waits
    resolver.open()
    XCTAssertTrue(answers.waitForCount(waiters, within: 10), "a waiter never got the answer")
    let answer = UserEnvironmentResolution(environment: ["PATH": "/usr/bin"], fallback: .timedOut(after: 10))
    XCTAssertEqual(answers.distinct, [answer])
    XCTAssertEqual(environment.answer, answer)
  }
}

/// The answers waiters got, from their threads.
private final class AnswerTally: @unchecked Sendable {
  private let condition = NSCondition()
  private var answers: [UserEnvironmentResolution] = []

  func add(_ answer: UserEnvironmentResolution) {
    condition.withLock {
      answers.append(answer)
      condition.broadcast()
    }
  }

  func waitForCount(_ count: Int, within seconds: TimeInterval) -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    return condition.withLock {
      while answers.count < count {
        guard condition.wait(until: deadline) else { return answers.count >= count }
      }
      return true
    }
  }

  var distinct: [UserEnvironmentResolution] {
    condition.withLock { answers.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
  }
}

/// A resolver that answers only once the test opens its gate.
private final class GatedResolver: UserEnvironmentResolving, @unchecked Sendable {
  private let answer: UserEnvironmentResolution
  private let gate = DispatchSemaphore(value: 0)
  private let asked = DispatchSemaphore(value: 0)
  private let returned = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var calls = 0
  private var isOpen = false

  init(answer: [String: String], fallback: LoginShellFallback? = nil) {
    self.answer = UserEnvironmentResolution(environment: answer, fallback: fallback)
  }

  func resolve() -> UserEnvironmentResolution {
    lock.withLock { calls += 1 }
    asked.signal()
    defer { returned.signal() }
    _ = gate.wait(timeout: .now() + 30)
    return answer
  }

  /// Lets the resolver answer. Idempotent.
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

  func waitUntilReturned(within seconds: TimeInterval) -> Bool {
    returned.wait(timeout: .now() + seconds) == .success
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
