import CommandOSShell
import Foundation
import XCTest
@testable import GitPanelCore

/// A folder's own Git settings name a harmless marker program; opening and reading the folder must not run it.
/// Real git, throwaway repositories. Each case first runs plain git to prove that the marker works there.
final class GitFolderProgramsTests: GitMarkerTestCase {
  /// `setup` in `folder`; plain git with `plain` runs the marker, Corc's reads never do.
  private func check(
    _ name: String, setup: String, in folder: URL? = nil, plain: String, reads: [[String]], line: UInt = #line
  ) async throws {
    XCTAssertEqual(try shell(setup, in: folder ?? repo), 0, "\(name): setup", line: line)
    try touch(folder ?? repo)
    _ = didRun()
    try shell(plain, in: repo)
    XCTAssertTrue(didRun(), "\(name): plain git did not run the marker, so this case proves nothing", line: line)
    for arguments in reads {
      try touch(folder ?? repo)
      _ = didRun()
      _ = try? await runner.run(arguments, in: repo)
      try touch(folder ?? repo)
      _ = try? await runner.runCancellable(arguments, in: repo)
      XCTAssertFalse(didRun(), "\(name): \(arguments.joined(separator: " ")) ran the folder's program", line: line)
    }
  }

  static let contentReads = [
    GitCommand.status(), GitCommand.ignoredAwareStatus(), ["--no-optional-locks", "status", "--short"],
    GitCommand.diff(path: "a.txt", staged: false), GitCommand.diff(path: "a.txt", staged: true), ["diff", "--stat"],
  ]

  func testTheFileMonitorNeverRuns() async throws {
    try await check(
      "core.fsmonitor", setup: "git config core.fsmonitor '\(marker)'", plain: "git status", reads: Self.contentReads)
  }

  func testDiffProgramsNeverRun() async throws {
    try await check(
      "diff.external", setup: "git config diff.external '\(marker)'", plain: "git diff", reads: Self.contentReads)
    try await check(
      "diff driver", setup: "git config --unset diff.external; echo '*.txt diff=d' > .gitattributes; git config diff.d.command '\(marker)'",
      plain: "git diff", reads: Self.contentReads)
    try await check(
      "textconv", setup: "git config --unset diff.d.command; git config diff.d.textconv '\(marker) textconv'",
      plain: "git diff", reads: Self.contentReads)
  }

  func testTheFoldersContentFiltersNeverRun() async throws {
    try await check(
      "clean filter", setup: "echo '*.txt filter=f' > .gitattributes; git config filter.f.clean '\(marker) clean'",
      plain: "git status", reads: Self.contentReads)
    try await check(
      "process filter", setup: "git config --unset filter.f.clean; git config filter.f.process '\(marker)'; git config filter.f.required true",
      plain: "git status", reads: Self.contentReads)
    try await check(
      "filter name with an equals sign",
      setup: "git config --unset filter.f.process; echo '*.txt filter=x=y' > .gitattributes; git config 'filter.x=y.clean' '\(marker) clean'",
      plain: "git status", reads: Self.contentReads)
  }

  func testASubmodulesProgramsNeverRun() async throws {
    let inner = repo.appendingPathComponent("inner")
    try makeRepository(at: inner)
    XCTAssertEqual(try shell("git -c advice.addEmbeddedRepo=false add inner && git commit -qm sub", in: repo), 0)
    try await check(
      "submodule filter", setup: "echo '*.txt filter=f' > .gitattributes; git config filter.f.clean '\(marker) clean'",
      in: inner, plain: "git status", reads: Self.contentReads)
    try await check(
      "submodule file monitor", setup: "git config --unset filter.f.clean; git config core.fsmonitor '\(marker)'",
      in: inner, plain: "git status", reads: Self.contentReads)
  }

  func testHooksAndSignatureCheckersNeverRunOnARead() async throws {
    try await check(
      "post-index-change",
      setup: "mkdir -p .git/hooks; cp '\(marker)' .git/hooks/post-index-change", plain: "touch a.txt; git diff", reads: Self.contentReads)
    let signed = """
      tree=$(git rev-parse 'HEAD^{tree}')
      new=$(printf 'tree %s\\nauthor T <t@example.com> 1 +0000\\ncommitter T <t@example.com> 1 +0000\\ngpgsig -----BEGIN PGP SIGNATURE-----\\n \\n x\\n -----END PGP SIGNATURE-----\\n\\nsigned\\n' "$tree" | git hash-object -t commit -w --stdin)
      git update-ref refs/heads/main "$new"
      git config log.showSignature true; git config gpg.program '\(marker)'
      """
    try await check("gpg.program", setup: signed, plain: "git log -n 2", reads: [GitCommand.log(), GitCommand.stashList()])
  }

  /// A partial clone with a missing tree: a read must not fetch it over the folder's own SSH command.
  func testAReadNeverFetchesAMissingObject() async throws {
    let setup = """
      git config remote.o.url ssh://example.invalid/x; git config remote.o.promisor true
      git config extensions.partialClone o; git config core.repositoryformatversion 1; git config core.sshCommand '\(marker)'
      tree=$(git rev-parse 'HEAD^{tree}'); rm -f ".git/objects/$(echo $tree | cut -c1-2)/$(echo $tree | cut -c3-)"
      """
    try await check("core.sshCommand", setup: setup, plain: "git status", reads: Self.contentReads)
  }

