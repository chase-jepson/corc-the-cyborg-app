import DocumentCore
import Foundation

/// A clean tab picked to follow its file, with the save base it had when picked. Bytes read for it
/// apply only while the tab still has that base: a save in the meantime means the read is older than
/// what the tab now holds.
public struct FollowCandidate: Sendable, Hashable {
  public let url: URL
  public let baseRevision: String
}

extension EditorTabs {
  /// The clean tabs a file-system event batch may have changed: those whose file, or a folder above
  /// it, is in `changedPaths`. A build or a git operation touches many files; everything else in the
  /// batch — `.git/`, build folders, files not open — is never read. FSEvents reports real,
  /// standardized paths, so each batch path is only standardized (no file-system call); each tab is
  /// matched by its own standardized path and by its real path (a symlink such as /var → /private/var).
  public func followCandidates(touchedBy changedPaths: [URL]) -> [FollowCandidate] {
    let changed = changedPaths.map(\.standardizedFileURL.path)
    return buffers.filter { buffer in
      guard !buffer.isDirty else { return false }
      let own = [buffer.url.standardizedFileURL.path, Self.realPath(buffer.url)]
      return changed.contains { path in
        own.contains { $0 == path || $0.hasPrefix(path + "/") }
      }
    }.map { FollowCandidate(url: $0.url, baseRevision: $0.base.revision) }
  }

  /// Each candidate in `reads` whose tab is still clean, still has the base it had when picked, and
  /// whose file now holds different bytes — reloaded from those bytes, so a clean tab never shows
  /// stale text after another writer (an agent) changes the file.
  ///
  /// Left alone:
  /// - a tab with unsaved edits — checked here, at apply time, since the user may have typed while the
  ///   file was read. Its save meets the conflict banner, as before;
  /// - a tab saved since it was picked (its base moved): the bytes read predate that save, and
  ///   applying them would revert it;
  /// - a file whose bytes didn't change (a touch, or the editor's own save);
  /// - a file that is gone, unreadable, or too big to follow: it has no entry in `reads`. The tab keeps
  ///   its text; the missing-file handling, or the conflict banner at save, applies.
  public func followingDisk(reads: [FollowCandidate: [UInt8]]) -> EditorTabs {
    var next = self
    for (candidate, disk) in reads {
      guard let buffer = buffer(for: candidate.url), !buffer.isDirty,
        buffer.base.revision == candidate.baseRevision, disk != buffer.base.bytes
      else { continue }
      // The file's mode as it is now: the other writer may have changed it too (review-saveux P5c).
      let reloaded = EditorBuffer(
        url: buffer.url, snapshot: DocumentSnapshot(source: disk, flavor: buffer.snapshot.flavor),
        base: RevisionedBytes(disk), fileMode: FileMode.of(buffer.url) ?? buffer.fileMode)
      next = next.replacing(reloaded)
    }
    return next
  }

  /// `followCandidates(touchedBy:)` then `followingDisk(reads:)`, reading synchronously.
  public func followingDisk(changedPaths: [URL], readDisk: (URL) -> [UInt8]?) -> EditorTabs {
    var reads: [FollowCandidate: [UInt8]] = [:]
    for candidate in followCandidates(touchedBy: changedPaths) {
      reads[candidate] = readDisk(candidate.url)
    }
    return followingDisk(reads: reads)
  }

  private static func realPath(_ url: URL) -> String {
    url.resolvingSymlinksInPath().standardizedFileURL.path
  }
}
