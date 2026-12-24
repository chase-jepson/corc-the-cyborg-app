import CommandOSShell
import Foundation
import PlaybookCore
import WorktreeCore
import XCTest

@testable import PlaybookRunner

/// PB2b issue 7 (plan §3.1, §3.10): the library scan, its linked-worktree dedupe, and what it changes
/// in state — real git, temp repositories.
final class PlaybookLibraryScanTests: XCTestCase {
  private var scratch: PB2bScratch!
  private let now = Date(timeIntervalSince1970: 1_790_000_000)

  override func setUpWithError() throws {
    scratch = try PB2bScratch()
  }

  override func tearDownWithError() throws {
    scratch?.remove()
  }

  private static func playbook(schedule: String = "weekly mon 08:00") -> String {
    "---\nrole: Reviewer\nschedule: \(schedule)\n---\nRead the code.\n"
  }

  private var scanner: PlaybookLibraryScanner {
    PlaybookLibraryScanner(launchEnvironment: ProcessLaunchEnvironment(base: PB2bScratch.environment))
  }

  private func canonical(_ url: URL) -> String { PathIdentity.canonical(url.path) }

  /// ⟲ A linked worktree of a listed repository (a `cos/` copy opened as a project) is listed
  /// read-only under the main worktree's keys — even when it comes first in recents — so one repo
  /// has one schedule.
  func testALinkedWorktreeOfAListedRepositoryIsReadOnly() async throws {
    let repo = try scratch.makeRepo(files: [".commandos/playbooks/security/PLAYBOOK.md": Self.playbook()])
    let copy = scratch.url("repo.worktrees/fix")
    try PB2bScratch.shell("git worktree add -q -b cos/fix '\(copy.path)'", in: repo)

    let scan = await scanner.scan(recents: [copy, repo])

    XCTAssertEqual(scan.projects.count, 2)
    let main = ProjectRepository(repository: canonical(repo), projectSubpath: "", isLinkedWorktree: false)
    XCTAssertEqual(scan.projects[1].place, .listed(main))
    let linked = ProjectRepository(repository: canonical(repo), projectSubpath: "", isLinkedWorktree: true)
    XCTAssertEqual(scan.projects[0].place, .copyOfListed(linked, listedFolder: URL(fileURLWithPath: canonical(repo), isDirectory: true)))
    XCTAssertEqual(scan.projects[0].playbooks.map(\.key), scan.projects[1].playbooks.map(\.key))

    let states = scan.applied(to: .empty, now: now)
    XCTAssertEqual(states.entries.map(\.key), [main.key(id: "security")])
  }

  /// The same folder twice (through a link) is one project.
  func testTheSameFolderThroughALinkIsOneProject() async throws {
    let repo = try scratch.makeRepo()
    let link = scratch.url("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo)

    let scan = await scanner.scan(recents: [repo, link])
    XCTAssertEqual(scan.projects.count, 1)
  }

  /// A linked worktree alone in recents is listed: it is the only one there.
  func testALinkedWorktreeAloneIsListed() async throws {
    let repo = try scratch.makeRepo()
    let copy = scratch.url("repo.worktrees/fix")
    try PB2bScratch.shell("git worktree add -q -b cos/fix '\(copy.path)'", in: repo)

    let scan = await scanner.scan(recents: [copy])
    guard case .listed(let repository) = scan.projects.first?.place else { return XCTFail("\(scan)") }
    XCTAssertTrue(repository.isLinkedWorktree)
    XCTAssertEqual(repository.repository, canonical(repo))
  }

  /// Git adds one line break to the path it prints. The folder's own, at the end of its name, must stay.
  func testAMainFolderWhoseNameEndsInALineBreakIsNotALinkedWorktree() async throws {
    let repo = scratch.url("repo\n")
    try FileManager.default.moveItem(at: try scratch.makeRepo(), to: repo)

    let scan = await scanner.scan(recents: [repo])
    guard case .listed(let repository) = scan.projects.first?.place else { return XCTFail("\(scan)") }
    XCTAssertFalse(repository.isLinkedWorktree)
  }

  /// A subfolder project keys by its path in the repository; a folder outside git is said so.
  func testSubfolderAndNonGitProjects() async throws {
    let repo = try scratch.makeRepo(files: ["App/.commandos/playbooks/docs/PLAYBOOK.md": Self.playbook()])
    let plain = scratch.url("plain")
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)

    let scan = await scanner.scan(recents: [repo.appendingPathComponent("App"), plain, scratch.url("gone")])

    XCTAssertEqual(scan.projects.count, 2, "a recent whose folder is gone is not scanned")
    XCTAssertEqual(scan.projects[0].playbooks.map(\.key), [
      PlaybookKey(repository: canonical(repo), projectSubpath: "App", id: "docs"),
    ])
    XCTAssertEqual(scan.projects[1].place, .notInGitRepository)
  }

