import Foundation
import XCTest

/// The package boundary (plan §3.12, corc3's S5 ruling): the AgentBridgeCore library depends on
/// AgentStateCore only. AgentSignalsCore owns the spool line format, and only the `commandos-agent`
/// executable target may link it; the library takes the line builders through `SpoolLineProjector`.
final class PackageBoundaryTests: XCTestCase {
  private let package = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// ⟲ The library target's dependencies are AgentStateCore alone, and no target but the executable
  /// (and the tests that run it) depends on AgentSignalsCore.
  func testOnlyTheExecutableMayDependOnAgentSignalsCore() throws {
    let manifest = try String(contentsOf: package.appendingPathComponent("Package.swift"), encoding: .utf8)
    let targets = matches(of: #"(?s)\.(?:target|executableTarget|testTarget)\(\s*name: "([^"]+)"(.*?)\)"#, in: manifest)
    XCTAssertEqual(targets.first { $0[0] == "AgentBridgeCore" }.map { quoted($0[1]) }, ["AgentStateCore"])
    let linking = targets.filter { quoted($0[1]).contains("AgentSignalsCore") }.map { $0[0] }
    XCTAssertTrue(Set(linking).isSubset(of: ["commandos-agent", "AgentBridgeCoreTests"]), "\(linking)")
  }

  /// ⟲ No library source and no test helper names AgentSignalsCore outside a `//` comment. Fail closed:
  /// any mention counts — `@preconcurrency`, `@_exported` or `@_implementationOnly` imports, an access
  /// level, `import struct`, a `canImport` check or an inactive `#if` branch alike.
  func testTheLibraryNeverNamesAgentSignalsCore() throws {
    for target in ["AgentBridgeCore", "bridge-probe"] {
      let files = try swiftFiles(in: package.appendingPathComponent("Sources/\(target)"))
      XCTAssertFalse(files.isEmpty, target)
      for file in files {
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        for (number, line) in lines.enumerated() where line.contains("AgentSignalsCore") {
          let isComment = line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
          XCTAssertTrue(isComment, "\(file.lastPathComponent):\(number + 1) names AgentSignalsCore: \(line)")
        }
      }
    }
  }

  private func swiftFiles(in folder: URL) throws -> [URL] {
    guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
    return walk.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
  }

  /// The quoted strings in `text`.
  private func quoted(_ text: String) -> [String] {
    matches(of: #""([^"]+)""#, in: text).map { $0[0] }
  }

  /// Each match's capture groups.
  private func matches(of pattern: String, in text: String) -> [[String]] {
    let regex = try! NSRegularExpression(pattern: pattern)
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
      (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
  }
}
