import Foundation
import XCTest

/// Source-level guards for CorcAnswerCore (items 4 and 5), where the compiler cannot help: it never
/// names the audit's lists, commands or adapters, nor an ungated door; the only call into the seam is
/// the live access; it imports no App framework.
final class CorcSourceScanTests: XCTestCase {
  private static let sourcesFolder = "Packages/CorcAnswerCore/Sources/CorcAnswerCore"

  /// ⟲ Corc never reads an audit list, builds an audit command or reaches past the gate.
  func testCorcNamesNoAuditPath() throws {
    let needles = [
      #"\bCodexToolList\b"#, #"\bCodexToolLists\b"#, #"\bCodexAuditCommand\b"#, #"\bCodexAuditAdapter\b"#,
      #"\bAuditCommandBuilder\b"#, #"\bAuditCommand\b"#, #"\bAuditProviderAdapter\b"#, #"@_spi\s*\((?!\s*CorcAnswer\s*\))"#,
      #"@testable"#, #"\bPlaybookTunables\b"#, #"\bcodexGatePass\b"#, #"PlaybookCore_PlaybookRunner"#,
    ]
    for (path, text) in try sources() {
      for needle in needles {
        XCTAssertNil(text.range(of: needle, options: .regularExpression), "\(path) names \(needle)")
      }
    }
  }

  /// The seam's `make` and `run` are called only by the live access.
  func testOnlyTheLiveAccessCallsTheSeam() throws {
    var callers: [String] = []
    for (path, text) in try sources()
    where text.range(of: #"\bCorcCodexFence\s*\.\s*(make|run)\b"#, options: .regularExpression) != nil {
      callers.append(path)
    }
    XCTAssertEqual(callers, ["Calls/CorcCodexLeg.swift"])
  }

  /// ⟲ The seam is SPI (review L3): no file under App/ opens it; in the packages' sources only the seam
  /// declares it and only CorcAnswerCore imports it.
  func testOnlyCorcAnswerCoreOpensTheSeamSPI() throws {
    let root = CorcFixtures.repositoryRoot
    let needle = #"@_spi\s*\(\s*CorcAnswer\s*\)"#
    var inApp: [String] = []
    var appFiles = 0
    let app = try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent("App"), includingPropertiesForKeys: nil))
    for case let file as URL in app where file.pathExtension == "swift" {
      appFiles += 1
      if try String(contentsOf: file, encoding: .utf8).range(of: needle, options: .regularExpression) != nil {
        inApp.append(file.path)
      }
    }
    XCTAssertGreaterThan(appFiles, 50, "the scan found too few App sources — the path is wrong")
    XCTAssertEqual(inApp, [], "an App file opens the Corc seam")

    var inPackages: [String] = []
    for package in try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Packages").path).sorted() {
      let sources = root.appendingPathComponent("Packages/\(package)/Sources")
      guard let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else { continue }
      for case let file as URL in files where file.pathExtension == "swift" {
        if try String(contentsOf: file, encoding: .utf8).range(of: needle, options: .regularExpression) != nil {
          inPackages.append(String(file.path.dropFirst(root.path.count + 1)))
        }
      }
    }
    XCTAssertEqual(
      inPackages.sorted(),
      [
        "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Calls/CorcCodexLeg.swift",
        "Packages/CorcAnswerCore/Sources/CorcAnswerCore/Codex/CorcCodexToolList.swift",
        "Packages/PlaybookCore/Sources/PlaybookRunner/Adapters/Codex/CorcCodexFence.swift",
      ])
  }

  /// No App framework: the package is logic only.
  func testNoAppFramework() throws {
    for (path, text) in try sources() {
      for framework in ["SwiftUI", "AppKit", "WebKit", "Cocoa"] {
        XCTAssertNil(text.range(of: #"\bimport\s+\#(framework)\b"#, options: .regularExpression), "\(path) imports \(framework)")
      }
    }
  }

  private func sources() throws -> [(String, String)] {
    let folder = CorcFixtures.repositoryRoot.appendingPathComponent(Self.sourcesFolder)
    let files = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
    var found: [(String, String)] = []
    for case let file as URL in files where file.pathExtension == "swift" {
      found.append((String(file.path.dropFirst(folder.path.count + 1)), try String(contentsOf: file, encoding: .utf8)))
    }
    XCTAssertGreaterThan(found.count, 10, "the scan found too few sources — the path is wrong")
    return found.sorted { $0.0 < $1.0 }
  }
}