  /// ⟲ A repository CommandOS can't copy says which kind it is: a bare repository (never "not in a
  /// Git repository"), a submodule, a checkout of a bare repository, one whose Git data is kept in
  /// another folder, or a folder that uses a bare repository through its `.git` file (review-nits L4).
  func testARepositoryCommandOSCantCopySaysWhichKind() async throws {
    let source = try scratch.makeRepo("source")
    let bare = scratch.url("bare.git")
    try PB2bScratch.shell("git clone -q --bare '\(source.path)' '\(bare.path)'", in: scratch.root)
    let checkout = scratch.url("bare-checkout")
    try PB2bScratch.shell("git worktree add -q '\(checkout.path)' main", in: bare)
    let superproject = try scratch.makeRepo("super")
    try PB2bScratch.shell("git -c protocol.file.allow=always submodule add -q '\(source.path)' sub", in: superproject)
    let separate = scratch.url("separate")
    try PB2bScratch.shell(
      "git init -q -b main --separate-git-dir='\(scratch.url("separate-data").path)' '\(separate.path)'",
      in: scratch.root)

    let project = scratch.url("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try PB2bScratch.shell("git clone -q --bare '\(source.path)' .bare && echo 'gitdir: ./.bare' > .git", in: project)

    let scan = await scanner.scan(
      recents: [bare, superproject.appendingPathComponent("sub"), checkout, separate, project])

    XCTAssertEqual(scan.projects.map(\.place), [
      .unsupportedRepository("This is a bare Git repository, with no checked-out files."),
      .unsupportedRepository("This folder is a Git submodule."),
      .unsupportedRepository("This folder is a checkout of a bare Git repository."),
      .unsupportedRepository("This repository keeps its Git data in another folder."),
      .unsupportedRepository("This folder uses a bare Git repository, and is not a checkout of it."),
    ])
  }

  /// Valid, invalid (bad id, bad header, no PLAYBOOK.md) and loose files.
  func testReadsEachPlaybookFolder() async throws {
    let repo = try scratch.makeRepo(files: [
      ".commandos/playbooks/good/PLAYBOOK.md": Self.playbook(),
      ".commandos/playbooks/bad-header/PLAYBOOK.md": "---\nrole: R\nschedule: hourly\n---\nx\n",
      ".commandos/playbooks/Bad_ID/PLAYBOOK.md": Self.playbook(),
      ".commandos/playbooks/empty/notes.md": "x",
      ".commandos/playbooks/README.md": "loose file",
    ])

    let scan = await scanner.scan(recents: [repo])
    let results = Dictionary(uniqueKeysWithValues: (scan.projects.first?.playbooks ?? []).map { ($0.key.id, $0.result) })

    XCTAssertEqual(Set(results.keys), ["good", "bad-header", "Bad_ID", "empty"])
    guard case .valid = results["good"] else { return XCTFail("\(String(describing: results["good"]))") }
    for id in ["bad-header", "Bad_ID", "empty"] {
      guard case .invalid = results[id] else { return XCTFail("\(id): \(String(describing: results[id]))") }
    }
  }

  /// A `.commandos` link is never listed through.
  func testALinkedPlaybooksFolderIsUnreadable() async throws {
    let repo = try scratch.makeRepo()
    let outside = scratch.url("outside/playbooks/x")
    try scratch.write(Self.playbook(), to: outside.appendingPathComponent("PLAYBOOK.md"))
    try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent(".commandos"), withDestinationURL: scratch.url("outside"))

    let scan = await scanner.scan(recents: [repo])
    XCTAssertEqual(scan.projects.first?.playbooks, [])
    XCTAssertNotNil(scan.projects.first?.unreadable)
  }

  // MARK: State changes (state only, §3.10)

  /// New → Off; gone → Missing; spend lines changed on an On playbook → Needs review; projects the
  /// scan did not read are left alone.
  func testTheScanChangesStateOnly() async throws {
    let repo = try scratch.makeRepo(files: [
      ".commandos/playbooks/new/PLAYBOOK.md": Self.playbook(),
      ".commandos/playbooks/changed/PLAYBOOK.md": Self.playbook(schedule: "daily 09:00"),
    ])
    let base = canonical(repo)
    let changed = PlaybookKey(repository: base, projectSubpath: "", id: "changed")
    let gone = PlaybookKey(repository: base, projectSubpath: "", id: "gone")
    let elsewhere = PlaybookKey(repository: "/private/tmp/commandos-test/other", projectSubpath: "", id: "x")
    let before = PlaybookStates()
      .setting(PlaybookRecord.discovered.turningOn(now: now, spendHash: "old"), for: changed)
      .setting(PlaybookRecord(mode: .on, watermark: now), for: gone)
      .setting(PlaybookRecord(mode: .on, watermark: now), for: elsewhere)

    let after = await scanner.scan(recents: [repo]).applied(to: before, now: now)

    XCTAssertEqual(after.record(for: PlaybookKey(repository: base, projectSubpath: "", id: "new")), .discovered)
    XCTAssertEqual(after.record(for: changed)?.mode, .needsReview)
    XCTAssertEqual(after.record(for: gone)?.isMissing, true)
    XCTAssertEqual(after.record(for: elsewhere), before.record(for: elsewhere))
  }

  /// A copy of a listed project, or an unreadable playbooks folder, never marks anything Missing.
  func testAnUnreadableFolderNeverMarksPlaybooksMissing() {
    let key = PlaybookKey(repository: "/private/tmp/commandos-test/repo", projectSubpath: "", id: "x")
    let before = PlaybookStates().setting(PlaybookRecord(mode: .on), for: key)
    let place = ProjectRepository(repository: key.repository, projectSubpath: "", isLinkedWorktree: false)
    let scan = PlaybookLibraryScan(projects: [
      ScannedProject(
        folder: URL(fileURLWithPath: key.repository), place: .listed(place), playbooks: [], unreadable: "it can't be read"),
      ScannedProject(
        folder: URL(fileURLWithPath: "/private/tmp/commandos-test/copy"),
        place: .copyOfListed(place, listedFolder: URL(fileURLWithPath: key.repository)), playbooks: [], unreadable: nil),
    ])

    XCTAssertEqual(scan.applied(to: before, now: now), before)
  }
}
