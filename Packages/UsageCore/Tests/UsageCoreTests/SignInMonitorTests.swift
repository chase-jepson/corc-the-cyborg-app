import SessionAllocation
import XCTest
@testable import UsageCore

/// PP5 — when checks run and what each account keeps: never in a snapshot run, at most one per account,
/// a sign-in session's end checks again, and an unclear answer replaces an old one. A gated fake runner
/// stands in for the CLIs (no process); every wait has a deadline.
@MainActor
final class SignInMonitorTests: XCTestCase {
  private static let claudePath = "/private/tmp/bin/claude"
  private static let codexPath = "/private/tmp/bin/codex"

  private static let signedIn = SignInRunResult(exitCode: 0, stdout: Data(), stderr: Data("Logged in using ChatGPT\n".utf8))
  private static let signedOut = SignInRunResult(exitCode: 1, stdout: Data(), stderr: Data("Not logged in\n".utf8))
  private static let stopped = SignInRunResult(exitCode: nil, stdout: Data(), stderr: Data(), wasStopped: true)

  /// Codex-shaped probes for both accounts (the parser is Codex's for both: only the runs differ).
  private func probe(_ subscription: Subscription, path: String) -> SignInProbe {
    SignInProbe(
      subscription: subscription,
      makeCommand: {
        SignInCommand(
          executableURL: URL(fileURLWithPath: path), arguments: ["login", "status"], environment: [:],
          workingDirectory: URL(fileURLWithPath: "/private/tmp"), timeout: 5)
      },
      parse: { CodexSignInParser.signal(exitCode: $0, stdout: $1, stderr: $2) })
  }

  private func monitor(_ runner: GatedSignInRunner, runsChecks: Bool = true, codexOnly: Bool = false) -> SignInMonitor {
    let codex = probe(.codexPersonal, path: Self.codexPath)
    let probes = codexOnly ? [codex] : [probe(.claudePersonal, path: Self.claudePath), codex]
    return SignInMonitor(probes: probes, runner: runner, runsChecks: runsChecks)
  }

