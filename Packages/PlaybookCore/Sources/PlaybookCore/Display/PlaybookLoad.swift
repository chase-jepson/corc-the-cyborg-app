import Foundation

/// A window load whose result lands only if its task was not cancelled while it ran (review-pbfix
/// round 2 LOW-A). SwiftUI cancels a `.task(id:)` when its id changes and starts a new load; the old
/// one, finishing later, would otherwise overwrite the newer result.
public enum PlaybookLoad {
  /// `load`'s value, or `CancellationError` when the task was cancelled meanwhile — even if `load`
  /// itself ended with a value. Runs on the caller's actor.
  public static func fresh<Value>(
    isolation: isolated (any Actor)? = #isolation, _ load: () async throws -> Value
  ) async throws -> Value {
    let value = try await load()
    try Task.checkCancellation()
    return value
  }
}
