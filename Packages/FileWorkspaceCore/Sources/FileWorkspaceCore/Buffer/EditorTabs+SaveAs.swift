import Darwin
import Foundation

extension EditorTabs {
  /// Save As for the tab at `url` (owner rulings R9 and R24, 2026-10-02: a gone file's, and File ▸
  /// Save As…): writes its text to `newURL` (`EditorBufferSaver.save(_:as:within:overwritingReadOnly:)`,
  /// which follows a link only inside `projectRoot`), and nothing else: the old file stays as it was
  /// last saved. The tab then holds the new file, with nothing unsaved; it keeps its place in the
  /// strip, and stays active if it was. A read-only file at `newURL` is asked about first (R7), as ⌘S
  /// asks: `.mustAsk`, nothing written, until `overwritingReadOnly`. Refused, with nothing written, when
  /// another tab holds `newURL` — by its path, or as the same file on disk (another spelling on a
  /// case-insensitive volume, or a link): two tabs would hold one file. A failed write throws and
  /// changes nothing, so the text stays in its tab, unsaved.
  public func savingAs(
    _ url: URL, to newURL: URL, within projectRoot: URL, with saver: EditorBufferSaver,
    overwritingReadOnly: Bool = false
  ) throws -> SaveAsResult<EditorTabs> {
    guard let buffer = buffer(for: url) else { return .saved(self) }
    let newPath = newURL.standardizedFileURL.path
    let newFile = FileIdentity(newURL)
    let isOpenElsewhere = buffers.contains { other in
      other.url != url
        && (other.url.standardizedFileURL.path == newPath || (newFile != nil && FileIdentity(other.url) == newFile))
    }
    if isOpenElsewhere {
      throw SaveRefusal.openInAnotherTab(newURL)
    }
    switch try saver.save(buffer, as: newURL, within: projectRoot, overwritingReadOnly: overwritingReadOnly) {
    case .saved(let saved): return .saved(replacing(url, with: saved))
    case .mustAsk(let question): return .mustAsk(question)
    }
  }
}

/// What a Save As came to: the saver's buffer (`EditorBufferSaver.save(_:as:within:overwritingReadOnly:)`)
/// or the tabs (`EditorTabs.savingAs`).
public enum SaveAsResult<Saved: Sendable & Equatable>: Sendable, Equatable {
  /// Written: the buffer as the new file's, or the tabs with the tab holding it.
  case saved(Saved)
  /// Nothing was written: the file chosen is read-only, and the user answers first (R7).
  case mustAsk(SaveQuestion)
}

/// What the Save As panel chose for a tab (File ▸ Save As…, owner ruling R24, 2026-10-02).
public enum SaveAsChoice {
  /// Whether `chosen` is the file the tab at `url` shows, while it is on disk: the same path, another
  /// spelling of it on a case-insensitive volume, or a link to it. The panel starts on that name, so
  /// Save then Replace picks it. The App then saves the tab as ⌘S does — the read-only question, and
  /// the conflict banner for a change made on disk — where Save As would replace the file without
  /// either. With nothing there, the path is a new file for Save As to write. A hard link is another
  /// name, so another file (review-saveas LOW-1): Save As's rename gives that name its own file, and the
  /// tab's file keeps its text.
  public static func isOwnFile(_ chosen: URL, ofTabAt url: URL) -> Bool {
    isOwnFile(chosen, ofTabAt: url, realPath: LinkChain.realPath)
  }

  /// `isOwnFile(_:ofTabAt:)` with `realPath` in place of `LinkChain.realPath`, for a test's.
  static func isOwnFile(_ chosen: URL, ofTabAt url: URL, realPath: (URL) -> String?) -> Bool {
    var own = stat()
    var other = stat()
    guard stat(url.path, &own) == 0, stat(chosen.path, &other) == 0, own.st_dev == other.st_dev,
      own.st_ino == other.st_ino
    else { return false }
    // One name on disk: every path to the file is that name. More names: the same one, as `realpath`
    // gives it — links followed, and the name's own spelling, which is how it tells a spelling of the
    // name from a hard link.
    guard own.st_nlink > 1 else { return true }
    // No name though the file is there: its own file, so the save is ⌘S's, which checks for a change on
    // disk. "Another file" would send Save As's replace at this file with no check.
    guard let ownName = realPath(url), let otherName = realPath(chosen) else { return true }
    return ownName == otherName
  }
}

/// Where the Save As panel starts for the file at `url`, whether it is there or gone.
public enum SaveAsFolder {
  /// The file's folder while that is still there, else the project's folder; nil when neither is (the
  /// panel then picks).
  public static func start(for url: URL, projectRoot: URL) -> URL? {
    [url.deletingLastPathComponent(), projectRoot].first { folder in
      var isFolder: ObjCBool = false
      return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) && isFolder.boolValue
    }
  }
}
