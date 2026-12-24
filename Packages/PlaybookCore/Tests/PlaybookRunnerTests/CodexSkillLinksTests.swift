import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// PP9 D3 (defense in depth): Codex's own process, outside Seatbelt, loads skills from `.codex/` and
/// `.agents/` and follows a linked skill folder out of the copy. Before a Codex audit starts, every
/// link under a `.codex` or `.agents` folder of the copy must resolve inside the copy. Real folders
/// and links, built at test time.
final class CodexSkillLinksTests: XCTestCase {
  private var scratch: URL!
  /// The copy as `realpath` spells it, as `CodexAuditCommand.make` hands it over.
  private var copy: String!
  private var outside: String!

  override func setUpWithError() throws {
    let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-skill-links-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    scratch = URL(fileURLWithPath: try XCTUnwrap(AuditCommandBuilder.realPath(base.path)), isDirectory: true)
    copy = scratch.appendingPathComponent("repo.worktrees/copy").path
    outside = scratch.appendingPathComponent("outside").path
    try folder(".")
    try skill(in: outside + "/skill")
    try Data("---\nname: lone\ndescription: outside\n---\n".utf8).write(to: URL(fileURLWithPath: outside + "/lone.md"))
    try Data("gitdir: elsewhere\n".utf8).write(to: URL(fileURLWithPath: copy + "/.git"))
  }

