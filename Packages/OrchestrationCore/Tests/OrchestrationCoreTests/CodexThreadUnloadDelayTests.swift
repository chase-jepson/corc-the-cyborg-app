import Foundation
import XCTest
@testable import OrchestrationCore

/// review-cx4 (cx6 delta, a Codex-writes flag blocker): Codex 0.161.0 closes an idle, unwatched thread's
/// rollout `thread_unload_delay_secs` after — 60 s by default, at once for 0. The rollout finder's record
/// of what was open needs that delay to be at least its longest look gap, so it reads the account's
/// `config.toml`: only a top-level key counts, and anything it can't read for sure is nil (fail closed).
final class CodexThreadUnloadDelayTests: XCTestCase {
  private var folders: [String] = []

  override func tearDown() {
    for folder in folders.reversed() { try? FileManager.default.removeItem(atPath: folder) }
    folders = []
    super.tearDown()
  }

  /// A new CODEX_HOME under /private/tmp, with `config` as its `config.toml` when given.
  private func home(_ config: Data?) throws -> String {
    let path = "/private/tmp/codex-unload-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    folders.append(path)
    if let config { try config.write(to: URL(fileURLWithPath: path + "/config.toml")) }
    return path
  }

  private func seconds(_ text: String) -> UInt64? {
    CodexThreadUnloadDelay.seconds(inConfig: text)
  }

  /// ⟲ The top-level key, in each spelling TOML gives it; with none, Codex's 60 s.
  func testTheTopLevelKeyIsRead() {
    XCTAssertEqual(seconds(""), 60, "no key: Codex's default")
    XCTAssertEqual(seconds("model = \"gpt-6-luna\"\n"), 60)
    XCTAssertEqual(seconds("thread_unload_delay_secs = 0\n"), 0, "zero unloads at once")
    XCTAssertEqual(seconds("model = \"m\"\nthread_unload_delay_secs = 5 # short\n[tui]\nx = 1\n"), 5)
    XCTAssertEqual(seconds("  thread_unload_delay_secs=90"), 90, "no line end, no spaces")
    XCTAssertEqual(seconds("\"thread_unload_delay_secs\" = 30\n"), 30, "a quoted key")
    XCTAssertEqual(seconds("'thread_unload_delay_secs' = 31\r\n"), 31, "a literal key, CRLF")
    XCTAssertEqual(seconds("\"thread_unload_delay\\u005Fsecs\" = 32\n"), 32, "an escape the reader decodes")
    XCTAssertEqual(seconds("thread_unload_delay_secs = 1_000\n"), 1_000)
    XCTAssertEqual(seconds("thread_unload_delay_secs = +7\n"), 7)
  }

  /// ⟲ Only the top level: a key under a table, or a line inside a multi-line string, is not it.
  func testOnlyATopLevelLineCounts() {
    XCTAssertEqual(seconds("[projects.\"/private/tmp/a\"]\nthread_unload_delay_secs = 0\n"), 60, "a table's key")
    XCTAssertEqual(seconds("notes = \"\"\"\nthread_unload_delay_secs = 0\n\"\"\"\n"), 60, "inside a string")
    XCTAssertEqual(seconds("list = [\n  1,\n]\nthread_unload_delay_secs = 2\n"), 2, "after a multi-line array")
  }

  /// ⟲ Anything it can't read for sure is nil: a value Codex refuses or this reader doesn't parse, the key
  /// twice or as a table, a top-level key it can't decode, a config it can't follow.
  func testAValueItCannotReadIsNil() {
    for value in ["\"60\"", "-1", "1.5", "0x10", "0o7", "0b1", "007", "1__0", "_1", "1_", "", "true", "60 60",
      "99999999999999999999999"]
    {
      XCTAssertNil(seconds("thread_unload_delay_secs = \(value)\n"), value)
    }
    XCTAssertNil(seconds("thread_unload_delay_secs = 60\nthread_unload_delay_secs = 60\n"), "twice")
    XCTAssertNil(seconds("thread_unload_delay_secs.x = 1\n"), "a dotted key under it")
    XCTAssertNil(seconds("\"thread_unload_delay\\x5Fsecs\" = 0\n"), "a key with an escape it does not decode")
    XCTAssertNil(seconds("model = \"open\n"), "a string left open")
  }

  /// ⟲ The account's file: none is Codex's default; one that can't be read as text is nil.
  func testTheAccountsConfigFile() throws {
    XCTAssertEqual(CodexThreadUnloadDelay.seconds(codexHome: try home(nil)), 60, "no config.toml")
    XCTAssertEqual(CodexThreadUnloadDelay.seconds(codexHome: try home(Data("thread_unload_delay_secs = 3\n".utf8))), 3)
    XCTAssertNil(CodexThreadUnloadDelay.seconds(codexHome: try home(Data([0xFF, 0xFE, 0x00]))), "not UTF-8")
    let unreadable = try home(nil)
    try FileManager.default.createDirectory(atPath: unreadable + "/config.toml", withIntermediateDirectories: false)
    XCTAssertNil(CodexThreadUnloadDelay.seconds(codexHome: unreadable), "there, but not readable as a file")
  }