  /// Waits (≤ 5 s, real sleeps) until `condition` holds.
  private func waitUntil(_ label: String, _ condition: () -> Bool) async {
    for _ in 0..<500 where !condition() {
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(condition(), "timed out waiting: \(label)")
  }

  /// ⟲ Acceptance: a snapshot run never checks — not at launch, wake, Settings or a sign-in's end.
  func testSnapshotRunNeverChecks() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut], Self.claudePath: [Self.signedOut]])
    let monitor = monitor(runner, runsChecks: false)
    await monitor.checkAll()
    await monitor.checkAfterSignIn(.codexPersonal)
    XCTAssertEqual(runner.runCount, 0)
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .unknown)
    XCTAssertEqual(monitor.signal(for: .claudePersonal), .unknown)
  }

  /// Each account keeps its own answer.
  func testEachAccountKeepsItsOwnAnswer() async {
    let runner = GatedSignInRunner(results: [Self.claudePath: [Self.signedIn], Self.codexPath: [Self.signedOut]])
    let monitor = monitor(runner)
    await monitor.checkAll()
    XCTAssertEqual(monitor.signal(for: .claudePersonal), .signedIn)
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .signedOut)
    XCTAssertEqual(monitor.signal(for: .claudeWork), .unknown, "an account with no probe")
  }

  /// ⟲ At most one check per account runs: a second request while one runs joins it.
  func testAtMostOneCheckPerAccountRuns() async {
    let runner = GatedSignInRunner(
      results: [Self.claudePath: [Self.signedIn], Self.codexPath: [Self.signedOut]], isOpen: false)
    let monitor = monitor(runner)
    let first = Task { await monitor.checkAll() }
    await waitUntil("both accounts' checks started") { runner.runCount == 2 }
    let second = Task { await monitor.checkAll() }
    let third = Task { await monitor.checkAll() }
    try? await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(runner.runCount, 2, "a second check started while one ran")
    runner.open()
    await first.value
    await second.value
    await third.value
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .signedOut)
  }

  /// ⟲ A sign-in session's end: the check already running started before it, so after it ends one more
  /// check runs, and its answer is the one kept.
  func testSignInEndChecksAgainAfterARunningCheck() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut, Self.signedIn]], isOpen: false)
    let monitor = monitor(runner, codexOnly: true)
    let launch = Task { await monitor.checkAll() }
    await waitUntil("the launch check started") { runner.runCount == 1 }
    let afterSignIn = Task { await monitor.checkAfterSignIn(.codexPersonal) }
    try? await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(runner.runCount, 1, "two checks ran at once")
    runner.open()
    await launch.value
    await afterSignIn.value
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .signedIn)
  }

  /// ⟲ An answer the check could not give (stopped, failed) replaces an older one: an old "signed out"
  /// must not outlive it.
  func testUnclearAnswerReplacesAnOldOne() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut, Self.stopped]])
    let monitor = monitor(runner, codexOnly: true)
    await monitor.checkAll()
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .signedOut)
    await monitor.checkAll()
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .unknown)
  }

  /// ⟲ Quit: a check stopped mid-run publishes nothing, and a later request checks afresh.
  func testStoppedCheckPublishesNothing() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut, Self.signedIn]], isOpen: false)
    let monitor = monitor(runner, codexOnly: true)
    let launch = Task { await monitor.checkAll() }
    await waitUntil("the launch check started") { runner.runCount == 1 }
    monitor.stop()
    runner.open()
    await launch.value
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .unknown, "a stopped check published")
    await monitor.checkAll()
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .signedIn)
  }

  // MARK: Quit path (review-pp5 LOW-4)

  /// ⟲ A request after a stop: the stopped check may still be dying, so the new one waits for it — two
  /// never run at once.
  func testRequestAfterStopWaitsForTheStoppedCheck() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut, Self.signedIn]], isOpen: false)
    let monitor = monitor(runner, codexOnly: true)
    let first = Task { await monitor.checkAll() }
    await waitUntil("the first check started") { runner.runCount == 1 }
    monitor.stop()
    let second = Task { await monitor.checkAll() }
    let third = Task { await monitor.checkAll() }
    try? await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(runner.runCount, 1, "a check started while the stopped one still ran")
    runner.open()
    await first.value
    await second.value
    await third.value
    XCTAssertEqual(runner.runCount, 2)
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .signedIn)
  }

  /// ⟲ A second stop while a check waits behind a stopped one: the waiting check never starts.
  func testCheckStoppedWhileWaitingItsTurnNeverStarts() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut]], isOpen: false)
    let monitor = monitor(runner, codexOnly: true)
    let first = Task { await monitor.checkAll() }
    await waitUntil("the first check started") { runner.runCount == 1 }
    monitor.stop()
    let second = Task { await monitor.checkAll() }
    try? await Task.sleep(for: .milliseconds(100))
    monitor.stop()
    runner.open()
    await first.value
    await second.value
    XCTAssertEqual(runner.runCount, 1, "a check stopped while it waited its turn still ran")
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .unknown)
  }

  // MARK: Usage turning to signed in (review-pp5 LOW-1)

  private func usage(_ signal: SignInSignal, at date: Date) -> AccountUsage {
    let reading = UsageReading(
      plan: "max", fiveHour: nil, weekly: UsageWindow(usedPercent: 20), observedAt: date, source: .live)
    let state: UsageState = signal == .signedIn ? .fresh(reading) : .unavailable(reason: "not signed in")
    return AccountUsage(
      subscription: .codexPersonal, state: state, quota: QuotaFactsMapper.map(state, subscription: .codexPersonal, now: date),
      failure: signal == .signedIn ? nil : .notSignedIn, isRefreshing: false, outcomeAt: date)
  }

  /// ⟲ Usage turns to "signed in to a plan" after a "signed out" check — a sign-in from a terminal: the
  /// account is checked again.
  func testUsageTurningToSignedInAfterASignedOutCheckChecksAgain() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut, Self.signedIn]])
    let monitor = monitor(runner, codexOnly: true)
    await monitor.checkAll()
    monitor.usageDidRead(usage(.noSubscriptionSignIn, at: Date()))
    XCTAssertEqual(runner.runCount, 1, "usage still says not signed in: nothing changed")
    monitor.usageDidRead(usage(.signedIn, at: Date()))
    await waitUntil("the check ran again") { monitor.signal(for: .codexPersonal) == .signedIn }
    XCTAssertEqual(runner.runCount, 2)
  }

  /// ⟲ Only the turn counts: a reading that stays "signed in" never checks again, so two sources that
  /// keep disagreeing cannot keep starting checks.
  func testSteadySignedInReadingChecksOnlyOnce() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut]])
    let monitor = monitor(runner, codexOnly: true)
    await monitor.checkAll()
    monitor.usageDidRead(usage(.signedIn, at: Date()))
    await waitUntil("the check ran again") { runner.runCount == 2 }
    try? await Task.sleep(for: .milliseconds(100))
    monitor.usageDidRead(usage(.signedIn, at: Date()))
    monitor.usageDidRead(usage(.signedIn, at: Date()))
    try? await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(runner.runCount, 2)
  }

  /// ⟲ A reading that agrees with a "signed in" check, or comes before any check, checks nothing.
  func testReadingThatAgreesOrPrecedesAnyCheckChecksNothing() async {
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedIn]])
    let monitor = monitor(runner, codexOnly: true)
    monitor.usageDidRead(usage(.signedIn, at: Date()))
    try? await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(runner.runCount, 0, "a reading with no check yet started one")
    await monitor.checkAll()
    monitor.usageDidRead(usage(.noSubscriptionSignIn, at: Date()))
    monitor.usageDidRead(usage(.signedIn, at: Date()))
    try? await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(runner.runCount, 1)
  }

  /// ⟲ Each answer carries the time it came; an unknown answer has none to weigh.
  func testAnswersCarryTheirTimeAndUnknownHasNone() async {
    let checkedAt = Date(timeIntervalSince1970: 1_790_000_000)
    let runner = GatedSignInRunner(results: [Self.codexPath: [Self.signedOut, Self.stopped]])
    let monitor = SignInMonitor(
      probes: [probe(.codexPersonal, path: Self.codexPath)], runner: runner, runsChecks: true, now: { checkedAt })
    XCTAssertNil(monitor.checkedAt(for: .codexPersonal))
    await monitor.checkAll()
    XCTAssertEqual(monitor.checkedAt(for: .codexPersonal), checkedAt)
    await monitor.checkAll()
    XCTAssertEqual(monitor.signal(for: .codexPersonal), .unknown)
    XCTAssertNil(monitor.checkedAt(for: .codexPersonal))
  }
}

