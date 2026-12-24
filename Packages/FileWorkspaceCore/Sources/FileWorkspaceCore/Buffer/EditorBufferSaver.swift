import DocumentCore
import Foundation

/// A save outcome. `.conflict` means the write was REFUSED — the on-disk bytes are left exactly as
/// they were; neither the external writer's bytes nor the buffer's local edit is discarded, and the
/// caller resolves via `DocumentReconciler.resolve(_:choosing:)` (reload / keep-local / merge).
public enum EditorSaveResult: Sendable, Equatable {
  case saved(EditorBuffer)
  case conflict(Conflict)
  /// Nothing was written: the user answers first (`SaveQuestion`) — the file is read-only, or gone.
  case mustAsk(SaveQuestion)
  /// Nothing was written: Save Here Again can't put the file back — its folder is gone too, or the
  /// place leads out of the project — so the only way left is a new place (Save As). Only `saveAgain`
  /// gives it.
  case mustSaveElsewhere(SaveElsewhereReason)
}

/// Writes an `EditorBuffer`'s bytes — and ONLY its bytes, never any styled/highlighted string — to
/// disk, refusing (fail-closed) if the file changed externally since the buffer's `base` revision. A
/// read-only or gone file is asked about first (`SaveQuestion`), and a locked one is refused.
public struct EditorBufferSaver: Sendable {
  private let reconciler = DocumentReconciler()
  private let replacement: FileReplacement

  public init() {
    self.init(replacement: FileReplacement())
  }

  init(replacement: FileReplacement) {
    self.replacement = replacement
  }

  /// Saves `buffer` to its file. `overwritingReadOnly`: the user chose Overwrite for a read-only file.
  public func save(_ buffer: EditorBuffer, overwritingReadOnly: Bool = false) throws -> EditorSaveResult {
    switch SaveTargetState.read(buffer.url).verdict(for: buffer.url, overwritingReadOnly: overwritingReadOnly) {
    case .write: break
    case .ask(let question): return .mustAsk(question)
    case .refuse(let refusal): throw refusal
    }
    let onDisk = RevisionedBytes(Array(try Data(contentsOf: buffer.url)))
    let local = RevisionedBytes(buffer.snapshot.save())
    switch reconciler.evaluateSave(base: buffer.base, local: local, onDisk: onDisk) {
    case .cleanSave(let bytes):
      // Atomic: a new file beside it is flushed (`fsync`, as `Data.write(.atomic)` did) and renamed into
      // place, so a crash or error mid-write never leaves a truncated / half-written file on disk. The
      // new file keeps the old one's permissions and extended attributes — Finder tags and the like,
      // which `Data.write(.atomic)` dropped (`FileReplacement`). The reconciler keys off SHA-256
      // content, not xattrs or hardlinks.
      // Written to the file a link points to (through a chain, to the last one), as most editors do:
      // the rename replaced the link itself, so the target kept the old text (review MED-2). The read
      // above already went through the link.
      try replacement.replace(buffer.url.resolvingSymlinksInPath(), with: bytes.bytes)
      return .saved(
        EditorBuffer(url: buffer.url, snapshot: buffer.snapshot, base: bytes, fileMode: FileMode.of(buffer.url)))
    case .staleRefused(let conflict):
      return .conflict(conflict)
    }
  }

  /// Save Here Again: puts the file of `buffer`, gone from its path, back there — or, for a link that
  /// points at nothing now, the file the link points to — with the mode it had when opened or last
  /// saved. If a file is there again meanwhile, this is the usual save, which never overwrites a file
  /// that changed (a conflict). Nothing is written (`.mustSaveElsewhere`) when the folder is gone too, or
  /// when the place is not inside `projectRoot`: a link an agent pointed out of the project, or a folder
  /// on the way that became such a link, must never lead the user's text there (review-saveux MED-1).
  public func saveAgain(_ buffer: EditorBuffer, within projectRoot: URL) throws -> EditorSaveResult {
    guard case .missing(let isFolderThere) = SaveTargetState.read(buffer.url) else { return try save(buffer) }
    guard isFolderThere else { return .mustSaveElsewhere(.folderGone) }
    guard let target = LinkChain.end(of: buffer.url), LinkChain.isInside(target, root: projectRoot) else {
      return .mustSaveElsewhere(.outsideProject)
    }
    let bytes = buffer.snapshot.save()
    guard try replacement.create(target, with: bytes, mode: buffer.fileMode) else { return try save(buffer) }
    return .saved(
      EditorBuffer(
        url: buffer.url, snapshot: buffer.snapshot, base: RevisionedBytes(bytes), fileMode: FileMode.of(target)))
  }

  /// Save As: writes `buffer`'s bytes to `url`, and gives the buffer as that file's, with nothing
  /// unsaved. Where nothing is, a new file. Where a file is (the save panel's Replace was chosen), the
  /// usual replacement, which keeps its permissions and extended attributes — after the same question
  /// ⌘S asks about a read-only file (R7; review-saveas LOW-2), also for one the user can't read, in its
  /// Save As wording: `.mustAsk(.replacingReadOnly)`, nothing written, until `overwritingReadOnly` (the
  /// user chose Overwrite). A link there is written through only when
  /// it leads to a file inside `projectRoot`; a link that points at nothing, or out of the project, is
  /// replaced itself: the panel's Replace was about that name, never about a file wherever it points
  /// (review-saveux LOW-1, P3b). A locked file is refused.
  public func save(
    _ buffer: EditorBuffer, as url: URL, within projectRoot: URL, overwritingReadOnly: Bool = false
  ) throws -> SaveAsResult<EditorBuffer> {
    let bytes = buffer.snapshot.save()
    let saved = {
      EditorBuffer(url: url, snapshot: buffer.snapshot, base: RevisionedBytes(bytes), fileMode: FileMode.of(url))
    }
    if LinkChain.isLink(url), !Self.leadsInside(url, root: projectRoot) {
      try replacement.replaceLink(url, with: bytes)
      return .saved(saved())
    }
    let state = SaveTargetState.read(url)
    if case .missing = state {
      guard try replacement.create(url, with: bytes) else {
        throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
      }
      return .saved(saved())
    }
    if case .present(let access) = state {
      if access.isLocked { throw SaveRefusal.locked(url) }
      // Asked about even when it can't be read (a 0000 file, a root-owned 0600 one): ⌘S's `verdict`
      // skips the question there because its own read fails first, but Save As never reads the file, so
      // its replace would go through unasked (review-saveas LOW-2b).
      if !access.isWritable, access.isFolderWritable, !overwritingReadOnly { return .mustAsk(.replacingReadOnly) }
    }
    try replacement.replace(url.resolvingSymlinksInPath(), with: bytes)
    return .saved(saved())
  }

  /// Whether the link at `url` leads to a file that is there, inside `root`.
  private static func leadsInside(_ url: URL, root: URL) -> Bool {
    guard FileIdentity(url) != nil, let end = LinkChain.end(of: url) else { return false }
    return LinkChain.isInside(end, root: root)
  }
}
