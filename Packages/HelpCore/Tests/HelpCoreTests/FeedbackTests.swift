import Foundation
import XCTest
@testable import HelpCore

final class FeedbackTests: XCTestCase {
  private let os = OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 1)

  private func query(_ url: URL) throws -> [URLQueryItem] {
    try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
  }

  func testFeedbackOpensANewIssueOnThePublicRepository() throws {
    let url = FeedbackIssue.newIssueURL(appVersion: "0.1", macOS: os)
    XCTAssertEqual(url.scheme, "https")
    XCTAssertEqual(url.host, "github.com")
    XCTAssertEqual(url.path, "/chase-jepson/corc-the-cyborg-app/issues/new")
    XCTAssertEqual(
      FeedbackIssue.issuesURL.absoluteString, "https://github.com/chase-jepson/corc-the-cyborg-app/issues")
  }

  /// The whole prefilled text, pinned: a new field fails here until someone reviews what it makes public.
  func testTheIssueIsPrefilledWithTheTwoVersionsAndNothingElse() throws {
    let items = try query(FeedbackIssue.newIssueURL(appVersion: "0.1", macOS: os))
    XCTAssertEqual(items.map(\.name), ["body"])
    XCTAssertEqual(
      items.first?.value,
      """
      <!-- This issue is public. Leave out session text, file paths, account names and logs. -->

      What happened:

      What I expected:

      Steps to reproduce (if useful):

      App version: 0.1
      macOS: 15.2.1
      """)
  }

  func testAVersionThatIsNotAVersionReadsAsUnknown() throws {
    let path = FileManager.default.temporaryDirectory.path
    for bad in [nil, "", "0.1\npath", "0.1\n", "0.1/secret", path, "0.1 " + path, "1.2.3.4.5", String(repeating: "1", count: 33)] {
      let body = try XCTUnwrap(try query(FeedbackIssue.newIssueURL(appVersion: bad, macOS: os)).first?.value)
      XCTAssertTrue(body.contains("App version: unknown\nmacOS: 15.2.1"), "accepted: \(String(describing: bad))")
      XCTAssertFalse(body.contains(path))
      XCTAssertFalse(body.contains("secret"))
    }
  }

  func testTheHelpMenuUsesTheseLinksAndNoEmailIsLeft() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    func text(_ path: String) throws -> String {
      try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
    let commands = try text("App/Sources/Help/HelpCommands.swift")
    let help = try text("Packages/HelpCore/Sources/HelpCore/Topics/troubleshooting.md")
    XCTAssertTrue(commands.contains("Button(\"Send Feedback…\") { NSWorkspace.shared.open(Self.newIssueURL) }"))
    XCTAssertTrue(commands.contains("Button(\"Report an Issue…\") { NSWorkspace.shared.open(FeedbackIssue.issuesURL) }"))
    XCTAssertTrue(commands.contains("FeedbackIssue.newIssueURL("))
    XCTAssertTrue(help.contains("Send Feedback…"))
    XCTAssertTrue(help.contains("Report an Issue…"))
    for (name, source) in [("HelpCommands", commands), ("troubleshooting", help)] {
      XCTAssertFalse(source.localizedCaseInsensitiveContains("email"), name)
      XCTAssertFalse(source.contains("mailto:"), name)
    }
    // GitHub drops the prefilled text for most people when blank issues are off.
    XCTAssertTrue(try text(".github/ISSUE_TEMPLATE/config.yml").contains("blank_issues_enabled: true"))
  }
}
