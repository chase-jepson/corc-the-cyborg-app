import DocumentCore
import Foundation

public enum EditorBufferError: Error, Sendable, Equatable {
  case replacementRangeOutOfBounds
  /// A whole-buffer text change arrived tagged with a DIFFERENT file's URL than this buffer holds —
  /// a stale editor view still showing a previously-open file. Refused fail-closed so one file's text
  /// can never be written to another file's URL.
  case editOriginMismatch
  /// The buffer's exact bytes are not valid UTF-8, so the editor's plain-text projection is lossy
  /// (invalid bytes become U+FFFD). A whole-buffer text replace would silently overwrite the exact
  /// bytes with that lossy round-trip. Refused fail-closed — byte fidelity is sacred.
  case bufferNotUTF8Editable
}

/// A file open in the editor. `snapshot.source` — plain bytes — is the ONLY source of truth for what
/// gets saved. This type deliberately has no field for a styled/highlighted representation: syntax
/// highlighting is display-only and lives entirely outside `EditorBuffer`, so there is no path by
/// which it could leak into a save (locked constraint from WS-C's design review).
///
/// `base` is the revision this buffer was opened against (or last written to disk as of a successful
/// save) — the reconciliation anchor `EditorBufferSaver` compares against the file's current on-disk
/// bytes.
public struct EditorBuffer: Sendable, Equatable {
  public let url: URL
  public let snapshot: DocumentSnapshot
  /// A dirty Merge result stays in review across edits, moves, and suspended auto-save timers.
  public let requiresManualSaveAfterMerge: Bool
  let base: RevisionedBytes
  /// The file's permission mode when it was opened or last saved (`st_mode & 0o7777`), nil when not
  /// known: what Save Here Again gives the file back if it is gone (review-saveux LOW-5).
  let fileMode: mode_t?

  public init(url: URL, snapshot: DocumentSnapshot, base: RevisionedBytes) {
    self.init(url: url, snapshot: snapshot, base: base, fileMode: nil)
  }

  init(
    url: URL, snapshot: DocumentSnapshot, base: RevisionedBytes, fileMode: mode_t?,
    requiresManualSaveAfterMerge: Bool = false
  ) {
    self.requiresManualSaveAfterMerge = requiresManualSaveAfterMerge
    self.url = url
    self.snapshot = snapshot
    self.base = base
    self.fileMode = fileMode
  }

  /// Opens `url`, reading its exact current bytes. `flavor` is a DocumentSnapshot-carried field with
  /// no effect on any code path in this stripped-down DocumentCore (see its extraction note) — `.both`
  /// is used uniformly since the MVP treats every file type, .md included, as plain text.
  public static func open(url: URL) throws -> EditorBuffer {
    let bytes = Array(try Data(contentsOf: url))
    return EditorBuffer(
      url: url, snapshot: DocumentSnapshot(source: bytes, flavor: .both), base: RevisionedBytes(bytes),
      fileMode: FileMode.of(url))
  }

  /// Replaces exactly `range` (UTF-8 byte offsets into the CURRENT in-memory bytes) with `text`,
  /// leaving every other byte untouched — the same minimal-span discipline Task 7's DocumentEditor
  /// proved for Markdown, mirrored here (not reused: this buffer has no node/checkbox awareness).
  /// `base` carries forward unchanged; only a successful save advances it.
  public func replacingBytes(in range: Range<Int>, with text: String)
    -> Result<EditorBuffer, EditorBufferError>
  {
    let source = snapshot.source
    guard range.lowerBound >= 0, range.upperBound <= source.count else {
      return .failure(.replacementRangeOutOfBounds)
    }
    var newBytes = Array(source[0..<range.lowerBound])
    newBytes.append(contentsOf: Array(text.utf8))
    newBytes.append(contentsOf: source[range.upperBound...])
    let newSnapshot = DocumentSnapshot(source: newBytes, flavor: snapshot.flavor)
    return .success(EditorBuffer(
      url: url, snapshot: newSnapshot, base: base, fileMode: fileMode,
      requiresManualSaveAfterMerge: requiresManualSaveAfterMerge))
  }

  /// The same buffer — its bytes, unsaved edits, and save base — for a file renamed or moved to `url`.
  /// The file's bytes moved with it, so the next save compares against the same base (no false
  /// "changed on disk") and writes to the new path.
  public func retargeted(to url: URL) -> EditorBuffer {
    EditorBuffer(
      url: url, snapshot: snapshot, base: base, fileMode: fileMode,
      requiresManualSaveAfterMerge: requiresManualSaveAfterMerge)
  }

  /// True when the in-memory bytes differ from the revision this buffer was opened against (or last
  /// saved to) — i.e. there are unsaved edits. Keyed off the content SHA-256 the same way the save
  /// guard is, so an edit that restores the original bytes reads as clean again, and a successful save
  /// (which advances `base`) clears it. The tab's unsaved marker and the close-dirty-tab warning both
  /// read this, so the truth lives here rather than in any view.
  public var isDirty: Bool {
    snapshot.revision != base.revision
  }

  /// True iff the buffer's exact bytes are valid UTF-8. When false, the editor renders a LOSSY
  /// projection of the bytes (invalid sequences shown as U+FFFD), so the on-screen text can never be
  /// trusted to reproduce the file — `replacingFullText` refuses edits in that state.
  public var isEditableAsUTF8: Bool {
    String(bytes: snapshot.source, encoding: .utf8) != nil
  }

  /// The editor's fail-closed write guard. Replaces the WHOLE buffer with `text`, but ONLY when both
  /// hold:
  ///   1. `originURL` matches this buffer's URL. The editor tags every change with the URL it is bound
  ///      to; a mismatch means a stale view still showing another file reported the change, so applying
  ///      it would write file A's text to file B. Refused.
  ///   2. The buffer is clean UTF-8. Otherwise `text` is a lossy projection of non-UTF-8 bytes and
  ///      writing it would corrupt the exact bytes. Refused.
  /// This is the real data guarantee behind the editor: even if the SwiftUI view identity is wrong and
  /// a stale NSTextView survives a file switch, no keystroke can overwrite the wrong file's bytes.
  public func replacingFullText(from originURL: URL, with text: String)
    -> Result<EditorBuffer, EditorBufferError>
  {
    guard originURL == url else { return .failure(.editOriginMismatch) }
    guard isEditableAsUTF8 else { return .failure(.bufferNotUTF8Editable) }
    return replacingBytes(in: 0..<snapshot.source.count, with: text)
  }
}
