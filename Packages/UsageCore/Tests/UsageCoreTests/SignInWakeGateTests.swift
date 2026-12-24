import XCTest
@testable import UsageCore

/// review-pp5 LOW-3 — a wake's sign-in check waits for the screen unlock, so a login keychain locked on
/// sleep is never read; one check per wake. (Whether macOS posts the unlock as expected is headed-only.)
final class SignInWakeGateTests: XCTestCase {
  /// ⟲ A wake with the screen unlocked checks at once; a later unlock checks nothing more.
  func testWakeWithTheScreenUnlockedChecksAtOnce() {
    var gate = SignInWakeGate()
    XCTAssertTrue(gate.didWake(isScreenLocked: false))
    XCTAssertFalse(gate.screenDidUnlock())
  }

  /// ⟲ A wake with the screen locked waits: the check runs at the unlock, once.
  func testWakeWithTheScreenLockedWaitsForTheUnlock() {
    var gate = SignInWakeGate()
    XCTAssertFalse(gate.didWake(isScreenLocked: true))
    XCTAssertTrue(gate.screenDidUnlock())
    XCTAssertFalse(gate.screenDidUnlock())
  }

  /// ⟲ An unlock with no wake waiting (a screen-saver lock) checks nothing.
  func testUnlockWithoutAWakeChecksNothing() {
    var gate = SignInWakeGate()
    XCTAssertFalse(gate.screenDidUnlock())
  }

  /// ⟲ Several wakes before one unlock check once.
  func testSeveralLockedWakesCheckOnceAtTheUnlock() {
    var gate = SignInWakeGate()
    XCTAssertFalse(gate.didWake(isScreenLocked: true))
    XCTAssertFalse(gate.didWake(isScreenLocked: true))
    XCTAssertTrue(gate.screenDidUnlock())
    XCTAssertFalse(gate.screenDidUnlock())
  }

  // MARK: review-pp5 LOW-B — becoming active is a fallback for a missing unlock notification

  /// ⟲ A locked wake checks when CommandOS becomes active with the screen unlocked — once: a later
  /// unlock or activation checks nothing more.
  func testBecomingActiveAfterTheUnlockChecksAWaitingWake() {
    var gate = SignInWakeGate()
    XCTAssertFalse(gate.didWake(isScreenLocked: true))
    XCTAssertTrue(gate.appDidBecomeActive(isScreenLocked: false))
    XCTAssertFalse(gate.screenDidUnlock())
    XCTAssertFalse(gate.appDidBecomeActive(isScreenLocked: false))
  }

  /// ⟲ Becoming active while the screen still reads locked checks nothing; the wake keeps waiting.
  func testBecomingActiveWhileLockedKeepsTheWakeWaiting() {
    var gate = SignInWakeGate()
    XCTAssertFalse(gate.didWake(isScreenLocked: true))
    XCTAssertFalse(gate.appDidBecomeActive(isScreenLocked: true))
    XCTAssertTrue(gate.screenDidUnlock())
  }

  /// ⟲ Becoming active with no wake waiting (an app switch, or after the unlock already checked)
  /// checks nothing.
  func testBecomingActiveWithoutAWakeChecksNothing() {
    var gate = SignInWakeGate()
    XCTAssertFalse(gate.appDidBecomeActive(isScreenLocked: false))
    XCTAssertFalse(gate.didWake(isScreenLocked: true))
    XCTAssertTrue(gate.screenDidUnlock())
    XCTAssertFalse(gate.appDidBecomeActive(isScreenLocked: false))
  }
}