/// Answers each run from a per-CLI queue (the last answer repeats), after a gate opens. Never starts a
/// process. The gate opens by itself after 5 s, so a broken test fails instead of hanging.
final class GatedSignInRunner: SignInRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var queues: [String: [SignInRunResult]]
  private var isOpen: Bool
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var runs = 0

  init(results: [String: [SignInRunResult]], isOpen: Bool = true) {
    queues = results
    self.isOpen = isOpen
    if !isOpen {
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(5))
        self?.open()
      }
    }
  }

  var runCount: Int { lock.withLock { runs } }

  /// Holds the next runs until `open()` — or 5 s, so a broken test fails instead of hanging.
  func close() {
    lock.withLock { isOpen = false }
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(5))
      self?.open()
    }
  }

  func open() {
    let waiting = lock.withLock {
      isOpen = true
      defer { waiters = [] }
      return waiters
    }
    waiting.forEach { $0.resume() }
  }

  func run(_ command: SignInCommand) async -> SignInRunResult {
    let path = command.executableURL.path
    lock.withLock { runs += 1 }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let isWaiting = lock.withLock {
        if isOpen { return false }
        waiters.append(continuation)
        return true
      }
      if !isWaiting { continuation.resume() }
    }
    return lock.withLock {
      guard var queue = queues[path], let next = queue.first else {
        return SignInRunResult(exitCode: nil, stdout: Data(), stderr: Data())
      }
      if queue.count > 1 { queue.removeFirst() }
      queues[path] = queue
      return next
    }
  }
}
