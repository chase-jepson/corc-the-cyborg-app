import XCTest
@testable import AgentSignalsCore

/// The shared forgery vectors: `Tests/ContractFixtures/prompt-forgery-vectors.json` at the repo root,
/// owned here and read by SessionMessaging too, so both packages apply one rule. A vector one package
/// fails is a drift between them.
final class ForgeryVectorTests: XCTestCase {
  private struct Vectors: Decodable {
    let version: Int
    let reservedLinePrefix: String
    let marked: [Vector]
    let unchanged: [Vector]
  }

  private struct Vector: Decodable {
    let name: String
    let text: String
  }

  /// The repo root is five levels above this file (…/Packages/AgentSignalsCore/Tests/AgentSignalsCoreTests/).
  private static var fileURL: URL {
    (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
      .appendingPathComponent("Tests/ContractFixtures/prompt-forgery-vectors.json")
  }

  private func vectors() throws -> Vectors {
    try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: Self.fileURL))
  }

  /// ⟲ Every marked vector: after cleaning, its last line starts with the reserved prefix.
  func testEveryMarkedVectorIsPrefixed() throws {
    let file = try vectors()
    XCTAssertEqual(file.version, 1)
    XCTAssertEqual(file.reservedLinePrefix, PromptSanitizer.reservedLinePrefix)
    XCTAssertGreaterThanOrEqual(file.marked.count, 40)
    for vector in file.marked {
      let lastLine = try PromptSanitizer.sanitizeBody(vector.text).get().text.split(separator: "\n").last ?? ""
      XCTAssertTrue(lastLine.hasPrefix(file.reservedLinePrefix), vector.name)
    }
  }

  /// ⟲ Every unchanged vector: cleaning returns it as it is (an ordinary line, an already-quoted one).
  func testEveryUnchangedVectorStaysAsItIs() throws {
    let file = try vectors()
    XCTAssertGreaterThanOrEqual(file.unchanged.count, 8)
    for vector in file.unchanged {
      XCTAssertEqual(try PromptSanitizer.sanitizeBody(vector.text).get().text, vector.text, vector.name)
    }
  }
}
