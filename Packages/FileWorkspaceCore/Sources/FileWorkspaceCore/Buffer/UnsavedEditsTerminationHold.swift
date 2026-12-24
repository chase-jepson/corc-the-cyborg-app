import Foundation

/// Keeps macOS from ending Corc without asking while any project holds unsaved edits (review-tabs
/// L5, defense in depth). Unsaved edits live only in memory, in every project's tabs, so the app must
/// never be ended the quiet ways: sudden termination (killed at logout or shutdown without being
/// asked) and automatic termination (quit by the system while it has no visible window). Each is turned
/// off once when the first unsaved edit appears and back on once when none is left. `ProcessInfo`
/// counts these calls, so they must balance: `update` acts only when the answer flips.
@MainActor
public final class UnsavedEditsTerminationHold {
  /// The reason macOS records for the automatic-termination hold.
  public static let reason = "Editor tabs have unsaved changes"

  private let hold: @MainActor () -> Void
  private let release: @MainActor () -> Void
  public private(set) var isHolding = false

  public init(hold: @escaping @MainActor () -> Void, release: @escaping @MainActor () -> Void) {
    self.hold = hold
    self.release = release
  }

  /// The hold on this process's `ProcessInfo`.
  public static func onProcess() -> UnsavedEditsTerminationHold {
    UnsavedEditsTerminationHold(
      hold: {
        ProcessInfo.processInfo.disableSuddenTermination()
        ProcessInfo.processInfo.disableAutomaticTermination(reason)
      },
      release: {
        ProcessInfo.processInfo.enableSuddenTermination()
        ProcessInfo.processInfo.enableAutomaticTermination(reason)
      })
  }

  /// Holds while `hasUnsavedEdits` (any project), releases when not; a repeat of the same answer does
  /// nothing.
  public func update(hasUnsavedEdits: Bool) {
    guard hasUnsavedEdits != isHolding else { return }
    isHolding = hasUnsavedEdits
    hasUnsavedEdits ? hold() : release()
  }
}