  override func tearDownWithError() throws {
    if let locked = FileManager.default.enumerator(atPath: scratch.path) {
      for case let path as String in locked {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.appendingPathComponent(path).path)
      }
    }
    try? FileManager.default.removeItem(at: scratch)
  }

  private func folder(_ relative: String) throws {
    try FileManager.default.createDirectory(atPath: copy + "/" + relative, withIntermediateDirectories: true)
  }

  private func skill(in path: String) throws {
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    try Data("---\nname: s\ndescription: d\n---\nbody\n".utf8).write(to: URL(fileURLWithPath: path + "/SKILL.md"))
  }

  /// A link at `relative` in the copy, with `target` as its text (absolute or relative).
  private func link(_ relative: String, to target: String) throws {
    let path = copy + "/" + relative
    try FileManager.default.createDirectory(
      atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
  }

  private func problem() -> AuditCommandError? {
    CodexSkillLinks.problem(copy: copy)
  }

  /// Skills that live in the copy pass: regular ones in either folder at any depth, links that stay
  /// in the copy, and — out of scope — a link that leaves the copy from somewhere else.
  func testACopyWhoseSkillsStayInsideIt() throws {
    try skill(in: copy + "/.codex/skills/a")
    try skill(in: copy + "/.agents/skills/b")
    try skill(in: copy + "/app/.agents/skills/c")
    try skill(in: copy + "/docs/shared")
    try link(".agents/skills/shared", to: "../../docs/shared")
    try link(".codex/skills/same", to: copy + "/.agents/skills/b")
    try link("escape-link.txt", to: outside + "/lone.md")
    try link("docs/escape-dir", to: outside + "/skill")

    XCTAssertNil(problem())
  }

  /// ⟲ A linked skill folder that leaves the copy refuses the run, in either folder, at any depth.
  func testALinkedSkillFolderThatLeavesTheCopyRefuses() throws {
    for relative in [
      ".agents/skills/x", ".codex/skills/x", "app/.agents/skills/x", "app/.codex/skills/x", ".agents/skills/group/x",
    ] {
      try link(relative, to: outside + "/skill")
      XCTAssertEqual(problem(), .skillLinkLeavesCopy(relative), relative)
      try FileManager.default.removeItem(atPath: copy + "/" + relative)
    }
    XCTAssertNil(problem())
  }

  /// ⟲ A linked SKILL.md (Codex does not follow one today), a linked skills root, or a linked
  /// `.agents` or `.codex` folder that leaves the copy refuses the run too.
  func testAnyOtherLinkThatLeavesTheCopyRefuses() throws {
    let away: String = outside
    let cases = [
      (".codex/skills/f/SKILL.md", away + "/lone.md"), (".agents/skills", away), (".codex", away), ("app/.agents", away),
    ]
    for (relative, target) in cases {
      try link(relative, to: target)
      XCTAssertEqual(problem(), .skillLinkLeavesCopy(relative), relative)
      let top = String(relative.prefix { $0 != "/" })
      try FileManager.default.removeItem(atPath: copy + "/" + top)
    }
    XCTAssertNil(problem())
  }

  /// ⟲ A FILE named `.codex` or `.agents` holds no skills: it is no problem, and it hides nothing
  /// after it (the copy's `.git` is a file too).
  func testAFileNamedLikeTheFoldersIsNoProblem() throws {
    try folder("lib")
    try Data("x".utf8).write(to: URL(fileURLWithPath: copy + "/lib/.codex"))
    try Data("x".utf8).write(to: URL(fileURLWithPath: copy + "/.agents"))
    XCTAssertNil(problem())

    try link("lib/sub/.codex/skills/x", to: outside + "/skill")
    XCTAssertEqual(problem(), .skillLinkLeavesCopy("lib/sub/.codex/skills/x"))
  }

  /// ⟲ A folder next to the copy whose name starts with the copy's is still outside it.
  func testAFolderNamedLikeTheCopyIsOutsideIt() throws {
    let sibling = copy + "-other/skill"
    try skill(in: sibling)
    try link(".agents/skills/x", to: sibling)
    XCTAssertEqual(problem(), .skillLinkLeavesCopy(".agents/skills/x"))
  }

  /// ⟲ The folder names match in any case, as they do on the Mac's disk.
  func testTheFolderNamesMatchInAnyCase() throws {
    for relative in [".Agents/skills/x", ".CODEX/skills/x"] {
      try link(relative, to: outside + "/skill")
      XCTAssertEqual(problem(), .skillLinkLeavesCopy(relative), relative)
      try FileManager.default.removeItem(atPath: copy + "/" + relative)
    }
  }

  /// Whether the disk under the scratch folder finds a name in another letter case (the Mac default).
  private func diskIgnoresCase() throws -> Bool {
    let probe = scratch.appendingPathComponent("CaseProbe")
    try Data().write(to: probe)
    return FileManager.default.fileExists(atPath: scratch.appendingPathComponent("caseprobe").path)
  }

  /// ⟲ Review MED-1: the Mac's disk finds `.agents` under other spellings (any letter case, and
  /// `ſ`, U+017F long s, for `s`), and Codex loads skills from them. The check asks the disk for
  /// `.codex` and `.agents` the way Codex does, so each such folder is checked, at any depth.
  func testEveryFolderTheDiskFindsUnderTheNamesIsChecked() throws {
    try XCTSkipUnless(try diskIgnoresCase(), "a case-sensitive disk finds only the exact names")
    for relative in [".agent\u{17F}/skills/x", ".codeX/skills/x", ".AGENTS/skills/x", "app/.agent\u{17F}/skills/x"] {
      try link(relative, to: outside + "/skill")
      XCTAssertEqual(problem(), .skillLinkLeavesCopy(relative), relative)
      let top = relative.hasPrefix("app/") ? "app" : String(relative.prefix { $0 != "/" })
      try FileManager.default.removeItem(atPath: copy + "/" + top)
    }
    try link(".agentſ", to: outside)
    XCTAssertEqual(problem(), .skillLinkLeavesCopy(".agentſ"), "named as the disk spells it")
    try FileManager.default.removeItem(atPath: copy + "/.agentſ")
    try link(".codeſ", to: outside)
    XCTAssertNil(problem(), "`.codeſ` is not `.codex`: the disk does not find it")
  }

  /// ⟲ A link whose target is missing could point anywhere later: it refuses the run.
  func testADanglingLinkRefuses() throws {
    try link(".agents/skills/gone", to: scratch.appendingPathComponent("nowhere").path)
    XCTAssertEqual(problem(), .skillLinkLeavesCopy(".agents/skills/gone"))
  }

  /// ⟲ A link that stays in the copy is followed: a link that leaves the copy from its target refuses
  /// the run, and so does a relative link that climbs out.
  func testAnInsideLinkIsFollowedToItsTarget() throws {
    try folder("docs/shared")
    try link(".agents/skills/shared", to: "../../docs/shared")
    try link("docs/shared/inner", to: outside + "/skill")
    XCTAssertEqual(problem(), .skillLinkLeavesCopy("docs/shared/inner"))

    try FileManager.default.removeItem(atPath: copy + "/docs/shared/inner")
    try link(".codex/skills/up", to: "../../../../outside/skill")
    XCTAssertEqual(problem(), .skillLinkLeavesCopy(".codex/skills/up"))
  }

  /// Links that loop inside the copy end the check, with no problem.
  func testALinkLoopEnds() throws {
    try link(".agents/skills/loop", to: "..")
    try link(".agents/skills/self", to: ".")
    try link(".codex/skills/root", to: "../..")
    XCTAssertNil(problem())
  }

  /// ⟲ Fail closed: a folder the check cannot read could hide a link, under the skills folders or
  /// anywhere a `.codex` or `.agents` folder could be.
  func testAFolderThatCannotBeReadRefuses() throws {
    for relative in [".agents/skills/locked", "src/locked"] {
      try folder(relative)
      try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: copy + "/" + relative)
      XCTAssertEqual(problem(), .skillLinksUnchecked(relative), relative)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: copy + "/" + relative)
    }
    XCTAssertNil(problem())
  }

  /// ⟲ The run hands the copy's root to the CLI's launch, so the Codex command can check it.
  func testTheRunHandsTheCopyToTheLaunch() async throws {
    let steps = FakeRunSteps()
    let request = PlaybookRunRequest(
      key: FakeRunSteps.key, project: URL(fileURLWithPath: FakeRunSteps.key.repository), trigger: .runNow, slot: nil,
      dayKey: "1970-01-01")
    _ = await PlaybookRun.run(request, steps: steps, control: PlaybookRunControl())
    XCTAssertEqual(steps.agentLaunch?.copyFolder?.path, FakeRunSteps.copy.path)
  }

  /// The reasons say what was found, in plain words.
  func testTheReasonsNameTheLink() {
    XCTAssertEqual(
      AuditCommandError.skillLinkLeavesCopy(".agents/skills/x").message,
      "the copy has a link in a .codex or .agents folder that points outside the copy (.agents/skills/x), so Codex could read a skill from outside it")
    XCTAssertEqual(
      AuditCommandError.skillLinksUnchecked("src/locked").message,
      "Corc could not check the copy's .codex and .agents folders for links (src/locked)")
  }
}
