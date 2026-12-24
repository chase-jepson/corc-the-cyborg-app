import Foundation

/// A section that matched a search, with a snippet around the first match.
public struct HelpSectionMatch: Equatable, Sendable, Identifiable {
  /// The section's anchor (`HelpSection.id`).
  public let sectionID: String
  /// The `##` heading; nil for the part above the first heading.
  public let sectionTitle: String?
  /// A short excerpt with the matched words in bold.
  public let snippet: AttributedString

  public var id: String { sectionID }
}

/// A topic that matched every word of a search.
public struct HelpSearchHit: Equatable, Sendable, Identifiable {
  public let topicID: String
  public let topicTitle: String
  public let score: Int
  /// The matching sections in reading order; the top of the topic when only the title matched.
  public let sections: [HelpSectionMatch]

  public var id: String { topicID }
}

/// Searches Help topics by title and body. Matching ignores case and diacritics; a topic must
/// contain every word of the query; title matches rank first.
public struct HelpSearchIndex: Sendable {
  private struct Section: Sendable {
    let id: String
    let title: String?
    let text: String
  }

  private struct Topic: Sendable {
    let id: String
    let title: String
    let sections: [Section]
  }

  private static let titleWeight = 100
  private static let headingWeight = 10
  private static let bodyWeightCap = 5
  private static let snippetLead = 50
  private static let snippetLength = 150
  private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

  private let topics: [Topic]

  public init(topics: [(id: String, document: HelpDocument)]) {
    self.topics = topics.map { id, document in
      Topic(
        id: id, title: document.title,
        sections: document.sections.map { section in
          // A titled section starts with its own heading; the title is matched on its own.
          let body = section.title == nil ? section.blocks : Array(section.blocks.dropFirst())
          return Section(
            id: section.id, title: section.title,
            text: Self.collapse(body.map(\.plainText).joined(separator: " ")))
        })
    }
  }

  /// Topics containing every word of `query`, best first; ties keep the topics' order.
  public func search(_ query: String) -> [HelpSearchHit] {
    let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
    guard !terms.isEmpty else { return [] }
    return topics.enumerated()
      .compactMap { offset, topic in hit(topic, terms: terms).map { (offset, $0) } }
      .sorted { ($1.1.score, $0.0) < ($0.1.score, $1.0) }
      .map(\.1)
  }

  private func hit(_ topic: Topic, terms: [String]) -> HelpSearchHit? {
    var score = 0
    for term in terms {
      if Self.contains(topic.title, term) {
        score += Self.titleWeight
      } else if topic.sections.contains(where: { $0.title.map { Self.contains($0, term) } ?? false }) {
        score += Self.headingWeight
      } else {
        let count = topic.sections.reduce(0) { $0 + Self.occurrences(of: term, in: $1.text) }
        guard count > 0 else { return nil }
        score += min(count, Self.bodyWeightCap)
      }
    }
    var sections = topic.sections.compactMap { match(in: $0, terms: terms) }
    if sections.isEmpty, let top = topic.sections.first {
      sections = [HelpSectionMatch(sectionID: top.id, sectionTitle: top.title, snippet: Self.snippet(top.text, terms))]
    }
    return HelpSearchHit(topicID: topic.id, topicTitle: topic.title, score: score, sections: sections)
  }

  private func match(in section: Section, terms: [String]) -> HelpSectionMatch? {
    let inTitle = terms.contains { term in section.title.map { Self.contains($0, term) } ?? false }
    let inBody = terms.contains { Self.contains(section.text, $0) }
    guard inTitle || inBody else { return nil }
    return HelpSectionMatch(
      sectionID: section.id, sectionTitle: section.title, snippet: Self.snippet(section.text, terms))
  }

  // MARK: Text helpers

  private static func contains(_ text: String, _ term: String) -> Bool {
    text.range(of: term, options: options) != nil
  }

  private static func occurrences(of term: String, in text: String) -> Int {
    var count = 0
    var searchRange = text.startIndex..<text.endIndex
    while let found = text.range(of: term, options: options, range: searchRange) {
      count += 1
      searchRange = found.upperBound..<text.endIndex
    }
    return count
  }

  private static func collapse(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  /// About 150 characters around the first match, cut at spaces, with every term in bold.
  private static func snippet(_ text: String, _ terms: [String]) -> AttributedString {
    let first = terms.compactMap { text.range(of: $0, options: options) }.min { $0.lowerBound < $1.lowerBound }
    var start = text.startIndex
    if let first, text.distance(from: text.startIndex, to: first.lowerBound) > snippetLead {
      start = text.index(first.lowerBound, offsetBy: -snippetLead)
      start = text[start...].firstIndex(of: " ").map { text.index(after: $0) } ?? start
    }
    var end = text.index(start, offsetBy: snippetLength, limitedBy: text.endIndex) ?? text.endIndex
    if end < text.endIndex { end = text[..<end].lastIndex(of: " ") ?? end }
    let excerpt = String(text[start..<end])
    var snippet = AttributedString(
      (start > text.startIndex ? "…" : "") + excerpt + (end < text.endIndex ? "…" : ""))
    for term in terms {
      var searchRange = snippet.startIndex..<snippet.endIndex
      while let found = snippet[searchRange].range(of: term, options: options) {
        snippet[found].inlinePresentationIntent = .stronglyEmphasized
        searchRange = found.upperBound..<snippet.endIndex
      }
    }
    return snippet
  }
}
