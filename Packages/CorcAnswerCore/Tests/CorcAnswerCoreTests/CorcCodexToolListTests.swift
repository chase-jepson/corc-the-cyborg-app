import Foundation
import XCTest

@testable import CorcAnswerCore
@_spi(CorcAnswer) @testable import PlaybookRunner

/// Item 5 (plan §4.5, §4.5b): Corc's own Codex lists, separate from the audit's, each with its
/// provenance; the 0.164.0 list is P0's, byte for byte.
final class CorcCodexToolListTests: XCTestCase {
  /// The 0.164.0 entry: its file is in this package's bundle, is P0's locked list byte for byte, and
  /// passes the audit's own lock check for `gpt-6-luna`.
  func testThePinnedListIsP0sLockedList() throws {
    let entry = try XCTUnwrap(CorcCodexToolList.pinned.first)
    XCTAssertEqual(CorcCodexToolList.pinned.count, 1)
    XCTAssertEqual(entry.version, AuditCLIVersion(major: 0, minor: 164, patch: 0))
    let catalog = try XCTUnwrap(entry.catalog())
    let shipped = try Data(contentsOf: catalog.file)
    let p0 = try Data(contentsOf: CorcFixtures.repositoryRoot.appendingPathComponent(
      "docs/evidence/corc-headless-probe/codex-tool-list-0.164.0/codex-cli-0.164.0.json"))
    XCTAssertEqual(shipped, p0)
    XCTAssertEqual(CodexToolList.sha256(of: shipped), entry.sha256)
    XCTAssertNoThrow(
      try CodexToolList.checkedCatalog(catalog.file, sha256: entry.sha256, model: CorcCodexFence.model, version: entry.version))
  }

  /// Each entry names its provenance: the derive record (whose locked SHA-256 is the entry's) and the
  /// evidence doc, both in the repository.
  func testEveryEntryHasItsProvenance() throws {
    for entry in CorcCodexToolList.pinned {
      let record = CorcFixtures.repositoryRoot.appendingPathComponent(entry.deriveRecord)
      let evidence = CorcFixtures.repositoryRoot.appendingPathComponent(entry.evidence)
      XCTAssertTrue(FileManager.default.fileExists(atPath: evidence.path), entry.evidence)
      let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: record)) as? [String: Any])
      XCTAssertEqual((json["locked"] as? [String: Any])?["sha256"] as? String, entry.sha256)
      XCTAssertEqual(json["codex_version"] as? String, "codex-cli \(entry.version)")
    }
  }

  /// Corc's lists and the audit's never share a version, a file or a hash.
  func testCorcsListsAreSeparateFromTheAudits() {
    for corc in CorcCodexToolList.pinned {
      for audit in CodexToolList.pinned {
        XCTAssertNotEqual(corc.version, audit.version)
        XCTAssertNotEqual(corc.sha256, audit.sha256)
      }
    }
    XCTAssertNotEqual(CorcCodexToolList.resourceBundleName, CodexToolList.resourceBundleName)
    XCTAssertNotEqual(CorcCodexToolList.folderName, CodexToolList.folderName)
  }

  /// A bundle that is missing gives no catalog (a failed call), never a crash.
  func testAMissingBundleGivesNoCatalog() {
    XCTAssertNil(CorcCodexToolList.pinned.first?.catalog(searching: [URL(fileURLWithPath: "/private/tmp/corc-k1-none")]))
  }
}
