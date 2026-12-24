import Foundation
import XCTest

@testable import AgentStateCore

/// S0 #6: `AgentProcessDirectory` and `AgentProcessIdentity` live in AgentStateCore, so the bridge
/// (AgentBridgeCore, S5) asks and the App (I1c) answers with neither depending on the other, and
/// OrchestrationCore stays free of them.
final class AgentProcessDirectoryTests: XCTestCase {
  /// ⟲ A process is its pid plus its start time: a reused pid with a new start time is another process,
  /// so the bridge never credits a stranger with an agent's pane.
  func testAProcessIsItsPidPlusItsStartTime() throws {
    let process = AgentProcessIdentity(pid: 4242, startMicroseconds: 1_000)
    XCTAssertEqual(process, AgentProcessIdentity(pid: 4242, startMicroseconds: 1_000))
    XCTAssertNotEqual(process, AgentProcessIdentity(pid: 4242, startMicroseconds: 1_001))
    XCTAssertNotEqual(process, AgentProcessIdentity(pid: 4243, startMicroseconds: 1_000))
    XCTAssertEqual(Set([process, AgentProcessIdentity(pid: 4242, startMicroseconds: 2_000)]).count, 2)

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data = try encoder.encode(process)
    XCTAssertEqual(text(data), #"{"pid":4242,"startMicroseconds":1000}"#)
    XCTAssertEqual(try JSONDecoder().decode(AgentProcessIdentity.self, from: data), process)
  }

  /// ⟲ The boundary that lets both sides share the protocol, checked so that it fails closed: any form
  /// it does not know is a failure, not a pass.
  ///
  /// - The manifest has exactly one `.package(` and it is `.package(path: "../SessionAllocation")`.
  /// - Every code line of the library that holds the word `import` is exactly `import Foundation`,
  ///   `Darwin`, `CryptoKit` or `SessionAllocation` — no attribute, access level, indent (an import
  ///   inside `#if`) or other spacing.
  /// - Across `Packages/*/Sources` and `App/Sources`, one line declares the name — as a protocol,
  ///   typealias, struct, class, enum or actor, with any modifiers — and it is AgentStateCore's.
  /// - No OrchestrationCore source names it at all (the App conforms; OrchestrationCore stays free).
  func testThePackageBoundaryKeepsTheDirectoryShared() throws {
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let packages = package.deletingLastPathComponent()
    let repository = packages.deletingLastPathComponent()

    let manifest = try String(contentsOf: package.appendingPathComponent("Package.swift"), encoding: .utf8)
    XCTAssertEqual(count(of: #"\.package\("#, in: manifest), 1, "one package dependency")
    XCTAssertTrue(manifest.contains(#".package(path: "../SessionAllocation")"#))

    let allowedImports: Set<String> = [
      "import Foundation", "import Darwin", "import CryptoKit", "import SessionAllocation",
    ]
    for file in try swiftFiles(in: package.appendingPathComponent("Sources/AgentStateCore")) {
      for line in try codeLines(of: file) where count(of: #"\bimport\b"#, in: line) > 0 {
        XCTAssertTrue(allowedImports.contains(line), "\(file.lastPathComponent): \(line)")
      }
    }

    let declaration = #"\b(protocol|typealias|struct|class|enum|actor)\s+AgentProcessDirectory\b"#
    let sourceFolders = try FileManager.default.contentsOfDirectory(atPath: packages.path).sorted().map {
      packages.appendingPathComponent($0).appendingPathComponent("Sources")
    } + [repository.appendingPathComponent("App/Sources")]
    XCTAssertTrue(FileManager.default.fileExists(atPath: sourceFolders.last!.path), "App/Sources was not found")
    var declarations: [String] = []
    for file in try sourceFolders.flatMap(swiftFiles(in:)) {
      let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines)
      let relative = String(file.path.dropFirst(repository.path.count))
      declarations += lines.filter { count(of: declaration, in: $0) > 0 }.map { _ in relative }
    }
    XCTAssertEqual(declarations, ["/Packages/AgentStateCore/Sources/AgentStateCore/Identity/AgentProcess.swift"])

    let orchestration = try swiftFiles(in: packages.appendingPathComponent("OrchestrationCore/Sources"))
    XCTAssertFalse(orchestration.isEmpty, "OrchestrationCore sources were not found")
    for file in orchestration {
      XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("AgentProcessDirectory"), file.path)
    }
  }

  /// The lines of `file` that are not `//` comments, as written (indentation and spacing kept).
  private func codeLines(of file: URL) throws -> [String] {
    try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines).filter { line in
      !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
    }
  }

  private func count(of pattern: String, in text: String) -> Int {
    let regex = try! NSRegularExpression(pattern: pattern)
    return regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
  }

  private func swiftFiles(in folder: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: folder.path),
      let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
    else { return [] }
    return walk.allObjects.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
  }
}
