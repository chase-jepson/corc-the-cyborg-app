import Foundation

/// A file's size and modification date — enough to skip reading a file that hasn't changed since it
/// was last looked at.
public struct DiskStamp: Sendable, Equatable {
  public let size: Int
  public let modified: Date

  public init(size: Int, modified: Date) {
    self.size = size
    self.modified = modified
  }

  /// The stamp of the file `url` names, through any link: a link's own size and date never change when
  /// its target does, so a tab opened through one stopped following after the first change (review MED-2).
  static func of(_ url: URL) -> DiskStamp? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
      let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date
    else { return nil }
    return DiskStamp(size: size, modified: modified)
  }
}

/// What one pass read: every file's current stamp, and the bytes of each file whose stamp changed.
public struct DiskReadResult: Sendable, Equatable {
  public let stamps: [URL: DiskStamp]
  public let bytes: [URL: [UInt8]]
}

public enum DiskReader {
  /// The largest file a clean tab follows. Bigger files are left to the conflict banner at save —
  /// in the spirit of `HighlightBudget`: reading, comparing and adopting megabytes on every change an
  /// agent makes would stall the editor.
  public static let maxFollowedBytes = 2 * 1024 * 1024

  /// Stamps each of `urls` and reads only those whose stamp differs from `known` (or is not known)
  /// and that are no bigger than `maxFollowedBytes`. A file that is gone gets neither.
  public static func read(_ urls: [URL], known: [URL: DiskStamp]) -> DiskReadResult {
    var stamps: [URL: DiskStamp] = [:]
    var bytes: [URL: [UInt8]] = [:]
    for url in urls {
      guard let stamp = DiskStamp.of(url) else { continue }
      stamps[url] = stamp
      guard stamp != known[url], stamp.size <= maxFollowedBytes,
        let data = try? Data(contentsOf: url)
      else { continue }
      bytes[url] = Array(data)
    }
    return DiskReadResult(stamps: stamps, bytes: bytes)
  }
}

/// Runs "clean tabs follow the disk" for a stream of file-system event batches, cheaply:
/// - one pass at a time. Batches that arrive during a pass are merged and handled by the next one, so a
///   burst of events (a build, an agent's git churn) costs a pass or two, not one per batch;
/// - a pass reads only the clean tabs the batch touched (`candidates`), off the main actor, and skips a
///   file whose size and modification date haven't changed since it was last read;
/// - `apply` gets the bytes read, keyed by the candidate (with the save base it had when picked), and
///   decides on the main actor, against the tabs as they are then.
@MainActor
public final class DiskFollower {
  public typealias Reader = @Sendable ([URL], [URL: DiskStamp]) async -> DiskReadResult

  private let candidates: ([URL]) -> [FollowCandidate]
  private let apply: ([FollowCandidate: [UInt8]]) -> Void
  private let read: Reader
  private var pending: [URL] = []
  private var isRunning = false
  private var stamps: [URL: DiskStamp] = [:]

  public init(
    candidates: @escaping ([URL]) -> [FollowCandidate],
    apply: @escaping ([FollowCandidate: [UInt8]]) -> Void,
    read: @escaping Reader = { urls, known in
      await Task.detached(priority: .utility) { DiskReader.read(urls, known: known) }.value
    }
  ) {
    self.candidates = candidates
    self.apply = apply
    self.read = read
  }

  /// Queues a file-system event batch.
  public func changed(_ paths: [URL]) {
    pending.append(contentsOf: paths)
    guard !isRunning else { return }
    isRunning = true
    Task { await drain() }
  }

  private func drain() async {
    defer { isRunning = false }
    while !pending.isEmpty {
      let paths = pending
      pending = []
      let picked = candidates(paths)
      guard !picked.isEmpty else { continue }
      let urls = picked.map(\.url)
      let result = await read(urls, stamps)
      var reads: [FollowCandidate: [UInt8]] = [:]
      for candidate in picked { reads[candidate] = result.bytes[candidate.url] }
      apply(reads)
      // A tab that turned dirty while its file was read wasn't reloaded. Forget its stamp, so the
      // change is read again once the tab is clean.
      let stillClean = Set(candidates(urls).map(\.url))
      for url in urls {
        stamps[url] = stillClean.contains(url) ? result.stamps[url] : nil
      }
    }
  }
}
