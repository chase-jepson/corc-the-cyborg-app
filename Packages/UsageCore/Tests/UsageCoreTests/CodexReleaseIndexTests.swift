import UsageCore
import XCTest

/// The fixtures in `Fixtures/codex-update/` are real replies, trimmed to a few fields: each index read
/// once on 2026-10-02 (all said 0.160.0), and this Mac's `~/.codex/version.json` copied as it was.
final class CodexReleaseIndexTests: XCTestCase {
  private static let latest = CodexVersion(major: 0, minor: 160, patch: 0)

  /// ⟲ Each install asks the index Codex's own check asks for it.
  func testEachInstallAsksItsOwnIndex() {
    XCTAssertEqual(
      CodexReleaseIndex.url(for: .homebrewCask).absoluteString, "https://formulae.brew.sh/api/cask/codex.json")
    XCTAssertEqual(CodexReleaseIndex.url(for: .npm).absoluteString, "https://registry.npmjs.org/@openai/codex/latest")
    XCTAssertEqual(
      CodexReleaseIndex.url(for: .other).absoluteString, "https://api.github.com/repos/openai/codex/releases/latest")
  }

  /// ⟲ Each real reply gives its version.
  func testReadsEachRealReply() throws {
    XCTAssertEqual(
      CodexReleaseIndex.latestVersion(
        for: .homebrewCask, from: try Fixture.data("codex-update/homebrew-cask-codex.json")), Self.latest)
    XCTAssertEqual(
      CodexReleaseIndex.latestVersion(for: .npm, from: try Fixture.data("codex-update/npm-codex-latest.json")),
      Self.latest)
    XCTAssertEqual(
      CodexReleaseIndex.latestVersion(
        for: .other, from: try Fixture.data("codex-update/github-codex-release-latest.json")), Self.latest)
  }

  /// ⟲ A reply for another index, package or document gives nothing.
  func testAnotherIndexsReplyGivesNothing() throws {
    let cask = try Fixture.data("codex-update/homebrew-cask-codex.json")
    let npm = try Fixture.data("codex-update/npm-codex-latest.json")

    XCTAssertNil(CodexReleaseIndex.latestVersion(for: .npm, from: cask))
    XCTAssertNil(CodexReleaseIndex.latestVersion(for: .homebrewCask, from: npm))
    XCTAssertNil(CodexReleaseIndex.latestVersion(for: .other, from: npm))
    XCTAssertNil(
      CodexReleaseIndex.latestVersion(for: .homebrewCask, from: Data(#"{"token": "codex-app", "version": "9.9.9"}"#.utf8)))
    XCTAssertNil(CodexReleaseIndex.latestVersion(for: .homebrewCask, from: Data("<html>rate limited</html>".utf8)))
    XCTAssertNil(CodexReleaseIndex.latestVersion(for: .npm, from: Data(#"["0.160.0"]"#.utf8)))
  }

  /// ⟲ GitHub's draft or pre-release, or a tag Codex does not use, gives nothing.
  func testOnlyAFinalGitHubReleaseCounts() throws {
    let reply = try XCTUnwrap(
      JSONSerialization.jsonObject(with: try Fixture.data("codex-update/github-codex-release-latest.json"))
        as? [String: Any])

    func version(_ changes: [String: Any]) throws -> CodexVersion? {
      let data = try JSONSerialization.data(withJSONObject: reply.merging(changes) { _, new in new })
      return CodexReleaseIndex.latestVersion(for: .other, from: data)
    }

    XCTAssertEqual(try version([:]), Self.latest)
    XCTAssertNil(try version(["prerelease": true]))
    XCTAssertNil(try version(["draft": true]))
    XCTAssertNil(try version(["tag_name": "v0.160.0"]))
    XCTAssertNil(try version(["tag_name": "rust-v0.161.0-alpha.2"]))
  }

  /// ⟲ Codex's own cache, in its 0.157.1 format: the newest version and the one skipped in its dialog.
  func testReadsCodexsOwnCache() throws {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("CodexReleaseIndexTests.\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let file = home.appendingPathComponent("version.json")

    XCTAssertNil(CodexOwnUpdateCache.read(codexHome: home.path), "no file")
    try Fixture.data("codex-update/version.json").write(to: file)
    XCTAssertEqual(
      CodexOwnUpdateCache.read(codexHome: home.path),
      CodexOwnUpdateCache.Entry(latest: CodexVersion(major: 0, minor: 159, patch: 2), dismissed: nil))
    try Data(#"{"latest_version": "0.160.0", "dismissed_version": "0.160.0"}"#.utf8).write(to: file)
    XCTAssertEqual(
      CodexOwnUpdateCache.read(codexHome: home.path),
      CodexOwnUpdateCache.Entry(latest: CodexVersion(major: 0, minor: 160, patch: 0), dismissed: CodexVersion(major: 0, minor: 160, patch: 0)))
    try Data(#"{"latest_version": null, "last_checked_at": null}"#.utf8).write(to: file)
    XCTAssertEqual(CodexOwnUpdateCache.read(codexHome: home.path), CodexOwnUpdateCache.Entry(latest: nil, dismissed: nil))
    try Data("not json".utf8).write(to: file)
    XCTAssertNil(CodexOwnUpdateCache.read(codexHome: home.path))
  }
}