  /// The owner's own filter (global settings, as Git LFS installs itself) keeps working on a read.
  func testTheOwnersOwnFilterStillRuns() async throws {
    XCTAssertEqual(
      try shell("git config --global filter.f.clean '\(marker) clean'; echo '*.txt filter=f' > .gitattributes", in: repo), 0)
    try touch(repo)
    _ = didRun()
    _ = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertTrue(didRun())
  }

  /// What the owner asks for behaves as in a terminal: the folder's hook runs on a commit.
  func testACommitStillRunsTheFoldersHook() async throws {
    XCTAssertEqual(try shell("mkdir -p .git/hooks; cp '\(marker)' .git/hooks/pre-commit; echo x >> a.txt; git add a.txt", in: repo), 0)
    _ = didRun()
    _ = try await runner.run(GitCommand.commit(), in: repo, standardInput: Data("second".utf8))
    XCTAssertTrue(didRun())
  }

  // MARK: Hooks named in settings (Git 2.54 and later)

  private static let hookReads = contentReads + [
    GitCommand.createBranchRef("made", at: "HEAD"), GitCommand.log(), GitCommand.branchList(), GitCommand.worktreeList(),
  ]

  private func skipWithoutConfiguredHooks() async throws {
    let isKnown = try await hasConfiguredHooks()
    try XCTSkipUnless(isKnown, "Git before \(Self.firstWithConfiguredHooks) does not run hooks named in settings: nothing to test.")
  }

  func testHooksNamedInTheFoldersSettingsNeverRunOnARead() async throws {
    try await skipWithoutConfiguredHooks()
    for (index, name) in ["x", "a.b", "x=y", "MiXed Case", "é", "e\u{301}", "quo\\\"te", ""].enumerated() {
      let config = try String(contentsOf: repo.appendingPathComponent(".git/config"), encoding: .utf8)
      try write(
        config + "[hook \"\(name)\"]\ncommand = \(marker)\nevent = post-index-change\nevent = reference-transaction\nenabled = true\n",
        to: ".git/config")
      try await check(
        "hook named '\(name)'", setup: "true",
        plain: "git diff; git update-ref refs/heads/plain\(index) HEAD", reads: Self.hookReads)
      try write(config, to: ".git/config")
      try shell("git update-ref -d refs/heads/made", in: repo)
    }
  }

  func testHooksThatASubmoduleNamesNeverRunOnARead() async throws {
    try await skipWithoutConfiguredHooks()
    let deep = try makeSubmodule("inner/deep")
    for folder in [repo.appendingPathComponent("inner"), deep] {
      try await check(
        "hook in \(folder.lastPathComponent)",
        setup: "git config hook.x.command '\(marker)'; git config hook.x.event post-index-change",
        in: folder, plain: "git diff", reads: Self.contentReads)
      XCTAssertEqual(try shell("git config --remove-section hook.x", in: folder), 0)
    }
  }

  /// A hook of the owner's own settings is not the folder's program, and a folder can't redefine it.
  func testAFolderCannotRedefineTheOwnersHook() async throws {
    try await skipWithoutConfiguredHooks()
    XCTAssertEqual(try shell("git config --global hook.own.command true; git config --global hook.own.event post-index-change", in: repo), 0)
    try await check(
      "the owner's hook name", setup: "git config hook.own.command '\(marker)'", plain: "git diff", reads: Self.contentReads)
  }

  // MARK: Submodules

  /// Makes a submodule at `path` in `repo`, with every folder on the way a submodule too.
  private func makeSubmodule(_ path: String) throws -> URL {
    var folder = repo!
    var made: [(parent: URL, child: String)] = []
    for name in path.split(separator: "/").map(String.init) {
      let child = URL(fileURLWithPath: folder.path + "/" + name, isDirectory: true)
      if !FileManager.default.fileExists(atPath: child.path) { try makeRepository(at: child) }
      made.append((folder, name))
      folder = child
    }
    for (parent, _) in made.reversed() {
      XCTAssertEqual(try shell("git -c advice.addEmbeddedRepo=false add -A && { git diff --cached --quiet || git commit -qm sub; }", in: parent), 0)
    }
    return folder
  }

  private var namesAFilter: String { "echo '*.txt filter=f' > .gitattributes; git config filter.f.clean '\(marker) clean'" }

  /// `diff.submodule=diff` starts a second diff inside the submodule, without the switches of the first.
  func testASubmodulesDiffProgramsNeverRun() async throws {
    let inner = try makeSubmodule("inner")
    let reads = Self.contentReads + [GitCommand.diff(path: "inner", staged: false), GitCommand.diff(path: "inner", staged: true), ["diff"]]
    XCTAssertEqual(try shell("git config diff.submodule diff", in: repo), 0)
    try await check(
      "submodule diff.external", setup: "git config diff.external '\(marker)'", in: inner, plain: "git diff", reads: reads)
    try await check(
      "submodule textconv",
      setup: "git config --unset diff.external; echo '*.txt diff=d' > .gitattributes; git config diff.d.textconv '\(marker) textconv'",
      in: inner, plain: "git diff", reads: reads)
    try await check(
      "submodule diff driver", setup: "git config --unset diff.d.textconv; git config diff.d.command '\(marker)'",
      in: inner, plain: "git diff", reads: reads)
  }

