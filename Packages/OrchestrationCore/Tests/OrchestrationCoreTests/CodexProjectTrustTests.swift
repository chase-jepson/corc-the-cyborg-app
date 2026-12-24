import Foundation
import XCTest
@testable import OrchestrationCore

/// C0b delta 9: a Codex in a folder its config does not trust stops at the trust dialog, where Enter
/// trusts the folder and saves it (C0b-6). CommandOS reads the account's `config.toml` — read only — and
/// refuses a Codex successor there; anything it can't read for sure is untrusted. The folder's real path
/// decides first, then its main repository root (C0b2 R7: 0.161.0 trusts a worktree or a subfolder
/// through the root) and any folder in between, as Codex 0.161.0 orders them (lane-cx3 (e)), byte for
/// byte; only top-level TOML lines are entries (review-cxw S6).
final class CodexProjectTrustTests: XCTestCase {
  private let home = "/private/tmp/codex-home"
  private var folders: [String] = []

  override func tearDown() {
    for folder in folders.reversed() { try? FileManager.default.removeItem(atPath: folder) }
    folders = []
    super.tearDown()
  }

  /// A new folder under /private/tmp (its real path); `name` is appended to a unique stem.
  private func folder(_ name: String = "") throws -> String {
    let path = "/private/tmp/codex-trust-\(UUID().uuidString)\(name)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    folders.append(path)
    return path
  }

  /// The account's config alone: no system or managed layer (`CodexProjectTrustLayerTests` has those), no
  /// forced managed preferences.
  private func trusted(_ folder: String, _ config: String?) -> Bool {
    let none = "/private/tmp/codex-trust-no-layer-\(UUID().uuidString)/config.toml"
    return CodexProjectTrust.isTrusted(
      folder: folder, codexHome: home, layers: .init(system: none, managed: none),
      read: { path in path == "/private/tmp/codex-home/config.toml" ? config.map { Data($0.utf8) } : nil },
      isForcedConfig: { false })
  }

  private func entry(_ path: String, _ level: String = "trusted") -> String {
    "[projects.\"\(path)\"]\ntrust_level = \"\(level)\"\n"
  }

  /// ⟲ The entry Codex writes, among other tables; the level must be "trusted"; a child folder is not the
  /// folder.
  func testAFolderCodexTrustsIsTrusted() throws {
    let app = try folder()
    let other = try folder()
    let child = app + "/sub"
    try FileManager.default.createDirectory(atPath: child, withIntermediateDirectories: false)
    let config = "model = \"gpt-6-luna\"\n\n" + entry(app) + "\n" + entry(other, "untrusted")
      + "\n[mcp_servers.tools]\ncommand = \"node\"\n"
    XCTAssertTrue(trusted(app, config))
    XCTAssertTrue(trusted(app + "/", config), "a trailing slash is the same folder")
    XCTAssertFalse(trusted(other, config), "untrusted")
    XCTAssertFalse(trusted(child, config), "a child is not listed")
  }

  /// ⟲ Unreadable is untrusted: no config, bytes that are not text, a folder that isn't there.
  func testAnUnreadableConfigOrFolderIsUntrusted() throws {
    let app = try folder()
    XCTAssertFalse(trusted(app, nil))
    XCTAssertFalse(CodexProjectTrust.isTrusted(folder: app, codexHome: home) { _ in Data([0xFF, 0xFE, 0x00]) })
    let gone = "/private/tmp/codex-trust-gone-\(UUID().uuidString)"
    XCTAssertFalse(trusted(gone, entry(gone)), "no real path: untrusted")
  }

  /// ⟲ Only the real path is looked up: `/tmp/x` given, `/private/tmp/x` listed → trusted; `/tmp/x` listed
  /// but not its real path → untrusted (Codex records the real path).
  func testOnlyTheRealPathIsLookedUp() throws {
    let real = try folder()
    let given = real.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
    XCTAssertTrue(trusted(given, entry(real)))
    XCTAssertFalse(trusted(given, entry(given)), "the given name is not the real path")
  }

