import CoreServices
import Foundation

/// The real `FileSystemWatching` conformer: a thin wrapper over FSEvents. Deliberately minimal — one
/// watch per token, no coalescing/debouncing policy (that belongs to whatever consumes the changes),
/// no multi-threaded `stop()` hardening beyond "safe to call more than once from the same owner."
public final class FSEventsWatcher: FileSystemWatching, @unchecked Sendable {
  public init() {}

  public func watch(_ url: URL, onChange: @escaping @Sendable ([URL]) -> Void) -> any FileSystemWatchToken
  {
    FSEventsWatchToken(path: url.path, onChange: onChange)
  }
}

/// Owns one `FSEventStreamRef`. Not exported — callers only ever see it through the
/// `FileSystemWatchToken` existential returned by `FSEventsWatcher.watch`.
private final class FSEventsWatchToken: FileSystemWatchToken, @unchecked Sendable {
  private var stream: FSEventStreamRef?
  private var box: Unmanaged<CallbackBox>?

  init(path: String, onChange: @escaping @Sendable ([URL]) -> Void) {
    let box = Unmanaged.passRetained(CallbackBox(onChange: onChange))
    self.box = box

    var context = FSEventStreamContext(
      version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
    let pathsToWatch = [path] as CFArray

    let streamRef = FSEventStreamCreate(
      kCFAllocatorDefault,
      { _, clientCallBackInfo, _, eventPaths, _, _ in
        guard let info = clientCallBackInfo else { return }
        let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
        let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
        box.onChange(paths.map { URL(fileURLWithPath: $0) })
      },
      &context,
      pathsToWatch,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
      0.1,
      FSEventStreamCreateFlags(
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
          | kFSEventStreamCreateFlagUseCFTypes)
    )
    self.stream = streamRef

    if let streamRef {
      FSEventStreamSetDispatchQueue(streamRef, DispatchQueue.global(qos: .utility))
      FSEventStreamStart(streamRef)
    }
  }

  func stop() {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
    box?.release()
    box = nil
  }

  deinit {
    stop()
  }
}

private final class CallbackBox {
  let onChange: @Sendable ([URL]) -> Void
  init(onChange: @escaping @Sendable ([URL]) -> Void) {
    self.onChange = onChange
  }
}
