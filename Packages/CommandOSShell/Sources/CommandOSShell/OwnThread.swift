import Foundation

/// Blocking work awaited from async code on a thread of its own. A wait there (a read of the login
/// environment, a child process) never holds one of the shared pool's few threads, which every other
/// task needs.
public enum OwnThread {
  public static func run<Value: Sendable, Failure: Error>(
    _ body: @escaping @Sendable () throws(Failure) -> Value
  ) async throws(Failure) -> Value {
    let result: Result<Value, Failure> = await withCheckedContinuation { continuation in
      Thread.detachNewThread { continuation.resume(returning: Result(catching: body)) }
    }
    return try result.get()
  }
}