  /// ⟲ Byte for byte, as Codex compares paths: an entry in the other Unicode form of the folder's name
  /// (NFC vs NFD — Swift's `==` calls them equal) does not trust it.
  func testPathsCompareByteForByte() throws {
    let acute = String(String.UnicodeScalarView([Unicode.Scalar(0x00E9)!]))  // é, precomposed
    let decomposed = String(String.UnicodeScalarView([Unicode.Scalar(0x65)!, Unicode.Scalar(0x0301)!]))  // e + ◌́
    let named = try folder("-caf" + acute)
    let real = try XCTUnwrap(CodexProjectTrust.realPath(named))
    // The other form of the name as it is on disk, by scalars (`replacingOccurrences` would match either).
    let isComposed = real.unicodeScalars.contains(Unicode.Scalar(0x00E9)!)
    var scalars = String.UnicodeScalarView()
    for scalar in real.unicodeScalars {
      if isComposed, scalar == Unicode.Scalar(0x00E9)! {
        scalars.append(contentsOf: decomposed.unicodeScalars)
      } else if !isComposed, scalar == Unicode.Scalar(0x0301)! {
        scalars.removeLast()
        scalars.append(contentsOf: acute.unicodeScalars)
      } else {
        scalars.append(scalar)
      }
    }
    let twin = String(scalars)
    XCTAssertEqual(twin, real, "Swift calls the two forms equal")
    XCTAssertFalse(twin.utf8.elementsEqual(real.utf8), "but their bytes differ")
    XCTAssertFalse(trusted(named, entry(twin)))
    XCTAssertTrue(trusted(named, entry(real)))
  }

  /// Literal keys and values, spaces, comments and CRLF read as TOML reads them; an escaped quote is
  /// decoded.
  func testTheTOMLFormsOfAnEntry() throws {
    let plain = try folder()
    XCTAssertTrue(trusted(plain, "[ projects . '\(plain)' ]  # mine\r\n  trust_level='trusted' # yes\r\n"))
    let quoted = try folder(" say \"hi\"")
    let escaped = quoted.replacingOccurrences(of: "\"", with: "\\\"")
    XCTAssertTrue(trusted(quoted, "[projects.\"\(escaped)\"]\ntrust_level = \"trusted\"\n"))
  }

  /// ⟲ review-cxw S6: an entry's lines inside a multi-line string are text, not an entry; a multi-line
  /// array or inline table before a real entry does not hide it; anything left open is unreadable.
  func testOnlyTopLevelLinesAreEntries() throws {
    let app = try folder()
    for quote in ["\"\"\"", "'''"] {
      XCTAssertFalse(trusted(app, "notes = \(quote)\n\(entry(app))\(quote)\n"), quote)
      XCTAssertFalse(trusted(app, "notes = \(quote)\n\(entry(app))"), "\(quote) left open")
    }
    XCTAssertFalse(trusted(app, "notes = \"\"\"a \\\"\"\" b\n\(entry(app))\"\"\"\n"), "an escaped quote does not close it")
    XCTAssertTrue(trusted(app, "notes = \"\"\"x\"\"\"\"\n" + entry(app)), "two quotes before the closing three are text")
    XCTAssertTrue(trusted(app, "args = [\n  \"a\",\n  \"]\",\n]\n" + entry(app)))
    XCTAssertTrue(trusted(app, "env = {\n  A = \"1\",\n}\n" + entry(app)))
    XCTAssertFalse(trusted(app, "args = [\n  \"a\",\n" + entry(app)), "an array left open")
  }

  // MARK: C0b2 R7 — a worktree or a subfolder is trusted through the main repository root

