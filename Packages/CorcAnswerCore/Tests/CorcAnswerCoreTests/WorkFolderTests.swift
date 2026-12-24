import Darwin
import Foundation
import XCTest

@testable import CorcAnswerCore

/// Item 6 (plan §4.5): the work folder is `<data folder>/corc/work`, made empty with mode 0700, and is
/// refused inside an open project, at HOME or outside the data folder (checked by its real path).
final class WorkFolderTests: XCTestCase {
  private var scratch: CorcScratch!

  override func setUpWithError() throws {
    scratch = try CorcScratch()
  }

  override func tearDownWithError() throws {
    scratch.finish()
  }

  private func places(data: URL? = nil, home: URL? = nil, projects: [URL]? = nil) -> CorcPlaces {
    CorcPlaces(
      dataFolder: data ?? scratch.url("data"), homeFolder: home ?? scratch.url("home"),
      openProjectFolders: projects ?? [scratch.url("projects/secret-repo-7f3a")], defaultClaudeConfigHome: nil,
      baseEnvironment: [:])
  }

  private func problem(_ places: CorcPlaces) -> CorcWorkFolder.Problem? {
    do {
      _ = try CorcWorkFolder.prepare(places)
      return nil
    } catch {
      return error
    }
  }

  /// Made on first use, empty, 0700; the report file goes beside it, not in it.
  func testTheWorkFolderIsMadeEmptyAndPrivate() throws {
    let prepared = try CorcWorkFolder.prepare(places())

    XCTAssertEqual(prepared.work.path, scratch.work)
    XCTAssertEqual(prepared.reportFile.path, scratch.url("data/corc/reply/agent-report.txt").path)
    var info = stat()
    XCTAssertEqual(stat(scratch.work, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o700)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch.work), [])
    XCTAssertNoThrow(try CorcWorkFolder.prepare(places()), "a second call finds it as it was left")
  }

  /// ⟲ A data folder inside an open project puts the work folder in it: refused. So is a project
  /// inside the work folder.
  func testInsideAnOpenProjectIsRefused() throws {
    let project = scratch.url("projects/secret-repo-7f3a")
    let data = project.appendingPathComponent(".corc-data", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    XCTAssertEqual(problem(places(data: data, projects: [project])), .inAProject)

    let around = scratch.url("data/corc/work/inner")
    XCTAssertEqual(problem(places(projects: [around])), .inAProject)
  }

  /// ⟲ A work folder that is HOME is refused (here HOME is `<data>/corc/work` itself).
  func testAtHomeIsRefused() throws {
    let home = scratch.url("data/corc/work")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    XCTAssertEqual(problem(places(home: home, projects: [])), .atHome)
  }

  /// ⟲ A work folder whose real path is not `<data>/corc/work` is refused: here `corc` is a link to
  /// another folder inside the data folder (the report folder's own check passes there), and a link to
  /// a folder outside it.
  func testOutsideTheDataFolderIsRefused() throws {
    let inside = scratch.url("data/other")
    try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: scratch.url("data/corc"), withDestinationURL: inside)
    XCTAssertEqual(problem(places()), .outsideTheDataFolder)

    try FileManager.default.removeItem(at: scratch.url("data/corc"))
    let elsewhere = scratch.url("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: scratch.url("data/corc"), withDestinationURL: elsewhere)
    XCTAssertEqual(problem(places()), .outsideTheDataFolder)
  }

  /// ⟲ A `work` that is a link (even to an empty folder inside the data folder) is not Corc's folder.
  func testAWorkLinkIsRefused() throws {
    let inside = scratch.url("data/other")
    try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: scratch.url("data/corc"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: scratch.url("data/corc/work"), withDestinationURL: inside)
    XCTAssertEqual(problem(places()), .notOurFolder)
  }

  /// ⟲ Review MUST-1: a `.git` in any folder above the work folder (here the scratch root, above the data
  /// folder) refuses — a folder or a worktree's `.git` file alike.
  func testAGitRepositoryAboveIsRefused() throws {
    try FileManager.default.createDirectory(at: scratch.url(".git"), withIntermediateDirectories: true)
    XCTAssertEqual(problem(places()), .insideAGitRepository)
    try FileManager.default.removeItem(at: scratch.url(".git"))
    try Data("gitdir: /private/tmp/elsewhere\n".utf8).write(to: scratch.url("data/.git"))
    XCTAssertEqual(problem(places()), .insideAGitRepository)
    try FileManager.default.removeItem(at: scratch.url("data/.git"))
    XCTAssertNil(problem(places()))
    XCTAssertNil(CorcWorkFolder.gitEntry(atOrAbove: scratch.work))
    XCTAssertEqual(CorcWorkFolder.gitEntry(atOrAbove: "/"), FileManager.default.fileExists(atPath: "/.git") ? "/" : nil)
  }

  /// Review MUST-1, end to end: inside a repository no CLI starts and the question fails.
  func testInsideARepositoryNoCallStarts() async throws {
    try FileManager.default.createDirectory(at: scratch.url(".git"), withIntermediateDirectories: true)
    let claude = try scratch.fakeClaude(try CorcFixtures.claudeAnswer("LEAK\nHelp: git"))
    let answer = await CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests).answer(
      CorcQuestion("how do i commit")!, accounts: [scratch.claudeAccount(claude)], counts: CorcFixtures.counts,
      places: scratch.places, control: .init())
    guard case .failed = answer else { return XCTFail("\(answer)") }
    XCTAssertTrue(scratch.calls.isEmpty)
  }

  /// ⟲ The report folder beside it is checked the same way: a link out of the data folder, or into the
  /// work folder, is refused (Codex writes the report from its own process).
  func testAReplyFolderLinkIsRefused() throws {
    let elsewhere = scratch.url("elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: scratch.url("data/corc/work"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: scratch.url("data/corc/reply"), withDestinationURL: elsewhere)
    XCTAssertEqual(problem(places()), .outsideTheDataFolder)

    try FileManager.default.removeItem(at: scratch.url("data/corc/reply"))
    try FileManager.default.createSymbolicLink(at: scratch.url("data/corc/reply"), withDestinationURL: scratch.url("data/corc/work"))
    XCTAssertEqual(problem(places()), .outsideTheDataFolder)
  }

  /// ⟲ Review SHOULD-1: whatever is left in the work folder (a Finder `.DS_Store`, a link to a file
  /// outside) is cleared before the next call, which then runs in an empty folder; the link's target
  /// is untouched, and no `stale-*` folder stays behind.
  func testALeftoverIsClearedAndTheCallRunsInAnEmptyFolder() async throws {
    let work = scratch.url("data/corc/work")
    try FileManager.default.createDirectory(at: work.appendingPathComponent("sub"), withIntermediateDirectories: true)
    try Data("finder".utf8).write(to: work.appendingPathComponent(".DS_Store"))
    let outside = scratch.url("outside.txt")
    try Data("KEEP ME".utf8).write(to: outside)
    try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("link"), withDestinationURL: outside)
    try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("sub/up"), withDestinationURL: scratch.root)
    let claude = try scratch.fakeClaude(
      try CorcFixtures.claudeAnswer("ok\nHelp: sessions"), after: "ls -A > '\(scratch.root.path)/listing.txt'")
    let answer = await CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests).answer(
      CorcQuestion("how do i commit")!, accounts: [scratch.claudeAccount(claude)], counts: CorcFixtures.counts,
      places: scratch.places, control: .init())

    guard case .answered = answer else { return XCTFail("\(answer)") }
    XCTAssertEqual(scratch.text("cwd.txt").trimmingCharacters(in: .newlines), scratch.work)
    XCTAssertEqual(scratch.text("listing.txt"), "", "the call's folder was not empty")
    XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "KEEP ME")
    XCTAssertTrue(scratch.exists("data"), "the clean-up followed a link")
    let corc = try FileManager.default.contentsOfDirectory(atPath: scratch.url("data/corc").path).sorted()
    XCTAssertEqual(corc, ["reply", "work"])
    var info = stat()
    XCTAssertEqual(stat(scratch.work, &info), 0)
    XCTAssertEqual(info.st_mode & 0o777, 0o700)
  }

  /// A data folder that is missing or relative is refused.
  func testAnUnusableDataFolderIsRefused() {
    XCTAssertEqual(problem(places(data: scratch.url("missing"))), .dataFolderUnusable)
    XCTAssertEqual(problem(places(data: URL(string: "https://example.com/data")!)), .dataFolderUnusable)
  }

  /// A failed check fails the question (no call): the engine answers with the failure words.
  func testARefusedFolderFailsTheQuestion() async throws {
    try FileManager.default.createDirectory(at: scratch.url("data/other"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: scratch.url("data/corc"), withDestinationURL: scratch.url("data/other"))
    let claude = try scratch.fakeClaude([])
    let answer = await CorcAnswerEngine.test(help: CorcTestHelp.help, fence: .refusingForTests).answer(
      CorcQuestion("how do i commit")!, accounts: [scratch.claudeAccount(claude)], counts: CorcFixtures.counts,
      places: scratch.places, control: .init())
    guard case .failed = answer else { return XCTFail("\(answer)") }
    XCTAssertTrue(scratch.calls.isEmpty)
  }
}
