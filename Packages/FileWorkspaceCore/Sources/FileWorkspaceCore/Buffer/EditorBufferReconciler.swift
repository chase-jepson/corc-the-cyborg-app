import DocumentCore
import Foundation

/// The result of resolving a refused save's `Conflict` by the owner's choice, expressed as the
/// `EditorBuffer` the caller should now hold.
public enum EditorConflictResolution: Sendable, Equatable {
  /// reload: the editor's content becomes the external bytes. The anchor now matches disk exactly, so
  /// an immediate re-save is clean.
  case reloadedExternal(EditorBuffer)
  /// keep-local: the in-memory bytes are UNTOUCHED. Only the anchor advances (to the external revision
  /// the owner has now acknowledged and chosen to overwrite) — a re-save now proceeds as a clean write
  /// of the ORIGINAL local bytes, not a silent one (the owner had to choose this explicitly).
  case readyToOverwrite(EditorBuffer)
  /// merge: the in-memory bytes become the three-way-merged result (conflict markers included when
  /// `report.hasConflicts`). Not auto-saved — the owner reviews/edits, then saves normally.
  case merged(EditorBuffer, MergeReport)
  /// Merge cannot safely decode one of the three exact byte revisions. The caller keeps its current
  /// buffer and conflict so Reload From Disk, Keep Mine, and Save As remain available.
  case mergeRefusedInvalidUTF8
  /// reload, but the file was removed or can't be read (QA 2026-09-30): nothing changes — the buffer
  /// keeps its edits, never stale or blank text, and the conflict stays open for another choice.
  case diskUnreadable

  /// What Chase is told when Reload From Disk can't read the file.
  public static func unreadableMessage(for url: URL) -> String {
    "Couldn't reload \(url.lastPathComponent): it was removed or can't be read. Your edits are still here."
  }

  public static func invalidUTF8MergeMessage(for url: URL) -> String {
    "Couldn't merge \(url.lastPathComponent): one version has bytes that aren't valid UTF-8. Your edits and the file on disk are still here. Choose Keep Mine, Reload From Disk, or Save As."
  }
}

/// Maps `DocumentReconciler.resolve(_:choosing:)` onto an `EditorBuffer`. Pulled out of the buffer
/// type itself because getting this wrong is exactly how a "keep mine" click would silently overwrite
/// someone else's change, or a "reload" would leave the save anchor pointed at stale bytes. Each
/// successful path anchors `base` to the disk revision it adopts; a refusal returns no replacement
/// buffer. None of these choices writes to disk by itself. Only a caller's later
/// `EditorBufferSaver.save` does, and that call depends on the correct base.
public struct EditorBufferReconciler: Sendable {
  private let reconciler = DocumentReconciler()
  private let readDisk: @Sendable (URL) -> [UInt8]?

  /// `readDisk` reads a file's current bytes (nil when it can't be read) — Reload From Disk reloads
  /// what is on disk when it is chosen.
  public init(readDisk: @escaping @Sendable (URL) -> [UInt8]? = { try? Array(Data(contentsOf: $0)) }) {
    self.readDisk = readDisk
  }

  public func resolve(_ conflict: Conflict, choosing choice: ReconciliationChoice, for buffer: EditorBuffer)
    -> EditorConflictResolution
  {
    // The file's mode as it is now: the writer that changed its bytes may have changed it too.
    let fileMode = FileMode.of(buffer.url) ?? buffer.fileMode
    switch reconciler.resolve(current(conflict, for: buffer), choosing: choice) {
    case .adoptedExternal:
      // The conflict holds the disk bytes as of the refused save. Another writer may have changed the
      // file since the banner came up; reloading the older bytes would show them as clean, stale text.
      // Removed or unreadable now: nothing to reload, and the edits stay.
      guard let onDisk = readDisk(buffer.url).map(RevisionedBytes.init) else { return .diskUnreadable }
      let snapshot = DocumentSnapshot(source: onDisk.bytes, flavor: buffer.snapshot.flavor)
      return .reloadedExternal(EditorBuffer(url: buffer.url, snapshot: snapshot, base: onDisk, fileMode: fileMode))
    case .keptLocalPendingConfirmation(_, external: let external):
      return .readyToOverwrite(
        EditorBuffer(url: buffer.url, snapshot: buffer.snapshot, base: external, fileMode: fileMode,
          requiresManualSaveAfterMerge: buffer.requiresManualSaveAfterMerge))
    case .merged(let mergedBytes, let report):
      let snapshot = DocumentSnapshot(source: mergedBytes.bytes, flavor: buffer.snapshot.flavor)
      return .merged(
        EditorBuffer(url: buffer.url, snapshot: snapshot, base: conflict.external, fileMode: fileMode,
          requiresManualSaveAfterMerge: mergedBytes.revision != conflict.external.revision), report)
    case .mergeRefusedInvalidUTF8:
      return .mergeRefusedInvalidUTF8
    }
  }

  /// `conflict` with the buffer's bytes as they are now. The conflict banner doesn't stop typing, so
  /// the buffer may hold more than it did when the save was refused; a merge built from the older
  /// bytes would drop those keystrokes.
  private func current(_ conflict: Conflict, for buffer: EditorBuffer) -> Conflict {
    let local = RevisionedBytes(buffer.snapshot.source)
    guard local.revision != conflict.local.revision,
      case .staleRefused(let refreshed) = reconciler.evaluateSave(
        base: conflict.base, local: local, onDisk: conflict.external)
    else { return conflict }
    return refreshed
  }
}