  // MARK: lane-cx7 — a project's `.codex/config.toml` layers

  /// A new folder under /private/tmp for one test's tree; its real path.
  private func root() throws -> String {
    let path = try home(nil)
    return try XCTUnwrap(CodexProjectTrust.realPath(path))
  }

  /// ⟲ lane-cx8: one look reads a config file once and answers both questions from those bytes.
  func testOneReadAnswersBothKeys() {
    var reads = 0
    let bytes = Data("thread_unload_delay_secs = 7\nproject_root_markers = [\".hg\"]\n".utf8)
    let reading = CodexThreadUnloadDelay.reading(
      configAt: "/private/tmp/x/config.toml", read: { _ in reads += 1; return bytes })
    XCTAssertEqual(reading, CodexThreadUnloadDelay.Reading(seconds: 7, namesRootMarkers: true))
    XCTAssertEqual(reads, 1)
  }

  /// `<folder>/.codex/config.toml` holding `text`; the folders on the way are made.
  private func layer(_ folder: String, _ text: String) throws {
    try FileManager.default.createDirectory(atPath: folder + "/.codex", withIntermediateDirectories: true)
    try Data(text.utf8).write(to: URL(fileURLWithPath: folder + "/.codex/config.toml"))
  }

  /// A git checkout's `.git` folder in `folder`, with a `HEAD` in it unless `head` is false.
  private func gitFolder(_ folder: String, head: Bool = true) throws {
    try FileManager.default.createDirectory(atPath: folder + "/.git", withIntermediateDirectories: true)
    if head { try Data("ref: refs/heads/main\n".utf8).write(to: URL(fileURLWithPath: folder + "/.git/HEAD")) }
  }

  private func folder(_ path: String) throws -> String {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
  }

  private func delay(_ folder: String, configs: [String] = []) -> UInt64? {
    CodexThreadUnloadDelay.projectSeconds(folder: folder, configs: configs)
  }

  /// ⟲ Codex 0.161.0 loads `.codex/config.toml` from the folder it starts in up to its project root, the
  /// nearest folder at or above it that holds `.git` (codex-rs/config/src/loader/mod.rs:1502-1538,
  /// 1604-1700; lane-cx7 probe). Every one counts, trusted or not (no config here trusts any), and the
  /// shortest wins; a folder above the root is none of them.
  func testTheLayersFromTheFolderUpToItsRepositoryTopCount() throws {
    let top = try root()
    try layer(top + "/outer", "thread_unload_delay_secs = 1\n")
    try gitFolder(top + "/outer/repo")
    try layer(top + "/outer/repo", "thread_unload_delay_secs = 40\n")
    try layer(top + "/outer/repo/a", "model = \"m\"\nthread_unload_delay_secs = 30\n")
    let start = try folder(top + "/outer/repo/a/b")
    XCTAssertEqual(delay(start), 30, "a folder above the start, below the root")
    try layer(top + "/outer/repo", "thread_unload_delay_secs = 5\n")
    XCTAssertEqual(delay(start), 5, "the root itself")
    XCTAssertEqual(delay(top + "/outer/repo"), 5, "started at the root")
    try layer(start, "thread_unload_delay_secs = 4\n")
    XCTAssertEqual(delay(start), 4, "the start itself")
    XCTAssertEqual(delay(try folder(top + "/outer/repo/c")), 5, "a layer beside the start is none of them")
  }

  /// ⟲ A `.git` folder with no `HEAD` in it is no project root: Codex walks on up.
  func testAGitFolderWithoutHEADIsNoProjectRoot() throws {
    let top = try root()
    try gitFolder(top + "/repo")
    try layer(top + "/repo", "thread_unload_delay_secs = 5\n")
    try gitFolder(top + "/repo/a", head: false)
    XCTAssertEqual(delay(try folder(top + "/repo/a/b")), 5)
  }

  /// ⟲ A linked worktree's `.git` is a file: its own top is the project root, so nothing above it counts
  /// (Codex takes only `hooks` from its main checkout's layers, loader/mod.rs:1790-1806).
  func testALinkedWorktreeStopsAtItsOwnTop() throws {
    let top = try root()
    try layer(top, "thread_unload_delay_secs = 1\n")
    try gitFolder(top + "/main")
    try layer(top + "/main", "thread_unload_delay_secs = 2\n")
    try layer(top + "/wt", "thread_unload_delay_secs = 20\n")
    try Data("gitdir: \(top)/main/.git/worktrees/wt\n".utf8).write(to: URL(fileURLWithPath: top + "/wt/.git"))
    XCTAssertEqual(delay(try folder(top + "/wt/sub")), 20)
  }