  /// A repository at `<stem>-repo` with one commit, a subfolder `sub`, and a linked worktree at
  /// `<stem>-wt` (with its own `sub`). Real paths.
  private func repository() throws -> (repo: String, worktree: String) {
    let repo = try folder("-repo")
    let worktree = repo.replacingOccurrences(of: "-repo", with: "-wt")
    folders.append(worktree)
    try git(["init", "-q", "-b", "main"], in: repo)
    try FileManager.default.createDirectory(atPath: repo + "/sub", withIntermediateDirectories: false)
    try "x\n".write(toFile: repo + "/sub/a.txt", atomically: true, encoding: .utf8)
    try git(["add", "sub/a.txt"], in: repo)
    try git(["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "one"], in: repo)
    try git(["worktree", "add", "-q", worktree, "-b", "own"], in: repo)
    return (repo, worktree)
  }

  /// git with no ambient `GIT_*` (a checkout's hooks set `GIT_DIR`) and a scratch home.
  private func git(_ arguments: [String], in folder: String) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
    process.environment = ["PATH": "/usr/bin:/bin", "HOME": folder]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
  }

  /// ⟲ Only the main root is trusted: its worktree, the worktree's subfolder and the repository's
  /// subfolder run with no dialog on 0.161.0, so none is refused. A folder outside stays untrusted.
  func testAWorktreeAndASubfolderAreTrustedThroughTheMainRoot() throws {
    let (repo, worktree) = try repository()
    let config = entry(repo)
    XCTAssertEqual(CodexProjectTrust.mainRepositoryRoot(of: worktree), repo)
    XCTAssertEqual(CodexProjectTrust.mainRepositoryRoot(of: repo + "/sub"), repo)
    for path in [repo, repo + "/sub", worktree, worktree + "/sub"] {
      XCTAssertTrue(trusted(path, config), path)
    }
    XCTAssertFalse(trusted(try folder(), config), "outside the repository")
    XCTAssertFalse(trusted(worktree, entry(repo + "/sub")), "the root is the repository's top, not a subfolder")
  }

  // MARK: lane-cx3 (e) — the order Codex 0.161.0 reads entries in

  /// A `[projects."<path>"]` table with no `trust_level`.
  private func levelless(_ path: String) -> String {
    "[projects.\"\(path)\"]\nmodel = \"gpt-6-luna\"\n"
  }

  /// ⟲ The folder's own entry decides alone: Codex's trust dialog and its run's defaults both read it
  /// first. Its own "trusted" trusts a worktree or a subfolder whatever the root says (it was refused);
  /// its own other level, or its table with no level (the run's defaults: not trusted), refuses it.
  func testTheFoldersOwnEntryDecidesAlone() throws {
    let (repo, worktree) = try repository()
    for path in [worktree, worktree + "/sub", repo + "/sub"] {
      XCTAssertTrue(trusted(path, entry(path)), path)
      XCTAssertTrue(trusted(path, entry(repo, "untrusted") + entry(path)), "\(path): its own entry decides")
      XCTAssertFalse(trusted(path, entry(repo) + entry(path, "untrusted")), path)
      XCTAssertFalse(trusted(path, entry(repo) + levelless(path)), "\(path): its own table, no level")
      XCTAssertFalse(trusted(path, entry(repo, "untrusted")), path)
    }
  }

  /// ⟲ With no entry of its own, Codex's dialog reads the folder's project root next — the nearest folder
  /// above it holding `.git`: a linked worktree's top — before the main root. So an entry for any folder
  /// between the folder and its checkout's top that is not "trusted" refuses (a superset of the one Codex
  /// reads: fail closed); a table there with no level is skipped, as Codex skips it. The main root must
  /// still say "trusted": the run's defaults never read the project root.
  func testAnEntryBetweenTheFolderAndItsTopMustTrust() throws {
    let (repo, worktree) = try repository()
    let sub = worktree + "/sub"
    XCTAssertTrue(trusted(sub, entry(repo)), "the baseline")
    XCTAssertFalse(trusted(sub, entry(repo) + entry(worktree, "untrusted")), "the worktree's top")
    XCTAssertTrue(trusted(sub, entry(repo) + entry(worktree)))
    XCTAssertTrue(trusted(sub, entry(repo) + levelless(worktree)), "no level: skipped")
    XCTAssertFalse(trusted(sub, entry(worktree)), "no entry for the main root")
    try FileManager.default.createDirectory(atPath: repo + "/sub/deeper", withIntermediateDirectories: false)
    XCTAssertFalse(trusted(repo + "/sub/deeper", entry(repo) + entry(repo + "/sub", "untrusted")), "in between")
    let above = (repo as NSString).deletingLastPathComponent
    XCTAssertTrue(trusted(repo + "/sub", entry(repo) + entry(above, "untrusted")), "above the top: never Codex's project root")
  }

  /// ⟲ A config that names its own `project_root_markers` can make any folder above the folder its project
  /// root: then an entry for any of them that is not "trusted" refuses.
  func testOwnProjectRootMarkersWidenTheCheckToEveryFolderAbove() throws {
    let (repo, _) = try repository()
    let above = (repo as NSString).deletingLastPathComponent
    let config = entry(repo) + entry(above, "untrusted")
    XCTAssertTrue(trusted(repo + "/sub", config))
    XCTAssertFalse(trusted(repo + "/sub", "project_root_markers = [\".git\", \"package.json\"]\n" + config))
  }

  /// ⟲ A `projects` entry in a layout this reader does not read — a dotted key, an inline table, a
  /// `[projects]` table, a deeper table — leaves the whole config unread: the entry it skipped could be the
  /// one Codex reads first. So does a table written twice. A byte-order mark is no such thing.
  func testAProjectsEntryInAnotherLayoutLeavesTheConfigUnread() throws {
    let (repo, _) = try repository()
    let sub = repo + "/sub"
    XCTAssertTrue(trusted(sub, entry(repo)), "the baseline")
    for other in [
      "projects.\"\(sub)\".trust_level = \"untrusted\"\n",
      "projects = { \"\(sub)\" = { trust_level = \"untrusted\" } }\n",
      "[projects]\n\"\(sub)\" = { trust_level = \"untrusted\" }\n",
      "[projects.\"\(sub)\".extra]\nx = 1\n",
    ] {
      XCTAssertFalse(trusted(sub, other + entry(repo)), other)
    }
    // TOML forbids a table written twice, so Codex refuses the whole config: anywhere, not only the folder's.
    let elsewhere = "/private/tmp/codex-trust-elsewhere"
    XCTAssertFalse(trusted(sub, entry(repo) + entry(elsewhere) + entry(elsewhere)), "a table written twice")
    let mark = String(Unicode.Scalar(0xFEFF)!)
    XCTAssertTrue(trusted(sub, mark + entry(repo)), "a byte-order mark (UTF-8 decoding drops it)")
  }

  /// ⟲ The folder as given, when that is not its real path, never trusts it — and its entry, if not
  /// "trusted", refuses it (Codex reads a folder by its real path, then by its own spelling).
  func testAnEntryForTheGivenSpellingNeverTrustsButCanRefuse() throws {
    let (repo, _) = try repository()
    let given = repo.replacingOccurrences(of: "/private/tmp/", with: "/tmp/") + "/sub"
    XCTAssertTrue(trusted(given, entry(repo)))
    XCTAssertFalse(trusted(given, entry(repo) + entry(given, "untrusted")))
    XCTAssertFalse(trusted(given, entry(given)), "no entry for the real path or the root")
  }

  /// ⟲ A repository whose git directory lives elsewhere (`--separate-git-dir`): git's common directory is
  /// no `.git` folder, so no root is named and only the folder's own entry counts (fail closed).
  func testASeparateGitDirFailsClosed() throws {
    let work = try folder("-work")
    let gitDir = try folder("-gitdir")
    try FileManager.default.removeItem(atPath: gitDir)
    try git(["init", "-q", "--separate-git-dir", gitDir, "-b", "main"], in: work)
    try FileManager.default.createDirectory(atPath: work + "/sub", withIntermediateDirectories: false)
    XCTAssertNil(CodexProjectTrust.mainRepositoryRoot(of: work + "/sub"))
    let parent = (gitDir as NSString).deletingLastPathComponent
    XCTAssertFalse(trusted(work + "/sub", entry(work) + entry(parent)))
    XCTAssertTrue(trusted(work, entry(work)), "its own entry still counts")
  }

  /// ⟲ An ambient `GIT_DIR` (a git hook's environment) never points the lookup at another repository.
  func testAnAmbientGitDirDoesNotRedirectTheLookup() throws {
    let (repo, worktree) = try repository()
    let other = try folder("-other")
    try git(["init", "-q", "-b", "main"], in: other)
    setenv("GIT_DIR", other + "/.git", 1)
    defer { unsetenv("GIT_DIR") }
    XCTAssertEqual(CodexProjectTrust.mainRepositoryRoot(of: worktree), repo)
    XCTAssertFalse(trusted(worktree, entry(other)))
    XCTAssertTrue(trusted(worktree, entry(repo)))
  }

  /// A git that can't run names no root, and does not say "not a repository": only the folder's own entry
  /// counts, and the refusal keeps the usual words.
  func testAGitThatCannotRunNamesNoRoot() throws {
    let (repo, worktree) = try repository()
    let noGit = "/private/tmp/no-such-git-\(UUID().uuidString)"
    XCTAssertNil(CodexProjectTrust.mainRepositoryRoot(of: worktree, git: noGit))
    XCTAssertEqual(CodexProjectTrust.repositoryLookup(of: worktree, git: noGit), .unknown)
    XCTAssertEqual(
      CodexProjectTrust.refusal(
        folder: worktree, codexHome: home, read: { _ in Data(self.entry(repo).utf8) }, lookup: { _ in .unknown },
        isForcedConfig: { false }),
      CodexProjectTrust.notTrustedReason)
  }

  /// ⟲ Only git's own "not a git repository" (exit 128) is "not a repository": another failure — exit 1,
  /// or exit 128 for another reason (an unsafe owner, say) — is unknown, with the usual words.
  func testOnlyGitsOwnWordsMeanNotARepository() throws {
    let plain = try folder()
    let tools = try folder("-tools")
    let fakeGit = tools + "/git"
    try "#!/bin/sh\necho 'fatal: detected dubious ownership in repository' >&2\nexit 128\n"
      .write(toFile: fakeGit, atomically: true, encoding: .utf8)
    XCTAssertEqual(chmod(fakeGit, 0o755), 0)
    XCTAssertEqual(CodexProjectTrust.repositoryLookup(of: plain, git: fakeGit), .unknown)
    XCTAssertEqual(CodexProjectTrust.repositoryLookup(of: plain, git: "/usr/bin/false"), .unknown)
    // review-cx3 delta LOW: git stopped at a filesystem boundary — a repository may sit above it.
    let boundaryGit = tools + "/git-boundary"
    try "#!/bin/sh\necho 'fatal: not a git repository (or any parent up to mount point /Volumes/x)' >&2\nexit 128\n"
      .write(toFile: boundaryGit, atomically: true, encoding: .utf8)
    XCTAssertEqual(chmod(boundaryGit, 0o755), 0)
    XCTAssertEqual(CodexProjectTrust.repositoryLookup(of: plain, git: boundaryGit), .unknown)
    XCTAssertEqual(CodexProjectTrust.repositoryLookup(of: plain), .notARepository)
  }

  /// ⟲ review-cx3 S1: a folder in no git repository can't be fixed by opening it in Codex — 0.161.0 never
  /// asks there — so its refusal says what can: a git repository Codex trusts, or a trusted entry. A plain
  /// folder Codex's config lists as trusted still starts.
  func testAFolderInNoRepositoryIsRefusedWithWordsThatCanWork() async throws {
    let plain = try folder()
    XCTAssertEqual(CodexProjectTrust.repositoryLookup(of: plain), .notARepository)
    XCTAssertEqual(
      CodexProjectTrust.refusal(
        folder: plain, codexHome: home, read: { _ in nil }, lookup: { CodexProjectTrust.repositoryLookup(of: $0) },
        isForcedConfig: { false }),
      CodexProjectTrust.notARepositoryReason)
    XCTAssertNil(CodexProjectTrust.refusal(
      folder: plain, codexHome: home, read: { _ in Data(self.entry(plain).utf8) }, lookup: { CodexProjectTrust.repositoryLookup(of: $0) },
      isForcedConfig: { false }))
    let (repo, _) = try repository()
    XCTAssertEqual(
      CodexProjectTrust.refusal(
        folder: repo, codexHome: home, read: { _ in nil }, lookup: { CodexProjectTrust.repositoryLookup(of: $0) },
        isForcedConfig: { false }),
      CodexProjectTrust.notTrustedReason, "a repository: Codex asks, and its answer is saved")
  }

  /// ⟲ review-cx3 L1: a repository whose separate git dir happens to be named `.git` names no root — the
  /// folder holding that `.git` is not the repository's top — so trusting that folder trusts nothing.
  func testASeparateGitDirNamedDotGitNamesNoRoot() throws {
    let work = try folder("-work")
    let elsewhere = try folder("-elsewhere")
    try git(["init", "-q", "--separate-git-dir", elsewhere + "/.git", "-b", "main"], in: work)
    XCTAssertEqual(CodexProjectTrust.repositoryLookup(of: work), .unknown)
    XCTAssertFalse(trusted(work, entry(elsewhere)))
    XCTAssertTrue(trusted(work, entry(work)), "its own entry still counts")
  }

  /// ⟲ review-cx3 L2: the App's entry gives the same answers, and runs git on a thread of its own (a
  /// source pin: the thread can't be told apart from here).
  func testTheAppsEntryRunsGitOnItsOwnThread() async throws {
    let source = try String(
      contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/OrchestrationCore/CodexProjectTrust.swift"),
      encoding: .utf8)
    let start = try XCTUnwrap(source.range(of: "public static func refusal(folder: String, codexHome: String, usesProfile: Bool) async -> String? {"))
    let body = source[start.upperBound...].prefix { $0 != "}" }
    XCTAssertTrue(body.contains("await OwnThread.run {"), String(body))
    let (repo, worktree) = try repository()
    let home = try folder("-home")
    try Data(entry(repo).utf8).write(to: URL(fileURLWithPath: home + "/config.toml"))
    let trustedAnswer = await CodexProjectTrust.refusal(folder: worktree, codexHome: home, usesProfile: false)
    XCTAssertNil(trustedAnswer)
    let plain = try folder()
    let plainAnswer = await CodexProjectTrust.refusal(folder: plain, codexHome: home, usesProfile: false)
    XCTAssertEqual(plainAnswer, CodexProjectTrust.notARepositoryReason)
  }

  /// ⟲ Anything else is untrusted: another table's key, an array of tables, a deeper table, an unknown
  /// escape, an unclosed header, two levels for one folder, or the entry in a layout this reader does
  /// not read (fail closed: the launch is refused, never sent into the dialog).
  func testEverythingElseIsUntrusted() throws {
    let app = try folder()
    let level = "trust_level = \"trusted\"\n"
    XCTAssertFalse(trusted(app, "[mcp_servers.\"\(app)\"]\n" + level))
    XCTAssertFalse(trusted(app, "[[projects.\"\(app)\"]]\n" + level))
    XCTAssertFalse(trusted(app, "[projects.\"\(app)\".x]\n" + level))
    XCTAssertFalse(trusted(app, "[projects.\"\(app)\\q\"]\n" + level))
    XCTAssertFalse(trusted(app, "[projects.\"\(app)\"\n" + level))
    XCTAssertFalse(trusted(app, entry(app) + "trust_level = \"untrusted\"\n"))
    XCTAssertFalse(trusted(app, entry(app, "untrusted") + "trust_level = \"trusted\"\n"), "the second level never wins")
    XCTAssertFalse(trusted(app, "[projects]\n\"\(app)\" = { trust_level = \"trusted\" }\n"))
  }
}
