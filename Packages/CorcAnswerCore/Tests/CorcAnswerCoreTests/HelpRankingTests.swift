import CommandOSShell
import Foundation
import XCTest

@testable import CorcAnswerCore

/// Item 8 (plan §4.5 "Grounding"): the Help ranking against E0's blind evaluation set
/// (`docs/corc/help-eval.json`, read by path, never edited). The expected topic is in the top 3 for at
/// least 90 % of the covered questions; the "don't know" questions get the local lookup's closest
/// topics, never an answer.
final class HelpRankingTests: XCTestCase {
  private struct Eval: Decodable {
    struct Covered: Decodable {
      let id: String
      let question: String
      let topics: [String]
      let match: String
    }
    struct Uncovered: Decodable {
      let id: String
      let question: String
      let expected: String
    }
    let topic_ids: [String]
    let covered: [Covered]
    let uncovered: [Uncovered]
  }

  private func eval() throws -> Eval {
    let url = CorcFixtures.repositoryRoot.appendingPathComponent("docs/corc/help-eval.json")
    return try JSONDecoder().decode(Eval.self, from: try Data(contentsOf: url))
  }

  /// E0's topic ids are the Help's: the set and the ranking speak of the same catalog.
  func testTheEvalSetNamesTheHelpsTopics() throws {
    XCTAssertEqual(Set(try eval().topic_ids), CorcTestHelp.help.catalog)
  }

  /// ⟲ At least 90 % of E0's covered questions have their topic in the top 3 (`all`: every listed
  /// topic). The misses are printed for the report.
  func testTheTopThreeHitRateIsAtLeastNinetyPercent() throws {
    let set = try eval()
    var misses: [String] = []
    for item in set.covered {
      let top = CorcTestHelp.help.lookupTopics(item.question)
      let passes = item.match == "all" ? item.topics.allSatisfy(top.contains) : item.topics.contains(where: top.contains)
      if !passes { misses.append("\(item.id) \(item.question) → \(top) (wanted \(item.topics))") }
    }
    let hits = set.covered.count - misses.count
    let rate = Double(hits) / Double(set.covered.count)
    print("E0 top-3 hit rate: \(hits)/\(set.covered.count) = \(String(format: "%.1f", rate * 100)) %")
    misses.forEach { print("E0 miss: \($0)") }
    XCTAssertGreaterThanOrEqual(rate, 0.9, misses.joined(separator: "\n"))
  }

  /// ⟲ The "don't know" questions, with no model: the local lookup's closest topics and its plain
  /// words, never an answer.
  func testTheDontKnowQuestionsGetTheClosestTopicsNeverAnAnswer() async throws {
    let engine = CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests)
    let places = CorcPlaces(
      dataFolder: URL(fileURLWithPath: "/private/tmp/corc-k1-unused"), homeFolder: URL(fileURLWithPath: "/private/tmp"),
      openProjectFolders: [], defaultClaudeConfigHome: nil, baseEnvironment: [:])
    for item in try eval().uncovered {
      XCTAssertEqual(item.expected, "don't know")
      let answer = await engine.answer(
        CorcQuestion(item.question)!, accounts: [], counts: CorcFixtures.counts, places: places, control: .init())
      let closest = CorcTestHelp.help.lookupTopics(item.question)
      XCTAssertEqual(answer, .helpPages(.noModel, topicIDs: closest), item.id)
      XCTAssertEqual(
        answer.words, ["No model is signed in. These Help pages match:", CorcAnswerWords.signIn], item.id)
      XCTAssertFalse(closest.isEmpty, "\(item.id): no closest topic")
      XCTAssertLessThanOrEqual(closest.count, 3, item.id)
      print("E0 don't-know \(item.id) \(item.question) → \(closest)")
    }
  }

  /// The grounding fits its budget (about 6,000 tokens), best section first, and the topic index lists
  /// every topic with its first line.
  func testTheGroundingFitsItsBudget() {
    let help = CorcTestHelp.help
    let sections = help.groundingSections("how do i rotate a session when the context is full")
    XCTAssertFalse(sections.isEmpty)
    XCTAssertLessThanOrEqual(sections.map { CorcHelp.rendered($0).count }.reduce(0, +), CorcHelp.sectionBudget)
    XCTAssertEqual(sections.first?.topicID, "context-and-rotation")
    let index = help.topicIndex.split(separator: "\n")
    XCTAssertEqual(index.count, help.topicIDs.count)
    XCTAssertTrue(index.allSatisfy { $0.hasPrefix("- ") && $0.contains(": ") })
    XCTAssertTrue(help.groundingSections("zzqx").isEmpty)
  }

  /// The stem rules: plurals, verb endings and a final `e` meet.
  func testTheStemsMeet() {
    XCTAssertEqual(CorcTerms.stem("messaging"), CorcTerms.stem("messages"))
    XCTAssertEqual(CorcTerms.stem("rotates"), CorcTerms.stem("rotate"))
    XCTAssertEqual(CorcTerms.stem("running"), "run")
    XCTAssertEqual(CorcTerms.stem("installed"), "install")
    XCTAssertEqual(CorcTerms.terms("How do I open THE Café's project?"), ["open", "caf", "project"])
  }
}
