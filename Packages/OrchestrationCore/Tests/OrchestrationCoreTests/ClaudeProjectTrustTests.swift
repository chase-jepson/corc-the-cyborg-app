import CommandOSShell
import Foundation
import SessionAllocation
import XCTest
@testable import OrchestrationCore

/// CT-78, review-f3 B2: a Claude successor (Rotate Now, Rotate To, a failover) in a folder the account's
/// Claude never trusted is refused up front. The rule is Claude 2.1.295's (`ClaudeProjectTrust`).
final class ClaudeProjectTrustTests: XCTestCase {
  private var scratch: String!
  private var config: String { (scratch as NSString).appendingPathComponent("config/.claude.json") }

  override func setUpWithError() throws {
    let url = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("commandos-b2-\(UUID().uuidString)")
    scratch = url.path
    try FileManager.default.createDirectory(atPath: (scratch as NSString).appendingPathComponent("config"), withIntermediateDirectories: true)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(atPath: scratch)
  }

  /// ⟲ The folder itself, or a folder above it outside any repository (C0: subfolders inherit).
  func testAFolderOrAFolderAboveItOutsideARepositoryIsTrusted() throws {
    let parent = try folder("work")
    let child = try folder("work/notes/today")
    let other = try folder("elsewhere")
    try trust([parent])

    XCTAssertTrue(trusted(parent))
    XCTAssertTrue(trusted(child))
    XCTAssertFalse(trusted(other))
  }

