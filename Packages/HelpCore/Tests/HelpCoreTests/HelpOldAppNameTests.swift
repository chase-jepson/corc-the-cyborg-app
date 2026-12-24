import Foundation
import HelpCore
import XCTest

/// Step 6 (RN1c, RN2): the Help says "Corc" where it names the app. The Swift guard in CommandOSShell scans
/// `.swift` only, so the shipped Topics/*.md are guarded here. A line with the standalone word CommandOS must
/// hold one of the kept fragments below: the old data folder that the
/// rename moves (its old name, the link left there, and the old backups). Each fragment must still occur, so a
/// fragment that goes stale fails here too. RN2 renamed the app bundle, so no line may name the app menu, the
/// macOS Notifications entry or the folder prompt "CommandOS" any more.
final class HelpOldAppNameTests: XCTestCase {
  /// (topic id, fragment). A fragment may occur on many lines.
  private static let keptFragments: [(topic: String, fragment: String)] = [
    // The old data folder by name (plan §4.2): where the data was, and the link the move leaves there.
    ("data-locations", "`~/Library/Application Support/CommandOS`"),
    ("data-locations", "a link named `CommandOS`"),
    ("data-locations", "`CommandOS Backups`"),
    ("troubleshooting", "from `CommandOS` to `corc-the-cyborg`"),
    ("troubleshooting", "with only `CommandOS` left"),
    ("troubleshooting", "**`CommandOS` is not a data folder it made**"),
    ("troubleshooting", "If `CommandOS` is a link and your data is where it points"),
    ("troubleshooting", "put that folder back at `CommandOS`"),
    ("troubleshooting", "Corc never changes `CommandOS` or follows it."),
    ("troubleshooting", "**`CommandOS` points to `corc-the-cyborg`, but that folder is missing.**"),
    ("troubleshooting", "Delete the link named `CommandOS`"),
    ("troubleshooting", "back to `CommandOS`"),
  ]

  /// The words Corc types into agent panes are "Corc ..." (envelope ruling, 2026-11-11; Chase, 10-28: "fix
  /// everything"). The Help quotes them, and no line may quote the old "CommandOS" ones.
  func testHelpQuotesTheCorcWireWords() throws {
    let help = try XCTUnwrap(HelpCatalog.bundledTopics().first { $0.id == "agent-messages" }).markdown
    XCTAssertTrue(help.contains("Corc message 7F3A91C2D04B6E18 from"))
    XCTAssertTrue(help.contains(#"a "Corc body" line"#))
    XCTAssertTrue(help.contains("has no Corc message tools"))
  }

  func testOnlyKeptFragmentsNameTheOldApp() throws {
    let word = try NSRegularExpression(pattern: "(?<![A-Za-z0-9_])CommandOS(?![A-Za-z0-9_])")
    var seen = Set<Int>()
    var offenders: [String] = []
    let topics = try HelpCatalog.bundledTopics()
    XCTAssertGreaterThan(topics.count, 15, "the topics were not found")
    for topic in topics {
      for (number, raw) in topic.markdown.components(separatedBy: "\n").enumerated() {
        var line = raw
        for index in Self.keptFragments.indices {
          let kept = Self.keptFragments[index]
          guard kept.topic == topic.id && line.contains(kept.fragment) else { continue }
          seen.insert(index)
          line = line.replacingOccurrences(of: kept.fragment, with: "")
        }
        if word.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil {
          offenders.append("\(topic.id).md:\(number + 1): \(raw.prefix(100))")
        }
      }
    }
    XCTAssertTrue(offenders.isEmpty, "Help names the old app. Use Corc, or review it onto the kept list:\n\(offenders.joined(separator: "\n"))")
    let stale = Self.keptFragments.indices.filter { !seen.contains($0) }.map { Self.keptFragments[$0] }
    XCTAssertTrue(stale.isEmpty, "A kept fragment is gone: remove it from the list: \(stale)")
  }
}
