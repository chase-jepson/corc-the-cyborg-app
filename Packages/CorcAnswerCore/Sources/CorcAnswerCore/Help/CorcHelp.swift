import Foundation
import HelpCore

/// The Help as Corc reads it (plan §4.5 "Grounding", item 8): every `##` section of every topic, ranked
/// for a question by a small term-overlap score (BM25 over `CorcTerms`, with the topic's title and the
/// section's heading counted twice), plus the topic index (each title and its first line).
public struct CorcHelp: Sendable {
  /// About 6,000 tokens of Help sections at most, at about 4 characters a token.
  public static let sectionBudget = 24_000
  /// A topic's score: its best section, plus this share of its next two (a topic that answers in
  /// several places ranks above one lucky section elsewhere).
  static let otherSectionsShare = 0.6
  static let titleWeight = 2
  static let headingWeight = 2
  static let saturation = 1.2
  static let lengthNormalization = 0.75
  /// A topic's first line in the index, at most.
  static let firstLineLength = 160

  struct Section: Sendable {
    let topicID: String
    let topicTitle: String
    let title: String?
    let text: String
    let terms: [String: Int]
    let length: Int
  }

  /// Every topic id, in the Help's outline order.
  public let topicIDs: [String]
  let topicTitles: [String: String]
  let firstLines: [String: String]
  let sections: [Section]
  private let documentFrequency: [String: Int]
  private let averageLength: Double

  public init(library: HelpLibrary) {
    topicIDs = library.topics.map(\.id)
    topicTitles = Dictionary(uniqueKeysWithValues: library.topics.map { ($0.id, $0.title) })
    firstLines = Dictionary(uniqueKeysWithValues: library.topics.map { ($0.id, Self.firstLine(of: $0.document)) })
    sections = library.topics.flatMap { topic in
      topic.document.sections.map { section in Self.section(section, of: topic) }
    }
    var frequency: [String: Int] = [:]
    for section in sections {
      for term in section.terms.keys { frequency[term, default: 0] += 1 }
    }
    documentFrequency = frequency
    averageLength = sections.isEmpty ? 1 : Double(sections.map(\.length).reduce(0, +)) / Double(sections.count)
  }

  /// The Help shipped in HelpCore.
  public static func bundled() throws -> CorcHelp {
    CorcHelp(library: try HelpLibrary.bundled())
  }

  /// Every topic id.
  public var catalog: Set<String> { Set(topicIDs) }

  /// The topics for `question`, best first; only topics that share a word with it.
  public func rankedTopics(_ question: String) -> [String] {
    let scored = sectionScores(question)
    var byTopic: [String: [Double]] = [:]
    for (index, score) in scored where score > 0 {
      byTopic[sections[index].topicID, default: []].append(score)
    }
    let topics = byTopic.map { topic, scores -> (String, Double) in
      let sorted = scores.sorted(by: >)
      return (topic, sorted[0] + Self.otherSectionsShare * sorted.dropFirst().prefix(2).reduce(0, +))
    }
    // Ties keep the outline's order.
    return topics.sorted { lhs, rhs in
      lhs.1 != rhs.1 ? lhs.1 > rhs.1 : order(lhs.0) < order(rhs.0)
    }.map(\.0)
  }

  /// The local lookup's buttons: the three best topics; none when nothing matches.
  public func lookupTopics(_ question: String) -> [String] {
    Array(rankedTopics(question).prefix(CorcReplyParser.maximumTopics))
  }

  /// The best sections for `question` that fit `budget` characters, best first.
  func groundingSections(_ question: String, budget: Int = CorcHelp.sectionBudget) -> [Section] {
    let ranked = sectionScores(question).filter { $0.1 > 0 }.sorted { lhs, rhs in
      lhs.1 != rhs.1 ? lhs.1 > rhs.1 : lhs.0 < rhs.0
    }
    var picked: [Section] = []
    var used = 0
    for (index, _) in ranked {
      let size = Self.rendered(sections[index]).count
      guard used + size <= budget else { continue }
      picked.append(sections[index])
      used += size
    }
    return picked
  }

  /// One section as the prompt shows it.
  static func rendered(_ section: Section) -> String {
    let heading = section.title.map { " › \($0)" } ?? ""
    return "[\(section.topicID)] \(section.topicTitle)\(heading)\n\(section.text)\n"
  }

  /// The topic index: `id: Title — first line`, in outline order.
  var topicIndex: String {
    topicIDs.map { id in
      let line = firstLines[id].map { $0.isEmpty ? "" : " — \($0)" } ?? ""
      return "- \(id): \(topicTitles[id] ?? id)\(line)"
    }.joined(separator: "\n")
  }

  // MARK: - Scoring

  private func order(_ topicID: String) -> Int { topicIDs.firstIndex(of: topicID) ?? topicIDs.count }

  /// BM25 per section: each question term once, its count in the section saturated, longer sections
  /// discounted.
  private func sectionScores(_ question: String) -> [(Int, Double)] {
    let asked = Set(CorcTerms.terms(question))
    let count = Double(sections.count)
    return sections.indices.map { index in
      let section = sections[index]
      var score = 0.0
      for term in asked {
        guard let frequency = section.terms[term], let seen = documentFrequency[term] else { continue }
        let rarity = log(1 + (count - Double(seen) + 0.5) / (Double(seen) + 0.5))
        let tf = Double(frequency)
        let norm = Self.saturation * (1 - Self.lengthNormalization + Self.lengthNormalization * Double(section.length) / averageLength)
        score += rarity * tf * (Self.saturation + 1) / (tf + norm)
      }
      return (index, score)
    }
  }

  private static func section(_ section: HelpSection, of topic: HelpLibraryTopic) -> Section {
    let body = section.title == nil ? section.blocks : Array(section.blocks.dropFirst())
    let text = body.map(\.plainText).joined(separator: "\n")
    let weighted = repeated(CorcTerms.terms(topic.title), titleWeight)
      + repeated(CorcTerms.terms(section.title ?? ""), headingWeight) + CorcTerms.terms(text)
    var terms: [String: Int] = [:]
    for term in weighted { terms[term, default: 0] += 1 }
    return Section(
      topicID: topic.id, topicTitle: topic.title, title: section.title, text: text, terms: terms,
      length: weighted.count)
  }

  private static func repeated(_ terms: [String], _ times: Int) -> [String] {
    Array((0..<times).map { _ in terms }.joined())
  }

  /// The topic's first paragraph, to its first sentence end, at most `firstLineLength` characters.
  private static func firstLine(of document: HelpDocument) -> String {
    let paragraph = document.blocks.lazy.compactMap { block -> String? in
      if case .paragraph(let text) = block { return text.plainText }
      return nil
    }.first ?? ""
    let sentence = paragraph.range(of: ". ").map { String(paragraph[..<$0.lowerBound]) + "." } ?? paragraph
    return sentence.count > firstLineLength ? String(sentence.prefix(firstLineLength - 1)) + "…" : sentence
  }
}