  /// ⟲ review-f3b SHOULD-2, live on 2.1.295: Claude's own "don't ask again" rules in a folder's untracked
  /// settings.local.json bring no dialog when a folder above is trusted — so they don't refuse here.
  func testClaudesOwnLocalAllowRulesDontRefuse() throws {
    let parent = try folder("work")
    let child = try folder("work/app")
    try write(#"{"permissions":{"allow":["Bash(ls:*)"]}}"#, to: "work/app/.claude/settings.local.json")
    try write(#"{"mcpServers":{"docs":{"command":"docs-server"}}}"#, to: "work/app/.mcp.json")
    try trust([parent])

    XCTAssertEqual(verdict(child), .trusted)
  }

  /// ⟲ Settings that widen what Claude may do make it ask again though a folder above is trusted; the
  /// folder's own key covers them.
  func testWideningSettingsAskAgainUnderTrustFromAbove() throws {
    let parent = try folder("work")
    let widening: [(String, String)] = [
      (".claude/settings.json", #"{"permissions":{"allow":["Bash(rm:*)"]}}"#),
      (".claude/settings.json", #"{"permissions":{"additionalDirectories":["/private/tmp"]}}"#),
      (".claude/settings.json", #"{"extraKnownMarketplaces":{"m":{"source":{"source":"url","url":"https://x"}}}}"#),
      (".claude/settings.local.json", #"{"extraKnownMarketplaces":{"m":{}}}"#),
      (".mcp.json", #"{"mcpServers":{"api":{"url":"https://x","headersHelper":"./token.sh"}}}"#),
      (".claude/settings.json", "not json"),
    ]
    for (file, text) in widening {
      let name = UUID().uuidString
      let child = try folder("work/" + name)
      try write(text, to: "work/\(name)/\(file)")
      try trust([parent])
      XCTAssertEqual(verdict(child), .asksAgain, "\(file): \(text)")
      try trust([parent, child])
      XCTAssertEqual(verdict(child), .trusted, "its own key, \(file)")
    }
    let served = try folder("work/served")
    try trust([parent], servers: [served])
    XCTAssertEqual(verdict(served), .asksAgain, "a local MCP server with a header helper")
    try trust([parent], emptyServers: [served])
    XCTAssertEqual(verdict(served), .trusted, "an empty server table, as Claude writes it")
  }

  /// ⟲ review-f3b delta (LOW a): inside a repository, local allow rules count only for a file git tracks
  /// — Claude's own check — so its usual untracked "don't ask again" file never refuses for good.
  func testLocalAllowRulesAskAgainOnlyWhenGitTracksTheFile() throws {
    let repository = try folder("repo")
    try git(["init", "-q"], in: repository)
    let middle = try folder("repo/packages")
    let inside = try folder("repo/packages/app")
    try write(#"{"permissions":{"allow":["Bash(ls:*)"]}}"#, to: "repo/packages/app/.claude/settings.local.json")
    try trust([middle])
    XCTAssertEqual(verdict(inside), .trusted, "an untracked file")

    try git(["add", "packages/app/.claude/settings.local.json"], in: repository)
    XCTAssertEqual(verdict(inside), .asksAgain, "a file git tracks")
  }

  /// ⟲ review-f3b delta (LOW b): for a linked worktree Claude reads settings.local.json from the main
  /// repository's top: a tracked one with allow rules there asks again for the worktree.
  func testAWorktreeCountsItsMainRepositorysLocalSettings() throws {
    let main = try folder("main")
    try git(["init", "-q"], in: main)
    try git(["-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-q", "--allow-empty", "-m", "start"], in: main)
    try git(["worktree", "add", "-q", scratch + "/copies/wt"], in: main)
    // Only the main repository has the file (tracked in its index); the worktree has none of its own.
    try write(#"{"permissions":{"allow":["Bash(ls:*)"]}}"#, to: "main/.claude/settings.local.json")
    try git(["add", ".claude/settings.local.json"], in: main)
    let worktree = scratch + "/copies/wt"
    let inside = try folder("copies/wt/sub")
    try trust([worktree])

    XCTAssertEqual(verdict(inside), .asksAgain)
  }

  /// ⟲ review-f3b delta S1: Claude takes a local settings file as tracked with no git run when it or
  /// `.claude` is a link, or `.claude/.git` is there — outside a repository too.
  func testALinkedOrGitMarkedLocalFileAsksAgainOutsideARepository() throws {
    let parent = try folder("work")
    let linked = try folder("work/linked")
    try write(#"{"permissions":{"allow":["Bash(ls:*)"]}}"#, to: "elsewhere/settings.local.json")
    try folder("work/linked/.claude")
    try FileManager.default.createSymbolicLink(
      atPath: linked + "/.claude/settings.local.json", withDestinationPath: scratch + "/elsewhere/settings.local.json")
    let marked = try folder("work/marked")
    try write(#"{"permissions":{"allow":["Bash(ls:*)"]}}"#, to: "work/marked/.claude/settings.local.json")
    try folder("work/marked/.claude/.git")
    try trust([parent])

    XCTAssertEqual(verdict(linked), .asksAgain, "a linked settings.local.json")
    XCTAssertEqual(verdict(marked), .asksAgain, "a .claude/.git")
  }

  /// ⟲ review-f3b delta D-MF1: Claude merges `.mcp.json` from the folder and every folder above it but
  /// `/`: a header helper in a trusted parent's, or an intermediate folder's, asks again.
  func testAnMCPServerAboveTheFolderAsksAgain() throws {
    let parent = try folder("work")
    let notes = try folder("work/notes")
    let deep = try folder("work/a/b")
    try write(#"{"mcpServers":{"api":{"url":"https://x","headersHelper":"./t.sh"}}}"#, to: "work/a/.mcp.json")
    try trust([parent])
    XCTAssertEqual(verdict(deep), .asksAgain, "an intermediate folder's .mcp.json")
    XCTAssertEqual(verdict(notes), .trusted)

    try write(#"{"mcpServers":{"api":{"url":"https://x","headersHelper":"./t.sh"}}}"#, to: "work/.mcp.json")
    XCTAssertEqual(verdict(notes), .asksAgain, "the trusted parent's .mcp.json")
  }

  /// ⟲ review-f3b delta S2: a settings key written twice can't be read for sure (Foundation keeps the
  /// first, Claude the last).
  func testASettingsKeyWrittenTwiceAsksAgain() throws {
    let parent = try folder("work")
    let child = try folder("work/app")
    try write(#"{"permissions":{},"permissions":{"allow":["Bash(rm:*)"]}}"#, to: "work/app/.claude/settings.json")
    try trust([parent])

    XCTAssertEqual(verdict(child), .asksAgain)
  }

  /// Claude's own tracking check, by git: tracked, untracked, not a repository; no git is untracked.
  func testTheLocalTrackingCheckReadsGitAsClaudeDoes() throws {
    let plain = try folder("plain")
    XCTAssertEqual(ClaudeProjectSettings.localTracking(in: plain, timeout: 10), .indeterminate)
    XCTAssertEqual(ClaudeProjectSettings.localTracking(in: plain, git: "/private/tmp/no-such-git", timeout: 10), .untracked)
    let repository = try folder("repo")
    try git(["init", "-q"], in: repository)
    try write("{}", to: "repo/.claude/settings.local.json")
    XCTAssertEqual(ClaudeProjectSettings.localTracking(in: repository, timeout: 10), .untracked)
    try git(["add", ".claude/settings.local.json"], in: repository)
    XCTAssertEqual(ClaudeProjectSettings.localTracking(in: repository, timeout: 10), .tracked)
  }

  /// ⟲ Live on 2.1.295: a repository inside a trusted folder shows the dialog. The walk stops at the
  /// repository's top.
  func testARepositoryInsideATrustedFolderIsNotTrusted() throws {
    let parent = try folder("projects")
    let repository = try folder("projects/app")
    try folder("projects/app/.git")
    let inside = try folder("projects/app/Sources")
    try trust([parent])

    XCTAssertFalse(trusted(repository))
    XCTAssertFalse(trusted(inside))
    try trust([repository])
    XCTAssertTrue(trusted(inside), "a folder inside a trusted repository")
  }

  /// ⟲ A linked worktree outside its repository counts its main repository's trust (Claude's project key);
  /// one whose worktree folder doesn't point back at it does not.
  func testALinkedWorktreeCountsItsRepositorysTrust() throws {
    let main = try folder("main")
    try folder("main/.git/worktrees/copy")
    let copy = try folder("copies/copy")
    try write("gitdir: \(main)/.git/worktrees/copy\n", to: "copies/copy/.git")
    try write("../..\n", to: "main/.git/worktrees/copy/commondir")
    try write("\(copy)/.git\n", to: "main/.git/worktrees/copy/gitdir")
    try trust([main])

    XCTAssertTrue(trusted(copy))
    XCTAssertTrue(trusted(try folder("copies/copy/Sources")))

    try write("/private/tmp/somewhere-else/.git\n", to: "main/.git/worktrees/copy/gitdir")
    XCTAssertFalse(trusted(copy), "a worktree folder that doesn't point back")
  }

  /// ⟲ Fail closed, each with its own reason: no config folder, a config that can't be read for sure
  /// (too large, not a JSON object) is `.unreadable`; no file, an odd trust value or a missing folder is
  /// `.notTrusted`.
  func testWhatCantBeReadForSureIsRefused() throws {
    let work = try folder("work")
    XCTAssertEqual(verdict(work), .notTrusted, "no config file")
    XCTAssertEqual(ClaudeProjectTrust.verdict(folder: work, configFile: nil), .unreadable, "no config folder")
    XCTAssertEqual(ClaudeProjectTrust.verdict(folder: work, configFile: config, read: { _ in .unreadable }), .unreadable)
    try write("not json", to: "config/.claude.json")
    XCTAssertEqual(verdict(work), .unreadable)
    try write("[]", to: "config/.claude.json")
    XCTAssertEqual(verdict(work), .unreadable)
    for value in [#""true""#, "1", "false", "null"] {
      try write(#"{"projects": {"\#(work)": {"hasTrustDialogAccepted": \#(value)}}}"#, to: "config/.claude.json")
      XCTAssertEqual(verdict(work), .notTrusted, value)
    }
    try trust([work])
    XCTAssertEqual(verdict(work), .trusted)
    XCTAssertEqual(verdict(work + "/missing"), .notTrusted)
  }

  /// ⟲ review-f3b SHOULD-3: a key written twice — Foundation keeps one, Claude's JSON.parse the last — is
  /// not read for sure, also when an escape spells the same key.
  func testAKeyWrittenTwiceIsUnreadable() throws {
    let work = try folder("work")
    let escaped = work.replacingOccurrences(of: "w", with: "\\u0077")
    let texts = [
      #"{"projects": {"\#(work)": {"hasTrustDialogAccepted": true}, "\#(work)": {"hasTrustDialogAccepted": false}}}"#,
      #"{"projects": {"\#(work)": {"hasTrustDialogAccepted": true, "hasTrustDialogAccepted": false}}}"#,
      #"{"projects": {"\#(work)": {"hasTrustDialogAccepted": true}, "\#(escaped)": {"hasTrustDialogAccepted": false}}}"#,
    ]
    for text in texts {
      try write(text, to: "config/.claude.json")
      XCTAssertEqual(verdict(work), .unreadable, text)
    }
    try write(#"{"projects": {"\#(work)": {"hasTrustDialogAccepted": true}}, "x": {"projects": 1}}"#, to: "config/.claude.json")
    XCTAssertEqual(verdict(work), .trusted, "the same key in two objects is no duplicate")
  }

  func testEachRefusalHasItsOwnReason() {
    XCTAssertNil(ClaudeProjectTrust.refusal(.trusted, account: "Claude Work"))
    XCTAssertEqual(ClaudeProjectTrust.refusal(.notTrusted, account: "Claude Work"), "Open this folder once with Claude Work first.")
    XCTAssertEqual(
      ClaudeProjectTrust.refusal(.asksAgain, account: "Claude"),
      "This folder has its own Claude settings, so Claude asks about it again. Open it once with Claude and trust it there first.")
    XCTAssertEqual(
      ClaudeProjectTrust.refusal(.unreadable, account: "Claude"),
      "Corc couldn't read Claude's Claude settings to check that it trusts this folder.")
  }

  /// ⟲ Claude compares NFC paths byte for byte: a key in another normalization is another folder.
  func testPathsCompareAsNFCBytes() throws {
    let nfd = "caf\u{65}\u{301}"
    let made = try folder(nfd)
    let nfcPath = made.precomposedStringWithCanonicalMapping
    let nfdPath = made.decomposedStringWithCanonicalMapping
    XCTAssertNotEqual(Array(nfcPath.utf8), Array(nfdPath.utf8))

    try trust([nfdPath])
    XCTAssertFalse(trusted(made), "an NFD key matched")
    try trust([nfcPath])
    XCTAssertTrue(trusted(made))
  }

  /// A path through a link (`/tmp` is `/private/tmp`) is looked up by its real path.
  func testALinkedPathIsLookedUpByItsRealPath() throws {
    let work = try folder("work")
    try trust([work])

    XCTAssertTrue(trusted(work.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")))
  }

  /// The file Claude reads: an old `.config.json` first, then `.claude.json` in `CLAUDE_CONFIG_DIR`, or in
  /// the home folder for the default account (launched without it).
  func testTheConfigFileFollowsHowTheAccountLaunches() {
    let toolchain = AgentToolchain(
      claudeExecutablePath: "/bin/claude",
      claudeConfigDirByWorkspace: [.personal: "/h/.claude", .work: "/h/.claude-work"], claudeDefaultConfigDir: "/h/.claude",
      codexExecutablePath: "/bin/codex", codexHomeByWorkspace: [.personal: "/h/.codex"])
    let none: (String) -> Bool = { _ in false }

    XCTAssertEqual(ClaudeProjectTrust.configFile(for: .claudePersonal, toolchain: toolchain, home: "/h", exists: none), "/h/.claude.json")
    XCTAssertEqual(ClaudeProjectTrust.configFile(for: .claudeWork, toolchain: toolchain, home: "/h", exists: none), "/h/.claude-work/.claude.json")
    XCTAssertEqual(
      ClaudeProjectTrust.configFile(for: .claudeWork, toolchain: toolchain, home: "/h", exists: { $0 == "/h/.claude-work/.config.json" }),
      "/h/.claude-work/.config.json")
    XCTAssertNil(ClaudeProjectTrust.configFile(for: .codexPersonal, toolchain: toolchain, home: "/h", exists: none))
  }

  // MARK: Helpers

  @discardableResult
  private func folder(_ relative: String) throws -> String {
    let path = (scratch as NSString).appendingPathComponent(relative)
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
  }

  private func write(_ text: String, to relative: String) throws {
    let path = (scratch as NSString).appendingPathComponent(relative)
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
  }

  /// Writes the config with these folders trusted, as Claude writes it (other keys around it); `servers`
  /// get an untrusted entry with a local MCP server that has a header helper, `emptyServers` one with an
  /// empty server table.
  private func trust(_ folders: [String], servers: [String] = [], emptyServers: [String] = []) throws {
    var projects: [String: Any] = [:]
    for folder in folders { projects[folder] = ["hasTrustDialogAccepted": true, "allowedTools": [], "mcpServers": [:]] as [String: Any] }
    for folder in servers { projects[folder] = ["mcpServers": ["api": ["url": "https://x", "headersHelper": "./token.sh"]]] }
    for folder in emptyServers { projects[folder] = ["mcpServers": [:] as [String: Any]] }
    let object: [String: Any] = ["numStartups": 3, "projects": projects]
    try JSONSerialization.data(withJSONObject: object).write(to: URL(fileURLWithPath: config))
  }

  private func trusted(_ folder: String) -> Bool {
    ClaudeProjectTrust.isTrusted(folder: folder, configFile: config)
  }

  /// Runs git in `folder`, bounded, with no `GIT_*` from this process.
  private func git(_ arguments: [String], in folder: String) throws {
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/usr/bin/git"), arguments: arguments,
      environment: ["PATH": "/usr/bin:/bin", "LC_ALL": "C"], workingDirectory: URL(fileURLWithPath: folder, isDirectory: true),
      standardInput: Data(), inputEnd: .afterInput, timeout: 30, killGrace: 0.5, stdoutLimit: 16 * 1024, stderrLimit: 16 * 1024)
    let result = BoundedProcess().runBlocking(spec, control: BoundedProcessControl(), hooks: BoundedProcessHooks())
    XCTAssertEqual(result.exitStatus, 0, String(decoding: result.stderr, as: UTF8.self))
  }

  private func verdict(_ folder: String) -> ClaudeProjectTrust.Verdict {
    ClaudeProjectTrust.verdict(folder: folder, configFile: config)
  }
}