  func testAFilterInASubmoduleWithAnOddNameNeverRuns() async throws {
    _ = try makeSubmodule("inner")
    let reads = [GitCommand.status(), ["diff", "--stat"]]
    for name in ["inner\n", "inner\r", "inner\u{2028}", " inner ", "%2e", "~", "-C", "é"] {
      let folder = try makeSubmodule(name)
      try await check("submodule \(name.debugDescription)", setup: namesAFilter, in: folder, plain: "git status", reads: reads)
      XCTAssertEqual(try shell("git config --remove-section filter.f", in: folder), 0)
      let nested = try makeSubmodule(name + "/deep\n")
      try await check("nested in \(name.debugDescription)", setup: namesAFilter, in: nested, plain: "git status", reads: reads)
      let top = URL(fileURLWithPath: repo.path + "/" + name, isDirectory: true)
      try FileManager.default.removeItem(at: top)
      XCTAssertEqual(try shell("git add -A && git commit -qm gone", in: repo), 0)
    }
    for name in ["inner\n", "inner\r"] { _ = try makeSubmodule(name) }
    // A sibling whose name differs only in its line break must not stand in for this one.
    try await check(
      "inner beside its look-alikes", setup: namesAFilter, in: repo.appendingPathComponent("inner"), plain: "git status",
      reads: Self.contentReads)
  }

  /// Two submodules that name the same work tree still have their own settings.
  func testAFilterInASubmoduleThatBorrowsAWorkTreeNeverRuns() async throws {
    let inner = try makeSubmodule("inner")
    let other = try makeSubmodule("inner2")
    XCTAssertEqual(try shell("git config core.worktree ../../inner", in: other), 0)
    try await check("the lender's filter", setup: namesAFilter, in: inner, plain: "git status", reads: Self.contentReads)
    XCTAssertEqual(try shell("git config --remove-section filter.f", in: inner), 0)
    XCTAssertEqual(try shell("git config filter.f.clean '\(marker) clean'", in: other), 0)
    try await check("the borrower's filter", setup: "true", in: inner, plain: "git status", reads: Self.contentReads)
  }

  /// Git trusts a submodule's owner without asking; a lookup inside it asks, and would fail (`safe.directory`).
  func testAFilterInASubmoduleOfAnotherAccountNeverRuns() async throws {
    let inner = try makeSubmodule("inner")
    let tools = root.appendingPathComponent("tools").path
    let real = try XCTUnwrap(searchPath.split(separator: ":").map { "\($0)/git" }.first(where: FileManager.default.isExecutableFile))
    XCTAssertEqual(
      try shell(
        """
        git config --global safe.directory '\(repo.path)'
        mkdir '\(tools)'; printf '#!/bin/sh\nGIT_TEST_ASSUME_DIFFERENT_OWNER=1 exec \(real) "$@"\n' > '\(tools)/git'; chmod 700 '\(tools)/git'
        """, in: repo), 0)
    XCTAssertEqual(try shell(namesAFilter, in: inner), 0)
    searchPath = tools + ":" + searchPath
    XCTAssertNotEqual(try shell("git rev-parse --show-toplevel", in: inner), 0, "the stand-in does not change the owner")
    try await check("another account's submodule", setup: "true", in: inner, plain: "git status", reads: Self.contentReads)
  }

  func testAnEmptySubmoduleFolderDoesNotStopTheStatus() async throws {
    let inner = try makeSubmodule("inner")
    try FileManager.default.removeItem(at: inner)
    try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
    let status = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertTrue(status.succeeded)
  }

  // MARK: Names and lookups that fail

  /// Corc can't pass such a name to git unchanged, so it does not run the command: two spellings of "é" that Swift
  /// calls equal, and a byte that is not text.
  func testAFilterNameThatIsNotASCIIStopsTheRead() async throws {
    let config = try Data(contentsOf: repo.appendingPathComponent(".git/config"))
    for name in [Data("\u{e9}".utf8), Data("e\u{301}".utf8), Data([0xff])] {
      try (config + Data("[filter \"".utf8) + name + Data("\"]\nclean = \(marker) clean\n".utf8))
        .write(to: repo.appendingPathComponent(".git/config"))
      try (Data("*.txt filter=".utf8) + name + Data("\n".utf8)).write(to: repo.appendingPathComponent(".gitattributes"))
      try await check("filter \(Array(name))", setup: "true", plain: "git status", reads: Self.contentReads)
      do {
        _ = try await runner.run(GitCommand.status(), in: repo)
        XCTFail("the status ran")
      } catch {
        XCTAssertTrue(error is GitFolderNotReadable, "\(error)")
        XCTAssertTrue(error.localizedDescription.contains("filter."), error.localizedDescription)
      }
    }
  }

