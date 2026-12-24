import Foundation

/// When the wake check runs (review-pp5 LOW-3): never while the screen is locked. Claude reads its
/// sign-in through the Keychain, and a login keychain set to lock on sleep is still locked at wake — the
/// read would then prompt, or fail and read as "signed out". So a wake with the screen locked waits for
/// the unlock; a wake with the screen unlocked checks at once. One check per wake: an unlock with no wake
/// waiting checks nothing, and several wakes before one unlock check once.
///
/// Corc becoming the active app also lets a waiting wake check, once the screen reads unlocked
/// (review-pp5 LOW-B): a fallback for an unlock path that never posts the unlock notification. Still one
/// check per wake, whichever comes first.
public struct SignInWakeGate: Sendable, Equatable {
  private var isWakeWaiting = false

  public init() {}

  /// The Mac woke. True: check now.
  public mutating func didWake(isScreenLocked: Bool) -> Bool {
    isWakeWaiting = isScreenLocked
    return !isScreenLocked
  }

  /// The screen was unlocked. True: a wake was waiting for it — check now.
  public mutating func screenDidUnlock() -> Bool {
    defer { isWakeWaiting = false }
    return isWakeWaiting
  }

  /// Corc became the active app. True: a wake was waiting and the screen now reads unlocked —
  /// check now. While the screen still reads locked, the wake keeps waiting.
  public mutating func appDidBecomeActive(isScreenLocked: Bool) -> Bool {
    guard isWakeWaiting, !isScreenLocked else { return false }
    isWakeWaiting = false
    return true
  }
}