  /// ⟲ In no repository the start is its own project root: only its layer counts.
  func testAFolderInNoRepositoryReadsOnlyItsOwnLayer() throws {
    let top = try root()
    try layer(top, "thread_unload_delay_secs = 1\n")
    let start = try folder(top + "/x")
    XCTAssertEqual(delay(start), 60, "no layer of its own")
    try layer(start, "thread_unload_delay_secs = 50\n")
    XCTAssertEqual(delay(start), 50)
  }

  /// ⟲ A config that names its own `project_root_markers` can put the root anywhere up: every folder to
  /// "/" counts (fail closed). One that can't be read counts as naming them.
  func testAConfigThatNamesRootMarkersReadsEveryFolderUp() throws {
    let top = try root()
    try layer(top, "thread_unload_delay_secs = 1\n")
    try gitFolder(top + "/repo")
    let start = try folder(top + "/repo/a")
    let plain = try home(Data("model = \"m\"\n".utf8)) + "/config.toml"
    let markers = try home(Data("project_root_markers = [\".hg\"]\n".utf8)) + "/config.toml"
    let unreadable = try home(Data([0xFF, 0xFE])) + "/config.toml"
    XCTAssertEqual(delay(start, configs: [plain, plain + ".none"]), 60, "the default marker")
    XCTAssertEqual(delay(start, configs: [plain, markers]), 1, "named in one of them")
    XCTAssertEqual(delay(start, configs: [unreadable]), 1, "one it can't read")
  }

  /// ⟲ A layer it can't read for sure, or a start folder that isn't there, is nil (fail closed).
  func testALayerItCannotReadIsNil() throws {
    let top = try root()
    try layer(top + "/value", "thread_unload_delay_secs = \"5\"\n")
    XCTAssertNil(delay(top + "/value"), "a value it can't read")
    try FileManager.default.createDirectory(atPath: top + "/bytes/.codex", withIntermediateDirectories: true)
    try Data([0xFF, 0xFE]).write(to: URL(fileURLWithPath: top + "/bytes/.codex/config.toml"))
    XCTAssertNil(delay(top + "/bytes"), "not UTF-8")
    try FileManager.default.createDirectory(atPath: top + "/folder/.codex/config.toml", withIntermediateDirectories: true)
    XCTAssertNil(delay(top + "/folder"), "a folder where the file goes")
    try layer(top + "/locked", "thread_unload_delay_secs = 60\n")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: top + "/locked/.codex/config.toml")
    XCTAssertNil(delay(top + "/locked"), "a file it may not read")
    try layer(top + "/shut", "thread_unload_delay_secs = 60\n")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: top + "/shut/.codex")
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: top + "/shut/.codex") }
    XCTAssertNil(delay(top + "/shut"), "a .codex folder it may not look in")
    XCTAssertNil(delay(top + "/gone"), "no start folder")
  }

  /// ⟲ The look reads every layer every few seconds, so a layer is read only up to
  /// `CodexMCPServerCheck.maximumConfigBytes`: a larger one is nil (fail closed), never read through.
  func testALayerPastTheSizeCapIsNil() throws {
    let top = try root()
    let line = "# \(String(repeating: "x", count: 1021))\n"
    let atCap = String(repeating: line, count: CodexMCPServerCheck.maximumConfigBytes / line.utf8.count)
    try layer(top + "/at", atCap)
    XCTAssertEqual(delay(top + "/at"), 60, "at the cap")
    try layer(top + "/past", atCap + line)
    XCTAssertNil(delay(top + "/past"), "past the cap")
  }

  /// ⟲ review-cx7 LOW-2: the walk stops after 256 folders. One cut short before "/" or a project root may
  /// miss the root's layers, so it is nil (fail closed).
  func testAWalkCutShortIsNil() throws {
    let top = try root()
    try gitFolder(top)
    try layer(top, "thread_unload_delay_secs = 1\n")
    let deep = top + String(repeating: "/d", count: 260)
    try FileManager.default.createDirectory(atPath: deep, withIntermediateDirectories: true)
    XCTAssertEqual(delay(top + String(repeating: "/d", count: 200)), 1, "a root within the walk")
    XCTAssertNil(delay(deep), "the root is past the cut")
    let markers = try home(Data("project_root_markers = [\".hg\"]\n".utf8)) + "/config.toml"
    XCTAssertNil(delay(deep, configs: [markers]), "a walk to \"/\" cut short")
  }
}
