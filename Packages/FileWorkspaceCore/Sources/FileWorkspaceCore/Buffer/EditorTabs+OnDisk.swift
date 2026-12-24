import Foundation

extension EditorTabs {
  /// The open tabs whose file is not on disk now: deleted, renamed or moved by another app or an agent,
  /// or its folder gone — often while its project was not shown. Such a tab keeps its text, unsaved
  /// edits included. Its save asks first (`SaveQuestion.missing`), so nothing is written to a path the
  /// file left, or anywhere else, until the user chooses Save Here Again or Save As.
  public func urlsNotOnDisk(
    fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
  ) -> Set<URL> {
    Set(urls.filter { !fileExists($0) })
  }
}

/// What the editor says about a tab whose file is not on disk.
public enum NotOnDiskText {
  /// The tab's VoiceOver value and the end of its tooltip.
  public static let tabState = "Not on disk"

  /// Above the editor while the active tab's file is not on disk.
  public static func notice(for url: URL) -> String {
    "“\(url.lastPathComponent)” is no longer on disk. Its text is still here. Save (⌘S) puts it back "
      + "where it was, or saves it somewhere else."
  }
}
