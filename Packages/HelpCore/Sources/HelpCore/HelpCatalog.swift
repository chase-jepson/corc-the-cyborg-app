import Foundation

/// One Help topic: a Markdown file in the bundled `Topics/` folder.
public struct HelpTopic: Identifiable, Equatable, Sendable {
  /// The file name without `.md`, e.g. `getting-started`.
  public let id: String
  /// The text of the first `# ` heading.
  public let title: String
  /// The whole file, heading included.
  public let markdown: String

  /// A topic from its file name (without `.md`) and text. The title is the first line after `# `,
  /// read past a byte-order mark and whatever line ending the file uses; empty when the first line
  /// is not a title.
  public init(id: String, markdown: String) {
    self.id = id
    self.markdown = markdown
    let heading = markdown.droppingByteOrderMark.prefix { !$0.isNewline }
    title = heading.hasPrefix("# ") ? heading.dropFirst(2).trimmingCharacters(in: .whitespaces) : ""
  }
}

public enum HelpCatalogError: Error, Equatable, CustomStringConvertible {
  /// No `HelpCore_HelpCore.bundle` next to the app or the code that links HelpCore.
  case resourceBundleMissing
  case topicsFolderMissing
  case unreadable(String)
  case missingTitle(String)

  public var description: String {
    switch self {
    case .resourceBundleMissing: "The Help topics bundle (\(HelpCatalog.resourceBundleName)) is missing from the app."
    case .topicsFolderMissing: "The Help topics bundle has no Topics folder."
    case .unreadable(let topic): "\(topic).md could not be read as UTF-8."
    case .missingTitle(let topic): "\(topic).md does not start with a # title."
    }
  }
}

/// The Help topics that ship in HelpCore's resource bundle, sorted by id.
public enum HelpCatalog {
  /// SwiftPM's name for HelpCore's resource bundle.
  public static let resourceBundleName = "HelpCore_HelpCore.bundle"

  /// Where the resource bundle can be: the app's Resources folder (the Xcode-built app), and beside
  /// the binary that links HelpCore (`swift test` puts it next to the test bundle). SwiftPM's own
  /// `Bundle.module` would crash when the bundle is missing; this lookup makes that a thrown error
  /// the Help window can show.
  public static var defaultSearchFolders: [URL] {
    let code = Bundle(for: BundleToken.self)
    return [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL, code.bundleURL.deletingLastPathComponent()]
      .compactMap { $0 }
  }

  public static func bundledTopics(searching folders: [URL] = defaultSearchFolders) throws -> [HelpTopic] {
    let bundles = folders.lazy.map { $0.appendingPathComponent(resourceBundleName) }
    guard let bundle = bundles.first(where: { FileManager.default.fileExists(atPath: $0.path) }).flatMap(Bundle.init(url:))
    else {
      throw HelpCatalogError.resourceBundleMissing
    }
    guard let folder = bundle.url(forResource: "Topics", withExtension: nil) else {
      throw HelpCatalogError.topicsFolderMissing
    }
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    return try files
      .filter { $0.pathExtension == "md" }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
      .map(topic(at:))
  }

  static func topic(at url: URL) throws -> HelpTopic {
    let id = url.deletingPathExtension().lastPathComponent
    guard let markdown = try? String(contentsOf: url, encoding: .utf8) else {
      throw HelpCatalogError.unreadable(id)
    }
    let topic = HelpTopic(id: id, markdown: markdown)
    guard !topic.title.isEmpty else { throw HelpCatalogError.missingTitle(id) }
    return topic
  }
}

/// Finds the binary HelpCore is linked into.
private final class BundleToken {}

extension String {
  /// The text without a leading U+FEFF byte-order mark.
  var droppingByteOrderMark: String {
    unicodeScalars.first == "\u{FEFF}" ? String(unicodeScalars.dropFirst()) : self
  }
}
