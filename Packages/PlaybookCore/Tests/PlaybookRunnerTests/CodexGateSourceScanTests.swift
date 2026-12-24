import Foundation
import XCTest

/// Review LOW-4 and R1 (PP8): the Codex gate, checked at source level where the compiler cannot help
/// inside the module. A comment that names a needle elsewhere turns a test red: a false alarm, never
/// a silent pass. The needles are patterns, not plain text: a call split over lines or spaced
/// (`CodexAuditCommand\n  .make(`), or an unapplied reference (`let f = CodexAuditCommand.make`), is
/// found too (review-followups LOW-1).
final class CodexGateSourceScanTests: XCTestCase {
  private static let runnerFolder = "Packages/PlaybookCore/Sources/PlaybookRunner"

  /// ⟲ A Codex adapter is made only by the gate, the gate pass only there, and the Codex argv is
  /// built and version-checked only by the adapter (`make` is also the `@_spi` door for PP9's
  /// harness). A CLI's `--version` runs only from a run's step 3, behind the adapter.
  func testOnlyTheGateReachesTheCodexCommand() throws {
    let allowed = [
      #"\bCodexAuditAdapter\s*(\(|\.\s*init\b)"#: ["Command/AuditCommand.swift"],
      #"\bAuditGatePass\s*(\(|\.\s*init\b)"#: ["Command/AuditCommand.swift"],
      #"\bCodexAuditCommand\s*\.\s*make\b"#: ["Adapters/Codex/CodexAuditAdapter.swift"],
      #"\bCodexAuditCommand\s*\.\s*checkPinned\b"#: ["Adapters/Codex/CodexAuditAdapter.swift"],
      #"\bAuditCLIVersionReader\s*\.\s*read\b"#: ["Run/LivePlaybookRunSteps.swift"],
    ]
    var found: [String: [String]] = [:]
    for source in try runnerSources() {
      for needle in allowed.keys where source.text.range(of: needle, options: .regularExpression) != nil {
        found[needle, default: []].append(source.path)
      }
    }
    for (needle, files) in allowed {
      XCTAssertEqual(found[needle]?.sorted(), files, needle)
    }
  }

  /// ⟲ Review R1: Codex's attestation (its event watch and its process rules) is made only where the
  /// Codex command is built. A pattern that reads one (`case .codexEvents(let …)`) is fine anywhere.
  func testOnlyTheCodexCommandMakesCodexsAttestation() throws {
    let makers = try runnerSources().filter { Self.makesCodexAttestation($0.text) }.map(\.path)
    XCTAssertEqual(makers, ["Adapters/Codex/CodexAuditCommand.swift"])
  }

  /// ⟲ Review-followups LOW-1: `.codexEvents` with a line break or spaces after its dot is still found;
  /// right after `case` on the dot's line, it is a pattern.
  func testTheAttestationScanReadsAcrossLines() {
    XCTAssertTrue(Self.makesCodexAttestation("let a = AuditAttestation.\n  codexEvents(expectation)"))
    XCTAssertTrue(Self.makesCodexAttestation("let a = AuditAttestation . codexEvents(expectation)"))
    XCTAssertFalse(Self.makesCodexAttestation("switch a {\ncase .codexEvents(let e): e\n}"))
    XCTAssertFalse(Self.makesCodexAttestation("if case let . codexEvents(e) = a {}"))
  }

  /// ⟲ Review R1: a type behind the gate is extended only in its own file. An extension elsewhere
  /// can call `make(` unqualified, out of the needles' sight (proved: it compiled, and the scan
  /// passed).
  func testTheGatedTypesAreExtendedOnlyInTheirOwnFiles() throws {
    for source in try runnerSources() {
      for (type, owner) in Self.gatedTypeOwners where source.path != owner {
        let pattern = #"\bextension\s+(\w+\s*\.\s*)?"# + type + #"\b"#
        XCTAssertNil(source.text.range(of: pattern, options: .regularExpression), "\(source.path) extends \(type)")
      }
    }
  }