  /// A lookup that fails must stop the command, not leave the folder's programs on.
  func testAFailedSettingsLookupStopsTheRead() async throws {
    let tools = root.appendingPathComponent("tools").path
    let real = try XCTUnwrap(searchPath.split(separator: ":").map { "\($0)/git" }.first(where: FileManager.default.isExecutableFile))
    XCTAssertEqual(
      try shell(
        """
        mkdir '\(tools)'
        printf '#!/bin/sh\nfor a; do [ "$a" = "$BREAK" ] && { echo broken >&2; exit 9; }; done\nexec \(real) "$@"\n' > '\(tools)/git'
        chmod 700 '\(tools)/git'
        """, in: repo), 0)
    let inner = try makeSubmodule("inner")
    XCTAssertEqual(try shell(namesAFilter, in: inner), 0)
    for broken in ["config", "ls-files", "--show-toplevel"] {
      var environment = environment
      environment["PATH"] = tools + ":" + searchPath
      environment["BREAK"] = broken
      let runner = GitCommandRunner(launchEnvironment: ProcessLaunchEnvironment(base: environment))
      try touch(inner)
      _ = didRun()
      do {
        _ = try await runner.run(GitCommand.status(), in: repo)
        XCTFail("the status ran without its \(broken) lookup")
      } catch {
        XCTAssertEqual((error as? GitProcessFailure)?.arguments, GitCommand.status())
        XCTAssertEqual((error as? GitProcessFailure)?.exitStatus, 9)
      }
      XCTAssertFalse(didRun(), broken)
    }
  }

  // MARK: Git LFS

  /// Git LFS starts the programs that `lfs.extension.<name>.clean` names. A stand-in for `git-lfs` records that git
  /// started it: with an extension in the folder's or a submodule's settings, no Git LFS filter may start.
  func testGitLFSDoesNotStartWhenTheFolderNamesAnExtension() async throws {
    let tools = root.appendingPathComponent("tools").path
    XCTAssertEqual(
      try shell("mkdir '\(tools)'; printf '#!/bin/sh\necho lfs >> \"$HITS\"\ncat\n' > '\(tools)/git-lfs'; chmod 700 '\(tools)/git-lfs'", in: repo), 0)
    searchPath = tools + ":" + searchPath
    let inner = try makeSubmodule("inner")
    let lfs = "echo '*.txt filter=lfs' > .gitattributes; git config filter.lfs.required true; git config filter.lfs.clean 'git-lfs clean -- %f'"
    XCTAssertEqual(try shell(lfs, in: repo), 0)
    try touch(repo)
    _ = didRun()
    _ = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertTrue(didRun(), "without an extension the folder's Git LFS keeps working")

    try await check(
      "extension in the folder", setup: "git config lfs.extension.x.clean '\(marker) clean'", plain: "git status", reads: Self.contentReads)
    XCTAssertEqual(
      try shell("git config --remove-section lfs.extension.x; git config --remove-section filter.lfs; rm .gitattributes", in: repo), 0)
    try await check(
      "extension in a submodule, the owner's own Git LFS",
      setup: lfs.replacingOccurrences(of: "git config", with: "git config --global") + "; printf '[LFS \"Extension.x\"]\nclean = x\n' >> .git/config",
      in: inner, plain: "git status", reads: Self.contentReads)
    try await check(
      "extension in a submodule, the owner's own Git LFS in its old spelling",
      setup: "git config --global filter.lfs.clean 'git lfs clean -- %f'", in: inner, plain: "git status", reads: Self.contentReads)
  }

  /// Without Git LFS, git takes "lfs" in the owner's `git lfs clean` for an alias, and the folder can name one. The
  /// same for any other missing command that the owner's own filter or hook calls.
  func testAFoldersAliasNeverRunsThroughTheOwnersOwnPrograms() async throws {
    let inner = try makeSubmodule("inner")
    XCTAssertEqual(try shell("echo '*.txt filter=own' | tee .gitattributes > inner/.gitattributes", in: repo), 0)
    for (name, alias) in [("lfs", "alias.lfs"), ("lfs", "alias.lfs.command"), ("LFS", "alias.LfS"), ("missing-tool", "alias.missing-tool")] {
      XCTAssertEqual(try shell("git config --global filter.own.clean 'git \(name) clean'", in: repo), 0)
      for folder in [repo!, inner] {
        try await check(
          "\(alias) in \(folder.lastPathComponent)", setup: "git config \(alias) '!\(marker) clean'", in: folder, plain: "git status",
          reads: Self.contentReads)
        XCTAssertEqual(try shell("git config --unset \(alias)", in: folder), 0)
      }
    }
  }

  /// Git's autocorrect must not lead a missing command to an alias that stays on, because its name is not ASCII.
  func testAutocorrectNeverLeadsToAFoldersAlias() async throws {
    XCTAssertEqual(
      try shell("git config --global filter.own.clean 'git lfs clean'; echo '*.txt filter=own' > .gitattributes", in: repo), 0)
    try write(
      try String(contentsOf: repo.appendingPathComponent(".git/config"), encoding: .utf8)
        + "[help]\nautocorrect = immediate\n[alias \"lfs\u{e9}\"]\ncommand = \"!\(marker) clean\"\n", to: ".git/config")
    try await check("autocorrect", setup: "true", plain: "git status", reads: Self.contentReads)
  }

  // MARK: Submodules that lead back

