import Foundation
import XCTest

/// Step 6 K1 item 4, at source level where the compiler cannot help inside the module: Corc's Codex
/// seam builds Corc's command only. It names no audit command, adapter or audit tool list, its command
/// is made only in its own file, and the gate's pass is asked for only by the audit adapter's gate and
/// by the seam. A comment that names a needle turns a test red: a false alarm, never a silent pass.
final class CorcCodexSeamSourceScanTests: XCTestCase {
  private static let runnerFolder = "Packages/PlaybookCore/Sources/PlaybookRunner"
  private static let seamFile = "Adapters/Codex/CorcCodexFence.swift"

  /// ⟲ The seam file reaches nothing an audit runs on: no `AuditCommand` value, no adapter, no gate
  /// other than the pass, no audit tool list or its bundle, no audit attestation, no ungated door.
  func testTheSeamNamesNoAuditPath() throws {
    let text = try source(Self.seamFile)
    let needles = [
      #"\bAuditCommand\s*\("#, #"\bAuditCommand\b(?!Builder|Error)"#, #"\bCodexAuditAdapter\b"#,
      #"\bAuditProviderAdapter\b"#, #"\badapter\s*\(\s*for\b"#, #"\bCodexToolList\s*\.\s*pinned\b"#,
      #"\bCodexToolList\s*\.\s*defaultSearchFolders\b"#, #"\bcatalogFile\s*\("#, #"\bCodexToolLists\b"#,
      #"\bresourceBundleName\b"#, #"\.\s*codexEvents\b"#, #"\bAuditAttestation\b"#, #"@_spi\s*\((?!\s*CorcAnswer\s*\))"#,
      #"\bCodexAuditCommand\s*\.\s*arguments\s*\("#, #"\bisCodexAllowed\b"#,
    ]
    for needle in needles {
      XCTAssertNil(text.range(of: needle, options: .regularExpression), "the seam names \(needle)")
    }
  }

  /// ⟲ The seam's argv and launch come from the audit's shared builders, with its pass from the gate.
  func testTheSeamUsesTheSharedPaths() throws {
    let text = try source(Self.seamFile)
    for needle in [
      #"\bCodexAuditCommand\s*\.\s*fencedArguments\s*\("#, #"\bCodexAuditCommand\s*\.\s*fencedLaunch\s*\("#,
      #"\bCodexToolList\s*\.\s*checkedCatalog\s*\("#, #"\bAuditCommandBuilder\s*\.\s*codexGatePass\s*\(\s*\)"#,
      #"\bCodexSkillLinks\s*\.\s*problem\b"#, #"\bCodexToolList\s*\.\s*isAuditPin\s*\("#,
    ] {
      XCTAssertNotNil(text.range(of: needle, options: .regularExpression), "the seam does not use \(needle)")
    }
  }

  /// ⟲ Corc's command is made only in the seam file, and the gate's pass only by the audit gate's own
  /// adapter and the seam.
  func testOnlyTheSeamMakesCorcsCommandAndOnlyTwoAskTheGate() throws {
    var makers: [String] = []
    var askers: [String] = []
    for (path, text) in try runnerSources() {
      if text.range(of: #"\bCorcCodexCommand\s*(\(|\.\s*init\b)"#, options: .regularExpression) != nil {
        makers.append(path)
      }
      if text.range(of: #"\bcodexGatePass\s*\("#, options: .regularExpression) != nil { askers.append(path) }
    }
    XCTAssertEqual(makers, [Self.seamFile])
    XCTAssertEqual(askers.sorted(), ["Adapters/Codex/CorcCodexFence.swift", "Command/AuditCommand.swift"])
  }

  /// ⟲ The Corc types are extended only in their own file.
  func testTheCorcTypesAreExtendedOnlyInTheSeamFile() throws {
    for (path, text) in try runnerSources() where path != Self.seamFile {
      for type in ["CorcCodexFence", "CorcCodexCommand", "CorcCodexParts"] {
        let pattern = #"\b(extension|typealias)\s+(\w+\s*=\s*)?(\w+\s*\.\s*)?"# + type + #"\b"#
        XCTAssertNil(text.range(of: pattern, options: .regularExpression), "\(path) extends or aliases \(type)")
      }
    }
  }

  // MARK: - Helpers

  private func source(_ relative: String) throws -> String {
    let url = PB0Evidence.repositoryRoot.appendingPathComponent(Self.runnerFolder).appendingPathComponent(relative)
    return try String(contentsOf: url, encoding: .utf8)
  }

  private func runnerSources() throws -> [(String, String)] {
    let folder = PB0Evidence.repositoryRoot.appendingPathComponent(Self.runnerFolder)
    let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
    var sources: [(String, String)] = []
    for case let file as URL in files where file.pathExtension == "swift" {
      sources.append((String(file.path.dropFirst(folder.path.count + 1)), try String(contentsOf: file, encoding: .utf8)))
    }
    XCTAssertGreaterThan(sources.count, 30, "the scan found too few sources — the path is wrong")
    return sources.sorted { $0.0 < $1.0 }
  }
}
