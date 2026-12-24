import Foundation

/// A titled group of topics in the Help sidebar, by topic id.
public struct HelpTopicGroup: Equatable, Sendable {
  public let title: String
  public let topicIDs: [String]

  public init(title: String, topicIDs: [String]) {
    self.title = title
    self.topicIDs = topicIDs
  }
}

/// The Help sidebar's order. Every bundled topic file appears here exactly once (a test checks).
public enum HelpOutline {
  public static let groups: [HelpTopicGroup] = [
    HelpTopicGroup(
      title: "Basics", topicIDs: ["getting-started", "corc", "projects", "sessions", "terminal-tips"]),
    HelpTopicGroup(
      title: "Agents",
      topicIDs: [
        "agents-and-accounts", "own-copies-and-worktrees", "context-and-rotation", "agent-messages",
        "usage-and-launch-advice", "usage-limits", "notifications", "playbooks",
      ]),
    HelpTopicGroup(title: "Files and Git", topicIDs: ["files-and-editor", "git"]),
    HelpTopicGroup(
      title: "Reference",
      topicIDs: [HelpLibrary.keyboardShortcutsTopicID, "settings", "data-locations", "troubleshooting"]),
  ]

  /// Each topic's SF Symbol in the Help sidebar: plain symbols, one per topic (a test checks).
  public static let symbols: [String: String] = [
    "getting-started": "flag",
    "corc": "bubble.left",
    "projects": "folder",
    "sessions": "rectangle.split.2x2",
    "terminal-tips": "terminal",
    "agents-and-accounts": "person.2",
    "own-copies-and-worktrees": "square.on.square",
    "context-and-rotation": "arrow.triangle.2.circlepath",
    "agent-messages": "envelope",
    "usage-and-launch-advice": "gauge.with.dots.needle.33percent",
    "usage-limits": "hourglass",
    "notifications": "bell",
    "playbooks": "checklist",
    "files-and-editor": "doc.text",
    "git": "arrow.triangle.branch",
    HelpLibrary.keyboardShortcutsTopicID: "keyboard",
    "settings": "gearshape",
    "data-locations": "externaldrive",
    "troubleshooting": "wrench.and.screwdriver",
  ]

  /// A topic's sidebar symbol; a page for a topic without one.
  public static func symbol(for topicID: String) -> String {
    symbols[topicID] ?? "doc.text"
  }
}

/// A parsed topic, ready for the Help window.
public struct HelpLibraryTopic: Identifiable, Equatable, Sendable {
  public let id: String
  public let document: HelpDocument

  public var title: String { document.title }
}

/// A sidebar group with its parsed topics.
public struct HelpLibraryGroup: Identifiable, Equatable, Sendable {
  public let title: String
  public let topics: [HelpLibraryTopic]

  public var id: String { title }
}

public enum HelpLibraryError: Error, Equatable, CustomStringConvertible {
  case parse(topic: String, HelpParseError)
  case notInOutline(String)
  case missingTopic(String)
  case brokenLink(topic: String, link: String)
  /// Two `##` headings with one anchor: search results and scrolling could not tell them apart.
  case duplicateSection(topic: String, section: String)

  public var description: String {
    switch self {
    case .parse(let topic, let error): "\(topic).md \(error)"
    case .notInOutline(let topic): "\(topic).md is not in HelpOutline"
    case .missingTopic(let topic): "HelpOutline lists \(topic) but there is no \(topic).md"
    case .brokenLink(let topic, let link): "\(topic).md links to \(link), which is not a topic or https URL"
    case .duplicateSection(let topic, let section): "\(topic).md has two sections named \(section)"
    }
  }
}

/// Every Help topic, parsed and checked: the outline covers each file once, every link names a
/// topic file (`git.md`) or an https URL, the Keyboard Shortcuts topic ends with the catalog's
/// tables, and a search index covers it all.
public struct HelpLibrary: Sendable {
  public static let keyboardShortcutsTopicID = "keyboard-shortcuts"

  public let groups: [HelpLibraryGroup]
  public let search: HelpSearchIndex

  /// The topics shipped in HelpCore's bundle, in `HelpOutline` order.
  public static func bundled() throws -> HelpLibrary {
    try HelpLibrary(topics: HelpCatalog.bundledTopics(), outline: HelpOutline.groups)
  }

  public init(topics: [HelpTopic], outline: [HelpTopicGroup]) throws {
    let listed = outline.flatMap(\.topicIDs)
    if let extra = topics.first(where: { !listed.contains($0.id) }) {
      throw HelpLibraryError.notInOutline(extra.id)
    }
    let byID = try Dictionary(uniqueKeysWithValues: topics.map { ($0.id, try Self.parse($0)) })
    if let missing = listed.first(where: { byID[$0] == nil }) {
      throw HelpLibraryError.missingTopic(missing)
    }
    for topic in topics {
      var anchors = Set<String>()
      for section in byID[topic.id]?.sections ?? [] where !anchors.insert(section.id).inserted {
        throw HelpLibraryError.duplicateSection(topic: topic.id, section: section.id)
      }
      let links = byID[topic.id]?.blocks.flatMap(\.inlines).flatMap(\.links) ?? []
      if let link = links.first(where: { !Self.isAllowed(link: $0, topicIDs: byID.keys) }) {
        throw HelpLibraryError.brokenLink(topic: topic.id, link: link)
      }
    }
    groups = outline.map { group in
      HelpLibraryGroup(
        title: group.title,
        topics: group.topicIDs.compactMap { id in byID[id].map { HelpLibraryTopic(id: id, document: $0) } })
    }
    search = HelpSearchIndex(
      topics: groups.flatMap(\.topics).map { (id: $0.id, document: $0.document) })
  }

  /// Every topic in outline order.
  public var topics: [HelpLibraryTopic] { groups.flatMap(\.topics) }

  public func topic(_ id: String) -> HelpLibraryTopic? {
    topics.first { $0.id == id }
  }

  /// The topic a relative link opens: `git.md` → `git`. Nil for URLs, anchors and paths.
  public static func topicID(forLink link: String) -> String? {
    guard link.hasSuffix(".md"), !link.contains("/"), !link.contains("#"), !link.contains(":") else {
      return nil
    }
    let id = String(link.dropLast(3))
    return id.isEmpty ? nil : id
  }

  private static func isAllowed(link: String, topicIDs: Dictionary<String, HelpDocument>.Keys) -> Bool {
    if link.hasPrefix("https://") { return true }
    guard let id = topicID(forLink: link) else { return false }
    return topicIDs.contains(id)
  }

  private static func parse(_ topic: HelpTopic) throws -> HelpDocument {
    let document: HelpDocument
    do {
      document = try HelpMarkdownParser.parse(topic.markdown)
    } catch let error as HelpParseError {
      throw HelpLibraryError.parse(topic: topic.id, error)
    }
    guard topic.id == keyboardShortcutsTopicID else { return document }
    return HelpDocument(title: document.title, blocks: document.blocks + ShortcutCatalog.helpBlocks())
  }
}
