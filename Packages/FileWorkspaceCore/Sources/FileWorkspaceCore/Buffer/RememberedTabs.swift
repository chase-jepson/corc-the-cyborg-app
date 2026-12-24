import Foundation

/// A project's tab list as remembered across a relaunch: the open files in tab order, and which one
/// was active. Paths only, never the text. Unsaved edits reach the disk only through Save — there is no
/// hot-exit copy — so a tab that still had unsaved edits at quit (the user chose Don't Save) comes back
/// showing the file as it is on disk.
public struct RememberedTabs: Codable, Sendable, Equatable {
  /// The most tabs one project remembers. Reopening reads each file, so the list stays short.
  public static let maxTabs = 30

  /// The largest file reopened after a relaunch: a remembered log that grew must not slow the first
  /// show of its project. The same limit as a clean tab following its file (`DiskReader`).
  public static let maxReopenedFileBytes = DiskReader.maxFollowedBytes

  /// Why a remembered file was not reopened.
  public enum SkipReason: Error, Equatable {
    /// A folder, a pipe, a device: anything but a plain file (after symlinks).
    case notAPlainFile
    case tooLarge(bytes: Int)
  }

  public let paths: [String]
  public let activePath: String?

  public init(paths: [String], activePath: String?) {
    self.paths = paths
    self.activePath = activePath
  }

  /// `tabs`' list: the first `maxTabs` tabs, and the active one when it is among them.
  public init(_ tabs: EditorTabs) {
    let paths = tabs.urls.prefix(Self.maxTabs).map(\.path)
    let active = tabs.activeURL?.path
    self.init(paths: Array(paths), activePath: active.flatMap { paths.contains($0) ? $0 : nil })
  }

  public var isEmpty: Bool { paths.isEmpty }

  /// The tabs again, each file opened through `open` (`EditorBuffer.open`: its bytes as they are now).
  /// A file that can't be opened — gone, moved, unreadable — is skipped. The remembered active tab is
  /// active again; when it was skipped, or none was remembered, the first tab is.
  public func reopened(with open: (URL) throws -> EditorBuffer) -> EditorTabs {
    var tabs = EditorTabs()
    for path in paths {
      guard let buffer = try? open(URL(fileURLWithPath: path)) else { continue }
      tabs = tabs.opening(buffer)
    }
    if let activePath, let active = tabs.urls.first(where: { $0.path == activePath }) {
      return tabs.activating(active)
    }
    return tabs.urls.first.map(tabs.activating) ?? tabs
  }

  /// Opens `url` for a relaunch: a plain file (symlinks followed) no larger than
  /// `maxReopenedFileBytes`, read as it is now. Anything else is skipped (throws).
  public static func openForReopen(_ url: URL) throws -> EditorBuffer {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else { throw SkipReason.notAPlainFile }
    let bytes = (attributes[.size] as? NSNumber)?.intValue ?? 0
    guard bytes <= maxReopenedFileBytes else { throw SkipReason.tooLarge(bytes: bytes) }
    return try EditorBuffer.open(url: url)
  }

  /// `reopened(with:)` off the main thread, so a project shown at launch never waits on its files.
  public func reopenedInBackground(
    with open: @escaping @Sendable (URL) throws -> EditorBuffer = RememberedTabs.openForReopen
  ) async -> EditorTabs {
    let remembered = self
    return await Task.detached(priority: .userInitiated) { remembered.reopened(with: open) }.value
  }

  /// Every project's list, by project ID, as stored. Data that can't be read is nothing remembered.
  public static func decode(_ data: Data?) -> [String: RememberedTabs] {
    guard let data, let lists = try? JSONDecoder().decode([String: RememberedTabs].self, from: data) else {
      return [:]
    }
    return lists
  }

  public static func encode(_ lists: [String: RememberedTabs]) -> Data? {
    try? JSONEncoder().encode(lists)
  }
}

extension EditorTabs {
  /// These tabs with a reopened tab list added, for a list that arrived after the project was shown:
  /// the reopened tabs first, in their order, then the tabs opened meanwhile. A tab opened meanwhile
  /// keeps its own buffer — unsaved edits included — even when the list has its file too. The tab
  /// active now stays active; with none, the list's active tab is.
  public func addingReopened(_ reopened: EditorTabs) -> EditorTabs {
    var merged = EditorTabs()
    for buffer in reopened.buffers {
      merged = merged.opening(self.buffer(for: buffer.url) ?? buffer)
    }
    for buffer in buffers where reopened.buffer(for: buffer.url) == nil {
      merged = merged.opening(buffer)
    }
    guard let active = activeURL ?? reopened.activeURL else { return merged }
    return merged.activating(active)
  }
}
