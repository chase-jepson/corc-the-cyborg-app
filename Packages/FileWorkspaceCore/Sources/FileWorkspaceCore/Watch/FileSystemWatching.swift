import Foundation

/// A live subscription returned by `FileSystemWatching.watch`. Calling `stop()` more than once, or
/// after the watcher itself is gone, must be safe and a no-op.
public protocol FileSystemWatchToken: Sendable {
  func stop()
}

/// The FS-watching SEAM. Behind a protocol so higher layers (the file tree, Phase 2's UI) can depend
/// on it and substitute a fake in their own tests, without ever touching real FSEvents. The one real
/// conformer is `FSEventsWatcher`.
public protocol FileSystemWatching: Sendable {
  /// Starts watching `url` (recursively, for a directory). `onChange` is called with the changed
  /// paths whenever the OS reports activity under `url`, on an unspecified queue. Returns a token —
  /// call `stop()` on it to end the subscription.
  func watch(_ url: URL, onChange: @escaping @Sendable ([URL]) -> Void) -> any FileSystemWatchToken
}
