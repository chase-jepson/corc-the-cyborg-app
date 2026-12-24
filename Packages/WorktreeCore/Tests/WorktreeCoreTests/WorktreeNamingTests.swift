import XCTest
@testable import WorktreeCore

final class WorktreeNamingTests: XCTestCase {
  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }()

  /// 2026-09-27 12:00 UTC.
  private static let sampleDate = Date(timeIntervalSince1970: 1_790_510_400)

  private func name(task: String?, provider: String = "claude", random: String = "ab12", taken: Set<String> = []) -> WorktreeName {
    WorktreeNaming.branchName(
      taskName: task, provider: provider, date: Self.sampleDate, random: random,
      calendar: Self.utc, isTaken: { taken.contains($0) })
  }

  // MARK: - slug

  func testSlugLowercasesAndHyphenatesWords() {
    XCTAssertEqual(WorktreeNaming.slug("Fix Login Bug"), "fix-login-bug")
  }

  func testSlugCollapsesRunsOfSpacesAndPunctuation() {
    XCTAssertEqual(WorktreeNaming.slug("  spaces   and___stuff!! "), "spaces-and-stuff")
  }

  func testSlugDropsEmoji() {
    XCTAssertEqual(WorktreeNaming.slug("🚀 Launch 🚀 day"), "launch-day")
  }

  func testSlugFoldsAccents() {
    XCTAssertEqual(WorktreeNaming.slug("Café Olé"), "cafe-ole")
  }

  func testSlugNeutralizesDotDotAndSlashes() {
    XCTAssertEqual(WorktreeNaming.slug("../etc/passwd"), "etc-passwd")
  }

  func testSlugTrimsLeadingAndTrailingHyphens() {
    XCTAssertEqual(WorktreeNaming.slug("--leading and trailing--"), "leading-and-trailing")
  }

  func testSlugNeutralizesLockSuffix() {
    XCTAssertEqual(WorktreeNaming.slug("branch.lock"), "branch-lock")
  }

  func testSlugCapsLengthWithoutLeavingATrailingHyphen() {
    let slug = WorktreeNaming.slug(String(repeating: "a", count: 39) + " bcd")
    XCTAssertEqual(slug, String(repeating: "a", count: 39))
    XCTAssertEqual(WorktreeNaming.slug(String(repeating: "x", count: 90))?.count, WorktreeNaming.maxSlugLength)
  }

  func testSlugIsNilRatherThanEmpty() {
    XCTAssertNil(WorktreeNaming.slug(""))
    XCTAssertNil(WorktreeNaming.slug("🚀🔥"))
    XCTAssertNil(WorktreeNaming.slug("..."))
    XCTAssertNil(WorktreeNaming.slug("   "))
  }

  func testSlugOutputOnlyUsesAllowedCharacters() {
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
    for input in ["Ünïcødé ✓ 漢字 x", "a..b", "@{HEAD}~1^2:?*[", "tab\there"] {
      let slug = WorktreeNaming.slug(input) ?? ""
      XCTAssertTrue(slug.allSatisfy(allowed.contains), "\(input) → \(slug)")
      XCTAssertFalse(slug.hasPrefix("-") || slug.hasSuffix("-") || slug.contains("--"), slug)
    }
  }

  // MARK: - branchName

  func testTaskNameBecomesCosSlugBranchAndFolder() {
    let result = name(task: "Fix login bug")
    XCTAssertEqual(result.branch, "cos/fix-login-bug")
    XCTAssertEqual(result.folderName, "fix-login-bug")
  }

  func testNoTaskNameUsesProviderDateAndRandom() {
    XCTAssertEqual(name(task: nil).branch, "cos/claude-0927-ab12")
  }

  func testUnusableTaskNameFallsBackToProviderForm() {
    XCTAssertEqual(name(task: "🚀", provider: "Codex").branch, "cos/codex-0927-ab12")
  }

  func testRandomIsReducedToFourSafeCharacters() {
    XCTAssertEqual(name(task: nil, random: "Z9/x-yq").branch, "cos/claude-0927-z9xy")
  }

  func testClashAddsNumericSuffixStartingAtTwo() {
    XCTAssertEqual(name(task: "fix", taken: ["fix"]).branch, "cos/fix-2")
    XCTAssertEqual(name(task: "fix", taken: ["fix", "fix-2"]).branch, "cos/fix-3")
  }

  func testIsTakenIsAskedAboutTheFolderLeafNotTheFullBranch() {
    var asked: [String] = []
    _ = WorktreeNaming.branchName(
      taskName: "fix", provider: "claude", date: Self.sampleDate, random: "ab12",
      calendar: Self.utc, isTaken: { asked.append($0); return asked.count < 2 })
    XCTAssertEqual(asked, ["fix", "fix-2"])
  }

  func testRandomSuffixIsFourLowercaseAlphanumerics() {
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789")
    let suffix = WorktreeNaming.randomSuffix()
    XCTAssertEqual(suffix.count, 4)
    XCTAssertTrue(suffix.allSatisfy(allowed.contains))
  }

  // MARK: - The playbook copies' names (review P3)

  /// ⟲ P3: `playbook-<id>` names a playbook run's copy (`cos/playbook-<id>`). An agent's task with such
  /// a name gets its provider in front, so it never takes — or looks like — a playbook copy. A suffix
  /// for a clash could not move it out (`playbook-x-2` is still a playbook name).
  func testAnAgentsTaskNeverGetsAPlaybookCopysName() {
    XCTAssertEqual(name(task: "playbook-security").branch, "cos/claude-playbook-security")
    XCTAssertEqual(name(task: "Playbook Security", provider: "Codex").folderName, "codex-playbook-security")
    XCTAssertEqual(name(task: "playbook-security", taken: ["claude-playbook-security"]).folderName, "claude-playbook-security-2")
    XCTAssertEqual(name(task: "playbook").folderName, "playbook", "no id after the prefix: not a playbook copy's name")
    XCTAssertEqual(name(task: "my playbook-x").folderName, "my-playbook-x")
  }

  /// The prefixed name still fits the slug cap and never ends in "-".
  func testAPrefixedNameStaysWithinTheCap() {
    let long = "playbook-" + String(repeating: "a", count: 25) + " " + String(repeating: "b", count: 10)
    let leaf = name(task: long).folderName
    XCTAssertLessThanOrEqual(leaf.count, WorktreeNaming.maxSlugLength)
    XCTAssertTrue(leaf.hasPrefix("claude-playbook-"))
    XCTAssertFalse(leaf.hasSuffix("-"))
  }

  /// A provider whose own name would start the playbook prefix still can't land there.
  func testAProviderNamedLikeTheNamespaceFallsBackToAgent() {
    XCTAssertEqual(name(task: "playbook-x", provider: "playbook").folderName, "agent-playbook-x")
    XCTAssertEqual(name(task: nil, provider: "playbook").folderName, "agent-playbook-0927-ab12")
  }

  /// A playbook run's own copy keeps its name, and clashes still move it within its namespace.
  func testAPlaybookCopyKeepsItsName() {
    func playbook(_ task: String, taken: Set<String> = []) -> String {
      WorktreeNaming.branchName(
        taskName: task, provider: "claude", date: Self.sampleDate, random: "ab12", calendar: Self.utc,
        allowsPlaybookName: true, isTaken: { taken.contains($0) }
      ).branch
    }
    XCTAssertEqual(playbook("playbook-security"), "cos/playbook-security")
    XCTAssertEqual(playbook("playbook-security", taken: ["playbook-security"]), "cos/playbook-security-2")
  }
}