  /// ⟲ Review-followups LOW-1: a type behind the gate gets no other name outside its own file. Under a
  /// `typealias`, `Alias.make(` would be out of the needles' sight.
  func testTheGatedTypesAreAliasedOnlyInTheirOwnFiles() throws {
    for source in try runnerSources() {
      for (type, owner) in Self.gatedTypeOwners where source.path != owner {
        let pattern = #"\btypealias\s+\w+\s*=\s*(\w+\s*\.\s*)?"# + type + #"\b"#
        XCTAssertNil(source.text.range(of: pattern, options: .regularExpression), "\(source.path) aliases \(type)")
      }
    }
  }

  /// The types behind the gate, each with the one file that declares it.
  private static let gatedTypeOwners = [
    "CodexAuditCommand": "Adapters/Codex/CodexAuditCommand.swift",
    "CodexAuditAdapter": "Adapters/Codex/CodexAuditAdapter.swift",
    "AuditGatePass": "Command/AuditCommand.swift",
    "AuditCLIVersionReader": "Command/AuditCLIVersionReader.swift",
  ]

  /// ⟲ Review R1: only tests import the `AuditProbe` SPI (`CodexAuditCommand.make`, past the gate).
  /// In the app and in every package's sources, it appears only where it is declared.
  func testOnlyTestsImportTheAuditProbeSPI() throws {
    let root = PB0Evidence.repositoryRoot
    let packages = try FileManager.default.contentsOfDirectory(
      at: root.appendingPathComponent("Packages"), includingPropertiesForKeys: nil)
    let folders = [root.appendingPathComponent("App")] + packages.map { $0.appendingPathComponent("Sources") }
    var scanned = 0
    var found: [String] = []
    for folder in folders where FileManager.default.fileExists(atPath: folder.path) {
      for source in try swiftSources(in: folder) {
        scanned += 1
        if source.text.range(of: #"@_spi\s*\(\s*AuditProbe\s*\)"#, options: .regularExpression) != nil {
          found.append(String(folder.path.dropFirst(root.path.count + 1)) + "/" + source.path)
        }
      }
    }
    XCTAssertGreaterThan(scanned, 200, "the scan found too few sources — a path is wrong")
    XCTAssertEqual(found, [Self.runnerFolder + "/Adapters/Codex/CodexAuditCommand.swift"])
  }

  // MARK: - Helpers

  /// Whether `text` names `.codexEvents` (spaces or a line break after the dot too) anywhere but right
  /// after `case` (or `case let`/`var`) on the dot's line, where it is a pattern: a call, a reference,
  /// or a pattern split over two lines, which reads as a make.
  static func makesCodexAttestation(_ text: String) -> Bool {
    var rest = text[...]
    while let found = rest.range(of: #"\.\s*codexEvents\b"#, options: .regularExpression) {
      let lineStart = text[..<found.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
      let before = text[lineStart..<found.lowerBound]
      if before.range(of: #"\bcase\s+((let|var)\s+)?$"#, options: .regularExpression) == nil { return true }
      rest = text[found.upperBound...]
    }
    return false
  }

  /// The `PlaybookRunner` sources, with paths relative to its folder.
  private func runnerSources() throws -> [(path: String, text: String)] {
    let sources = try swiftSources(in: PB0Evidence.repositoryRoot.appendingPathComponent(Self.runnerFolder))
    XCTAssertGreaterThan(sources.count, 30, "the scan found too few sources — the path is wrong")
    return sources
  }

  /// Every `.swift` file under `folder` but in a build folder, sorted by path relative to `folder`.
  private func swiftSources(in folder: URL) throws -> [(path: String, text: String)] {
    let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
    var sources: [(path: String, text: String)] = []
    for case let file as URL in files where file.pathExtension == "swift" && !file.path.contains("/.build/") {
      let relative = String(file.path.dropFirst(folder.path.count + 1))
      sources.append((relative, try String(contentsOf: file, encoding: .utf8)))
    }
    return sources.sorted { $0.path < $1.path }
  }
}