  /// Makes git count how deep it starts itself, and stop at 6. Without this, a fault here would fill the Mac with
  /// processes. Two more stops, in case git gets past the count: a limit on this account's processes, a little above
  /// what runs now, and a time limit that ends every git of the call. Returns the log: one line for each git that git started.
  private func limitDepth() throws -> URL {
    let real = try XCTUnwrap(searchPath.split(separator: ":").map { "\($0)/git" }.first(where: FileManager.default.isExecutableFile))
    let log = root.appendingPathComponent("depth")
    let scripts = [
      "front/git": """
        #!/bin/sh
        ulimit -u $(($(ps -U "$(id -u)" -o pid= | wc -l) + 400)) || exit 97
        export GIT_EXEC_PATH='\(root.path)/inside'
        exec perl -e '$pid = fork; if (!$pid) { setpgrp(0, 0); exec @ARGV } $SIG{ALRM} = sub { kill "KILL", -$pid; exit 98 }; alarm 60; waitpid($pid, 0); exit($? & 127 ? 128 + ($? & 127) : $? >> 8)' '\(real)' "$@"

        """,
      "inside/git": """
        #!/bin/sh
        CORC_DEPTH=$((${CORC_DEPTH:-0}+1)); export CORC_DEPTH; echo "$CORC_DEPTH" >> '\(log.path)'
        [ "$CORC_DEPTH" -gt 6 ] && exit 1
        exec '\(real)' "$@"

        """,
    ]
    for (name, text) in scripts {
      let file = root.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(text.utf8).write(to: file)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
    searchPath = root.path + "/front:" + searchPath
    return log
  }

  private func deepest(_ log: URL) -> Int {
    let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(at: log)
    return text.split(separator: "\n").compactMap { Int($0) }.max() ?? 0
  }

  /// Each makes a circle in a new repository. `mk` makes a repository, `link` lists `$2` as a submodule in `$1`.
  private static let circles: [(name: String, setup: String)] = [
    ("the parent's own .git", "mk inner; git add inner; git commit -qm s; mv inner/.git \"$PWD.old\"; echo 'gitdir: ../.git' > inner/.git; git config core.worktree .."),
    ("the parent's .git, one level down", """
      mk inner; mk inner/deep; git -C inner add deep; git -C inner commit -qm d; git add inner; git commit -qm s
      mv inner/deep/.git "$PWD.old"; echo 'gitdir: ../../.git' > inner/deep/.git; git config core.worktree ..
      """),
    ("a submodule that lists itself", "mk inner; git add inner; git commit -qm s; link inner inner; git -C inner config core.worktree ../.."),
    ("A to B to A", "mk a; mk b; git add a b; git commit -qm s; link a b; link b a; git -C a config core.worktree ../..; git -C b config core.worktree ../.."),
    ("A to B to C to A", """
      mk a; mk b; mk c; git add a; git commit -qm s; link a b; link b c; link c a
      for x in a b c; do git -C $x config core.worktree ../..; done
      """),
    ("through a symlink", "mk inner; ln -s . loop; git add .; git commit -qm s; link inner inner; git -C inner config core.worktree ../../loop"),
    ("another spelling", "mk inner; git add inner; git commit -qm s; link inner inner; link inner INNER; git -C inner update-index --force-remove inner; git -C inner config core.worktree \"../../../$(basename \"$PWD\" | tr a-z A-Z)\""),
    ("commondir", """
      mk inner; git add inner; git commit -qm s; git worktree add -q ../linked -b linked; mv inner/.git "$PWD.old"
      echo 'gitdir: ../.git/worktrees/linked' > inner/.git; git config extensions.worktreeConfig true
      echo "[core] worktree = $PWD" > .git/worktrees/linked/config.worktree
      """),
  ]

  private static let circleTools = """
    set -e; mk() { mkdir "$1"; (cd "$1"; git init -q; echo one > a.txt; git add .; git commit -qm first); }
    link() { git -C "$1" update-index --add --cacheinfo "160000,$(git -C "$1" rev-parse HEAD),$2"; }

    """

  func testSubmodulesThatLeadBackStopGitBeforeItStarts() async throws {
    let log = try limitDepth()
    for (number, circle) in Self.circles.enumerated() {
      repo = root.appendingPathComponent("circle\(number)", isDirectory: true)
      try makeRepository(at: repo)
      XCTAssertEqual(try shell(Self.circleTools + circle.setup, in: repo), 0, "\(circle.name): setup")
      XCTAssertEqual(try shell("echo more >> a.txt", in: repo), 0)
      _ = deepest(log)
      try shell("git status", in: repo)
      XCTAssertEqual(deepest(log), 7, "\(circle.name): plain git does not go round, so this case proves nothing")
      let commands = [
        GitCommand.status(), GitCommand.ignoredAwareStatus(), ["--no-optional-locks", "status", "--short"], ["diff", "--stat"],
        GitCommand.diff(path: "inner", staged: false), GitCommand.commit(), GitCommand.stashPush(), GitCommand.stashPop(),
        GitCommand.stage(["a.txt"]), GitCommand.unstage(["a.txt"]), GitCommand.discardChanges(["a.txt"]), GitCommand.switchBranch("x"),
        GitCommand.pull(),
      ]
      for arguments in commands {
        do {
          _ = try await runner.run(arguments, in: repo, standardInput: Data("text".utf8))
          XCTFail("\(circle.name): \(arguments) ran")
        } catch {
          guard case GitFolderNotReadable.repeatedSubmodule = error else {
            XCTFail("\(circle.name): \(arguments): \(error)")
            continue
          }
          XCTAssertTrue(error.localizedDescription.contains("lead back to each other"))
        }
        XCTAssertEqual(deepest(log), 0, "\(circle.name): \(arguments) started git inside git")
      }
      // Git enters no submodule for these, so they still work.
      for arguments in [GitCommand.log(), GitCommand.branchList()] {
        let result = try await runner.run(arguments, in: repo)
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(deepest(log), 0, circle.name)
      }
    }
  }

  /// The current list of submodules is clean, and the other branch or the stash brings in the circle. The check
  /// can't see it, so git must not run its own status at the end.
  func testACircleThatACommandBringsInDoesNotStart() async throws {
    let log = try limitDepth()
    let circle = "; link inner inner; git -C inner config core.worktree ../.."
    let branch = "mk inner; git switch -qc x; git add inner; git commit -qm s; git switch -q main; mkdir -p inner; [ -d inner/.git ]" + circle
    let stash = "mk inner; echo more >> a.txt; git add inner a.txt; git stash store $(git stash create); git reset -q; git checkout -q a.txt" + circle
    let cases = [
      (branch, "git switch x", GitCommand.switchBranch("x")), (branch, "git switch -c y x", GitCommand.createBranch("y", from: "x")),
      (stash, "git stash apply", GitCommand.stashApply()), (stash, "git stash pop", GitCommand.stashPop()),
    ]
    for (number, (setup, plain, command)) in cases.enumerated() {
      for isControl in [true, false] {
        repo = root.appendingPathComponent("brought\(number)\(isControl)", isDirectory: true)
        try makeRepository(at: repo)
        XCTAssertEqual(try shell(Self.circleTools + setup, in: repo), 0, "\(plain): setup")
        _ = deepest(log)
        if isControl {
          try shell(plain, in: repo)
          XCTAssertEqual(deepest(log), 7, "\(plain): plain git does not go round, so this case proves nothing")
        } else {
          let result = try await runner.run(command, in: repo)
          XCTAssertTrue(result.succeeded)
          XCTAssertLessThan(deepest(log), 2, plain)
          // The next read sees the circle, and says so.
          do { _ = try await runner.run(GitCommand.status(), in: repo); XCTFail("the status ran") } catch {
            guard case GitFolderNotReadable.repeatedSubmodule = error else { return XCTFail("\(error)") }
          }
        }
      }
    }
  }

  func testAFetchThatTheFolderMakesRecursiveDoesNotGoRound() async throws {
    let log = try limitDepth()
    XCTAssertEqual(
      try shell(
        Self.circleTools + """
          git init -q --bare ../up; git remote add origin "$PWD/../up"; git push -q origin main
          mk inner; git -C inner remote add origin "$PWD/../up"; git add inner; git commit -qm s
          link inner inner; git -C inner config core.worktree ../..
          git config fetch.recurseSubmodules true; git -C inner config fetch.recurseSubmodules true
          """, in: repo), 0)
    _ = deepest(log)
    try shell("git fetch origin", in: repo)
    XCTAssertEqual(deepest(log), 7, "plain git does not go round, so this case proves nothing")
    for command in [GitCommand.fetch(), GitCommand.pull()] {
      do {
        _ = try await runner.run(command, in: repo)
        XCTFail("\(command) ran")
      } catch {
        guard case GitFolderNotReadable.repeatedSubmodule = error else { return XCTFail("\(error)") }
      }
      XCTAssertEqual(deepest(log), 0)
    }
  }

  /// A submodule entry with a path that is too long must not hide a circle beside it.
  func testAnEntryThatCannotBeFollowedStopsAnOwnersCommand() async throws {
    let log = try limitDepth()
    let long = Array(repeating: String(repeating: "d", count: 200), count: 6).joined(separator: "/")
    XCTAssertEqual(
      try shell(
        Self.circleTools + "mk inner; git add inner; git commit -qm s; link . \(long); link . 'a/\(long)'; git commit -qm long; link inner inner; git -C inner config core.worktree ../..",
        in: repo), 0)
    _ = deepest(log)
    try shell("git commit -m x", in: repo)
    XCTAssertEqual(deepest(log), 7, "plain git does not go round, so this case proves nothing")
    do {
      _ = try await runner.run(GitCommand.commit(), in: repo, standardInput: Data("x".utf8))
      XCTFail("the commit ran")
    } catch {
      XCTAssertTrue(error is GitFolderNotReadable, "\(error)")
    }
    XCTAssertEqual(deepest(log), 0)
  }

  /// With `merge.autoStash` git puts the changes back with a status at the end, in submodules that the pull brought.
  func testAPullThatBringsInACircleDoesNotStashFirst() async throws {
    let log = try limitDepth()
    let setup = Self.circleTools + """
      mk inner; git switch -qc x; git add inner; git commit -qm s; git switch -q main; [ -d inner/.git ]
      link inner inner; git -C inner config core.worktree ../..
      git config remote.origin.url .; git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
      git config branch.main.remote origin; git config branch.main.merge refs/heads/x
      git config merge.autoStash true; echo more >> a.txt
      """
    for isControl in [true, false] {
      repo = root.appendingPathComponent("pull\(isControl)", isDirectory: true)
      try makeRepository(at: repo)
      XCTAssertEqual(try shell(setup, in: repo), 0)
      _ = deepest(log)
      if isControl {
        try shell("git pull --ff-only", in: repo)
        XCTAssertEqual(deepest(log), 7, "plain git does not go round, so this case proves nothing")
      } else {
        _ = try? await runner.run(GitCommand.pull(), in: repo)
        // An ordinary pull starts a fetch, and that starts a helper.
        XCTAssertLessThan(deepest(log), 4)
      }
    }
  }

  /// With autostash on, a pull that touches a changed file now stops, says why, and keeps the change.
  func testAPullOverAChangedFileSaysWhyItStopped() async throws {
    XCTAssertEqual(
      try shell(
        """
        set -e; git switch -qc x; echo theirs > a.txt; git commit -qam t; git switch -q main
        git config remote.origin.url .; git config branch.main.remote origin; git config branch.main.merge refs/heads/x
        git config --global merge.autoStash true; echo mine > a.txt
        """, in: repo), 0)
    do {
      _ = try await runner.run(GitCommand.pull(), in: repo)
      XCTFail("the pull ran")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("would be overwritten"), error.localizedDescription)
    }
    XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent("a.txt"), encoding: .utf8), "mine\n")
  }

  /// The list of submodules can't be read, because a tree of a sparse index is missing. Git still works there.
  func testAListThatCannotBeReadStopsAnOwnersCommand() async throws {
    let log = try limitDepth()
    XCTAssertEqual(
      try shell(
        Self.circleTools + """
          mkdir -p in out/deep; echo 1 > in/f; echo 2 > out/deep/f; git add .; git commit -qm dirs
          mk inner; link inner inner; git -C inner config core.worktree ../..
          git update-index --add --cacheinfo "160000,$(git -C inner rev-parse HEAD),inner"; git commit -qm s
          git sparse-checkout init --cone --sparse-index; git sparse-checkout set in
          tree=$(git rev-parse HEAD:out/deep); rm -f ".git/objects/$(echo $tree | cut -c1-2)/$(echo $tree | cut -c3-)"
          """, in: repo), 0)
    _ = deepest(log)
    try shell("git commit -m x", in: repo)
    XCTAssertEqual(deepest(log), 7, "plain git does not go round, so this case proves nothing")
    do {
      _ = try await runner.run(GitCommand.commit(), in: repo, standardInput: Data("x".utf8))
      XCTFail("the commit ran")
    } catch {
      XCTAssertTrue(error is GitFolderNotReadable, "\(error)")
    }
    XCTAssertEqual(deepest(log), 0)
  }

  /// Making and removing a worktree is not checked: git does not go round there, also with `submodule.recurse`.
  func testAWorktreeOfAFolderWithACircleDoesNotGoRound() async throws {
    let log = try limitDepth()
    XCTAssertEqual(
      try shell(
        Self.circleTools + """
          mk inner; git add inner; git commit -qm s; git branch x; link inner inner; git -C inner config core.worktree ../..
          git config submodule.recurse true
          """, in: repo), 0)
    let copy = root.appendingPathComponent("copy").path
    for command in [GitCommand.worktreeAdd(path: copy, branch: "x"), GitCommand.worktreeRemove(path: copy)] {
      _ = deepest(log)
      _ = try? await runner.run(command, in: repo)
      XCTAssertLessThan(deepest(log), 3, "\(command)")
    }
  }

  /// `--quiet` must not hide why a switch or a stash failed.
  func testAFailedSwitchOrStashStillSaysWhy() async throws {
    XCTAssertEqual(
      try shell(
        """
        set -e; git switch -qc other; echo other > a.txt; git commit -qam o; git switch -q main
        echo stashed > a.txt; git stash -q; echo mine > a.txt
        """, in: repo), 0)
    for (command, words) in [
      (GitCommand.switchBranch("other"), "would be overwritten"), (GitCommand.switchBranch("nope"), "invalid reference"),
      (GitCommand.createBranch("other"), "already exists"), (GitCommand.stashPop(), "would be overwritten"),
      (GitCommand.stashApply(), "would be overwritten"), (GitCommand.stashPop(reference: "stash@{7}"), "only has 1 entries"),
    ] {
      do {
        _ = try await runner.run(command, in: repo)
        XCTFail("\(command) succeeded")
      } catch {
        XCTAssertTrue(error.localizedDescription.contains(words), "\(command): \(error.localizedDescription)")
      }
    }
    // A conflict: git prints no error text here, with or without `--quiet`. It fails, and the status shows the file.
    XCTAssertEqual(try shell("git commit -qam mine", in: repo), 0)
    do {
      _ = try await runner.run(GitCommand.stashPop(), in: repo)
      XCTFail("the stash had no conflict")
    } catch {
      XCTAssertEqual((error as? GitProcessFailure)?.exitStatus, 1)
    }
    let status = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertTrue(String(decoding: status.standardOutput, as: UTF8.self).contains("u UU"))
  }

  /// A linked worktree of the repository inside the repository, listed as a submodule there and in its own branch.
  func testALinkedWorktreeInsideItsOwnRepositoryIsStillRead() async throws {
    XCTAssertEqual(
      try shell(
        """
        set -e; git worktree add -q inner -b inner; git -c advice.addEmbeddedRepo=false add inner; git commit -qm s
        git -C inner merge -q main; mkdir -p inner/inner
        """, in: repo), 0)
    let log = try limitDepth()
    let status = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertTrue(status.succeeded)
    XCTAssertEqual(deepest(log), 1)
  }

  func testADeepChainOfSubmodulesIsReadUpToTheLimit() async throws {
    let limit = GitSubmoduleWalk.maximumDepth
    /// The repository's folder, with `levels` submodules inside each other.
    func chain(_ levels: Int) throws -> URL {
      let top = root.appendingPathComponent("chain\(levels)", isDirectory: true)
      let build = """
        set -e; p=.; n=0; while [ $n -lt \(levels) ]; do p=$p/d; n=$((n+1)); done; mkdir -p $p
        while :; do (cd $p; git init -q; echo one > a.txt; git -c advice.addEmbeddedRepo=false add .; git commit -qm first); [ $p = . ] && break; p=${p%/d}; done
        """
      try FileManager.default.createDirectory(at: top, withIntermediateDirectories: true)
      XCTAssertEqual(try shell(build, in: top), 0)
      return top
    }
    let honest = try chain(limit)
    let status = try await runner.run(GitCommand.status(), in: honest)
    XCTAssertTrue(status.succeeded)
    let tooDeep = try chain(limit + 1)
    for arguments in [GitCommand.status(), GitCommand.commit()] {
      do {
        _ = try await runner.run(arguments, in: tooDeep, standardInput: Data("text".utf8))
        XCTFail("\(arguments) ran")
      } catch {
        guard case GitFolderNotReadable.submodulesTooDeep = error else { return XCTFail("\(error)") }
        XCTAssertTrue(error.localizedDescription.contains("more than \(limit) levels"))
      }
    }
  }

  /// Before an owner's command only a circle counts: git itself speaks about everything else.
  func testAnOwnersCommandIsNotStoppedByABrokenSubmodule() async throws {
    let inner = try makeSubmodule("inner")
    XCTAssertEqual(try shell("echo '[broken' >> .git/config", in: inner), 0)
    XCTAssertEqual(try shell("echo more >> a.txt", in: repo), 0)
    let result = try await runner.run(GitCommand.stage(["a.txt"]), in: repo)
    XCTAssertTrue(result.succeeded)
  }

  func testASubmoduleInConflictIsStillRead() async throws {
    _ = try makeSubmodule("inner")
    let conflict = "c=$(git -C inner rev-parse HEAD); { printf '0 %s\\tinner\\n' $c; for n in 1 2 3; do printf '160000 %s %s\\tinner\\n' $c $n; done; } | git update-index --index-info"
    XCTAssertEqual(try shell(conflict, in: repo), 0)
    let status = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertTrue(String(decoding: status.standardOutput, as: UTF8.self).contains("u "))
  }

  /// An alias of the owner's keeps its own meaning, and the folder's other aliases stop no read.
  func testTheOwnersAliasStaysAndHarmlessAliasesStopNothing() async throws {
    XCTAssertEqual(
      try shell(
        """
        git config --global alias.mine '!\(marker) clean'; git config --global filter.own.clean 'git mine'
        echo '*.txt filter=own' > .gitattributes; git config alias.mine '!false'; git config alias.st status
        """, in: repo), 0)
    try write(try String(contentsOf: repo.appendingPathComponent(".git/config"), encoding: .utf8) + "[alias \"página\"]\ncommand = status\n", to: ".git/config")
    try touch(repo)
    _ = didRun()
    _ = try await runner.run(GitCommand.status(), in: repo)
    XCTAssertTrue(didRun())
  }

  func testGitLFSInstalledInTheFolderIsKept() throws {
    func entry(_ scope: String, _ key: String, _ value: String) -> String { "\(scope)\0\(key)\n\(value)\0" }
    let output = entry("local", "filter.lfs.clean", "git-lfs clean -- %f") + entry("local", "filter.lfs.process", "git-lfs filter-process")
      + entry("global", "filter.own.clean", "mine") + entry("local", "filter.own.clean", "theirs")
      + entry("worktree", "filter.bad.process", "theirs") + entry("command", "core.fsmonitor", "false")
    var settings = GitFolderSettings()
    try settings.add(Data(output.utf8))
    XCTAssertEqual(
      try settings.overrides(),
      [
        .init(key: "filter.bad.process", value: ""), .init(key: "filter.bad.required", value: "false"),
        .init(key: "filter.own.clean", value: "mine"),
      ])
  }

  func testOwnerCommandsKeepTheirHooksAndReadsDoNot() {
    XCTAssertEqual(GitFolderPrograms.arguments(["push"]), ["-c", "core.fsmonitor=false", "push"])
    XCTAssertEqual(
      GitFolderPrograms.arguments(["--no-optional-locks", "-c", "a.b=c", "diff", "--stat"]),
      [
        "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-c", "log.showSignature=false", "-c", "help.autoCorrect=0",
        "-c", "gpg.program=/usr/bin/false", "-c", "gpg.openpgp.program=/usr/bin/false",
        "-c", "gpg.x509.program=/usr/bin/false", "-c", "gpg.ssh.program=/usr/bin/false",
        "--no-optional-locks", "-c", "a.b=c", "diff", "--no-ext-diff", "--no-textconv", "--submodule=short", "--stat",
      ])
    XCTAssertFalse(GitFolderPrograms.Parts(["stash", "push"]).isRead)
    XCTAssertTrue(GitFolderPrograms.Parts(["stash", "list"]).isRead)
    XCTAssertFalse(GitFolderPrograms.Parts(["worktree", "add", "--", "x", "y"]).isRead)
    XCTAssertTrue(GitFolderPrograms.Parts(["anything-new"]).isRead)
  }
}
