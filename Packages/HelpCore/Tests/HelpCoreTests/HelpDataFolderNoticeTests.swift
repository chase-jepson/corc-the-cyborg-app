import Foundation
import HelpCore
import XCTest

/// Step 6 (RN2, review-rn2 S2b): each data-folder notice that sends Chase to Help ▸ Troubleshooting finds a
/// bullet there for its state. The notices' words are read from the source text of CommandOSShell's
/// `DataFolderNotice` (HelpCore has no dependency on it), and each bullet is found by its bold lead in the
/// troubleshooting topic's data-folder section, never by its line number.
final class HelpDataFolderNoticeTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HelpCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // HelpCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let noticeFile = "Packages/CommandOSShell/Sources/CommandOSShell/DataFolderNotice.swift"
  private static let pointer = "Help ▸ Troubleshooting"
  private static let section = "## Corc did not move its data folder"

  /// The bullet each pointing case leads to, by its bold lead. A new case that points at Troubleshooting
  /// fails here until it has a row, and its row a bullet.
  private static let bullets: [String: String] = [
    "bothPresent": "**It found two data folders.**",
    "oldFolderAfterMove": "**It found two data folders.**",
    "foreignLink": "**`CommandOS` is not a data folder it made**",
    "oldIsNotAFolder": "**`CommandOS` is not a data folder it made**",
    "newIsNotAFolder": "**`corc-the-cyborg` is not a folder.**",
    "linkWithoutNewFolder": "**`CommandOS` points to `corc-the-cyborg`, but that folder is missing.**",
  ]

  /// The names of every `case` arm in the notice's source whose words name Help ▸ Troubleshooting.
  private static func pointingCases() throws -> Set<String> {
    let text = try String(contentsOf: root.appendingPathComponent(noticeFile), encoding: .utf8)
    let name = try NSRegularExpression(pattern: #"\.([A-Za-z]+)"#)
    var arm: [String] = []
    var pointing = Set<String>()
    for raw in text.components(separatedBy: "\n") {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("case ."), line.hasSuffix(":") {
        let range = NSRange(line.startIndex..., in: line)
        arm = name.matches(in: line, range: range).compactMap { Range($0.range(at: 1), in: line).map { String(line[$0]) } }
        continue
      }
      if line.hasPrefix("}") || line.hasPrefix("switch ") { arm = [] }
      if line.contains(pointer) { pointing.formUnion(arm) }
    }
    return pointing
  }

  /// The bullets of the troubleshooting topic's data-folder section.
  private static func sectionBullets() throws -> [String] {
    let topic = try XCTUnwrap(HelpCatalog.bundledTopics().first { $0.id == "troubleshooting" }, "no troubleshooting")
    let lines = topic.markdown.components(separatedBy: "\n")
    let start = try XCTUnwrap(lines.firstIndex(of: section), "no section \(section)")
    let rest = lines[(start + 1)...]
    let end = rest.firstIndex { $0.hasPrefix("## ") } ?? lines.endIndex
    return lines[(start + 1)..<end].filter { $0.hasPrefix("- ") }
  }

  /// ⟲ Every notice that points at Help ▸ Troubleshooting has a bullet there for its state.
  func testEveryPointingNoticeHasItsBullet() throws {
    let pointing = try Self.pointingCases()
    XCTAssertTrue(pointing.contains("linkWithoutNewFolder"), "the notice's source was not read: \(pointing)")
    XCTAssertEqual(pointing, Set(Self.bullets.keys), "a notice points at Troubleshooting with no row here, or a row lost its pointer")
    let bullets = try Self.sectionBullets()
    XCTAssertGreaterThanOrEqual(bullets.count, 4, "the section's bullets were not found")
    for (notice, lead) in Self.bullets.sorted(by: { $0.key < $1.key }) {
      XCTAssertTrue(bullets.contains { $0.contains(lead) }, "\(notice): no bullet \(lead) in \(Self.section)")
    }
  }

  /// ⟲ (review-rn2 S2a) The two-folders notice says Troubleshooting shows how to check which folder is newer: the
  /// bullet says how, and never tells Chase to remove the old name's folder.
  func testTheTwoFoldersBulletSaysHowToCheckWhichIsNewer() throws {
    let bullet = try XCTUnwrap(try Self.sectionBullets().first { $0.contains("**It found two data folders.**") })
    XCTAssertTrue(bullet.contains("If both do, keep the newer one: compare the Date Modified of `agent-sessions.json`"))
    XCTAssertFalse(bullet.lowercased().contains("remove"))
    let notice = try String(contentsOf: Self.root.appendingPathComponent(Self.noticeFile), encoding: .utf8)
    XCTAssertTrue(notice.contains("Help ▸ Troubleshooting shows how to check which one is newer."))
  }
}
