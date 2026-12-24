import XCTest

@testable import SessionPaneCore

final class PaneStatusClassifierTests: XCTestCase {
  private let threshold: UInt64 = 5_000_000_000

  func testRecentOutputJustUnderThresholdIsWorking() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 0, lastOutputAtNanos: 10_000)
    let status = PaneStatusClassifier.classify(
      snapshot, kind: .agent, nowNanos: 10_000 + threshold - 1, idleThresholdNanos: threshold)
    XCTAssertEqual(status, .working)
  }

  func testQuietForExactlyThresholdIsWaitingSinceLastOutput() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 0, lastOutputAtNanos: 10_000)
    let status = PaneStatusClassifier.classify(
      snapshot, kind: .agent, nowNanos: 10_000 + threshold, idleThresholdNanos: threshold)
    XCTAssertEqual(status, .waiting(sinceNanos: 10_000))
  }

  func testExitBeatsRecentOutput() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 0, lastOutputAtNanos: 10_000, exit: .code(3))
    let status = PaneStatusClassifier.classify(snapshot, kind: .agent, nowNanos: 10_001, idleThresholdNanos: threshold)
    XCTAssertEqual(status, .exited(.code(3)))
  }

  func testNoOutputYetCountsFromLaunch() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 1_000)
    XCTAssertEqual(
      PaneStatusClassifier.classify(snapshot, kind: .agent, nowNanos: 1_000 + threshold - 1, idleThresholdNanos: threshold),
      .working)
    XCTAssertEqual(
      PaneStatusClassifier.classify(snapshot, kind: .agent, nowNanos: 1_000 + threshold, idleThresholdNanos: threshold),
      .waiting(sinceNanos: 1_000))
  }

  func testClockBehindLastOutputReadsAsWorking() {
    // A snapshot taken on another thread can carry an output stamp a hair newer than the caller's
    // "now" — that must not underflow into a huge quiet time.
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 0, lastOutputAtNanos: 50_000)
    XCTAssertEqual(
      PaneStatusClassifier.classify(snapshot, kind: .agent, nowNanos: 40_000, idleThresholdNanos: threshold), .working)
  }

  func testHeaderReadsWaitingAsSoonAsAgentIsVisiblyWaiting() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 1_000, lastOutputAtNanos: 10_000)
    XCTAssertEqual(
      PaneStatusClassifier.headerStatus(
        snapshot, kind: .agent, nowNanos: 10_001, visiblyAwaitingInput: true),
      .waiting(sinceNanos: 10_000))
    XCTAssertEqual(
      PaneStatusClassifier.headerStatus(
        snapshot, kind: .agent, nowNanos: 10_001, visiblyAwaitingInput: false),
      .working)
  }

  func testVisibleWaitingDoesNotChangeShellOrExit() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 1_000, lastOutputAtNanos: 10_000)
    XCTAssertEqual(
      PaneStatusClassifier.headerStatus(
        snapshot, kind: .shell, nowNanos: 10_001, visiblyAwaitingInput: true),
      .working)
    let exited = PaneActivitySnapshot(launchedAtNanos: 1_000, lastOutputAtNanos: 10_000, exit: .code(0))
    XCTAssertEqual(
      PaneStatusClassifier.headerStatus(
        exited, kind: .agent, nowNanos: 10_001, visiblyAwaitingInput: true),
      .exited(.code(0)))
  }

  // Chase ruling 2026-09-27: a quiet shell is not waiting on you — it reads as a neutral Idle.
  func testQuietShellIsIdleNotWaiting() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 0, lastOutputAtNanos: 10_000)
    XCTAssertEqual(
      PaneStatusClassifier.classify(
        snapshot, kind: .shell, nowNanos: 10_000 + threshold, idleThresholdNanos: threshold),
      .idle(sinceNanos: 10_000))
  }

  func testShellWithNoOutputYetIsIdleFromLaunch() {
    let snapshot = PaneActivitySnapshot(launchedAtNanos: 1_000)
    XCTAssertEqual(
      PaneStatusClassifier.classify(snapshot, kind: .shell, nowNanos: 1_000 + threshold, idleThresholdNanos: threshold),
      .idle(sinceNanos: 1_000))
  }

  func testShellWorkingAndExitedAreUnchanged() {
    let busy = PaneActivitySnapshot(launchedAtNanos: 0, lastOutputAtNanos: 10_000)
    XCTAssertEqual(
      PaneStatusClassifier.classify(busy, kind: .shell, nowNanos: 10_000 + threshold - 1, idleThresholdNanos: threshold),
      .working)
    let ended = PaneActivitySnapshot(launchedAtNanos: 0, lastOutputAtNanos: 10_000, exit: .code(0))
    XCTAssertEqual(
      PaneStatusClassifier.classify(ended, kind: .shell, nowNanos: 10_000 + threshold, idleThresholdNanos: threshold),
      .exited(.code(0)))
  }

  func testDefaultThresholdIsFiveSeconds() {
    XCTAssertEqual(PaneStatusClassifier.defaultIdleThresholdNanos, 5_000_000_000)
  }

  func testPaneExitMapsTerminationReason() {
    XCTAssertEqual(PaneExit(PTYTerminationFixture.exit(3)), .code(3))
    XCTAssertEqual(PaneExit(PTYTerminationFixture.signal(9)), .signal(9))
  }
}

final class PaneStatusLabelTests: XCTestCase {
  func testLabels() {
    XCTAssertEqual(PaneStatus.working.label, "Working")
    XCTAssertEqual(PaneStatus.waiting(sinceNanos: 1).label, "Waiting")
    XCTAssertEqual(PaneStatus.idle(sinceNanos: 1).label, "Idle")
    XCTAssertEqual(PaneStatus.exited(.code(3)).label, "Exited (code 3)")
    XCTAssertEqual(PaneStatus.exited(.signal(9)).label, "Exited (signal 9)")
    XCTAssertEqual(PaneStatus.exited(.unknown).label, "Exited")
  }

  /// A cell too narrow for "Exited (code 0)" shows "Exited"; the other words are already short.
  func testShortLabels() {
    XCTAssertEqual(PaneStatus.working.shortLabel, "Working")
    XCTAssertEqual(PaneStatus.waiting(sinceNanos: 1).shortLabel, "Waiting")
    XCTAssertEqual(PaneStatus.idle(sinceNanos: 1).shortLabel, "Idle")
    XCTAssertEqual(PaneStatus.exited(.code(127)).shortLabel, "Exited")
    XCTAssertEqual(PaneStatus.exited(.signal(9)).shortLabel, "Exited")
    XCTAssertEqual(PaneStatus.exited(.unknown).shortLabel, "Exited")
  }
}
