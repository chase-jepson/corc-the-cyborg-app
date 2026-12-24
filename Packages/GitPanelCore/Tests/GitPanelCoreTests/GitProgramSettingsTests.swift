import Foundation
import XCTest
@testable import GitPanelCore

/// Every setting that can make git start a program, against every read that Corc builds. Each setting names its
/// own marker (`$M`). `control` is a plain git command that starts it, so that a quiet read means something.
final class GitProgramSettingsTests: GitMarkerTestCase {
  struct Row {
    /// As in `git help --config`.
    let settings: [String]
    /// What uses it, for the ones that no read reaches.
    var command = ""
    let setup: String
    /// nil: no control. The program then belongs to a command that needs a window, a mail server or a web server.
    let control: String?
  }

  // MARK: Settings that a read can reach

  private static func signed(_ kind: String) -> String {
    """
    tree=$(git rev-parse 'HEAD^{tree}')
    new=$(printf 'tree %s\\nauthor T <t@example.com> 1 +0000\\ncommitter T <t@example.com> 1 +0000\\ngpgsig -----BEGIN \(kind)-----\\n \\n x\\n -----END \(kind)-----\\n\\nsigned\\n' "$tree" | git hash-object -t commit -w --stdin)
    git update-ref refs/heads/main "$new"; git branch -f two; git tag one; git tag -f three
    """
  }
  private static let submodule = "mk inner; git add inner; git commit -qm sub; "
  private static let lostTree = """
    git config remote.o.promisor true; git config extensions.partialClone o; git config core.repositoryformatversion 1
    tree=$(git rev-parse 'HEAD^{tree}'); rm -f ".git/objects/$(echo $tree | cut -c1-2)/$(echo $tree | cut -c3-)"
    """

  static let reached: [Row] = [
    Row(settings: ["core.fsmonitor"], setup: "git config core.fsmonitor $M", control: "git status"),
    Row(settings: ["core.hooksPath"], setup: "mkdir hk; cp $M hk/post-index-change; cp $M hk/reference-transaction; git config core.hooksPath hk", control: "git diff"),
    Row(settings: ["hook.<friendly-name>.command"], setup: "git config hook.x.command $M; git config hook.x.event post-index-change; git config --add hook.x.event reference-transaction", control: "git diff"),
    Row(settings: ["filter.<driver>.clean"], setup: "echo '*.txt filter=f' > .gitattributes; git config filter.f.clean \"$M clean\"", control: "git status"),
    Row(settings: ["filter.<driver>.smudge"], setup: "echo '*.txt filter=f' > .gitattributes; git config filter.f.smudge \"$M clean\"", control: "rm a.txt; git checkout a.txt"),
    Row(settings: ["filter.<driver>.process"], setup: "echo '*.txt filter=f' > .gitattributes; git config filter.f.process $M", control: "git status"),
    Row(settings: ["diff.external"], setup: "git config diff.external $M", control: "git diff"),
    Row(settings: ["diff.<driver>.command"], setup: "echo '*.txt diff=d' > .gitattributes; git config diff.d.command $M", control: "git diff"),
    Row(settings: ["diff.<driver>.textconv"], setup: "echo '*.txt diff=d' > .gitattributes; git config diff.d.textconv \"$M textconv\"", control: "git diff"),
    Row(settings: ["diff.submodule"], setup: submodule + "git config diff.submodule diff; git -C inner config diff.external $M", control: "git diff"),
    Row(settings: ["include.path"], setup: "git config diff.external $M; mv .git/config .git/more; printf '[include]\\npath = more\\n' > .git/config", control: "git diff"),
    Row(settings: ["includeIf.<condition>.path"], setup: "git config diff.external $M; mv .git/config .git/more; printf '[includeIf \"onbranch:main\"]\\npath = more\\n' > .git/config", control: "git diff"),
    Row(settings: ["gpg.program", "log.showSignature"], setup: signed("PGP SIGNATURE") + "\ngit config log.showSignature true; git config gpg.program $M", control: "git log -n 2"),
    Row(settings: ["gpg.program", "branch.sort"], setup: signed("PGP SIGNATURE") + "\ngit config branch.sort signature; git config gpg.program $M", control: "git branch"),
    Row(settings: ["gpg.<format>.program"], setup: signed("PGP SIGNATURE") + "\ngit config branch.sort signature; git config gpg.openpgp.program $M", control: "git branch"),
    Row(settings: ["gpg.<format>.program"], setup: signed("SIGNED MESSAGE") + "\ngit config branch.sort signature; git config gpg.x509.program $M", control: "git branch"),
    Row(settings: ["gpg.<format>.program"], setup: signed("SSH SIGNATURE") + "\n: > signers; git config gpg.ssh.allowedSignersFile ./signers; git config branch.sort signature; git config gpg.ssh.program $M", control: "git branch"),
    Row(settings: ["gpg.program", "tag.sort"], setup: signed("PGP SIGNATURE") + "\ngit config tag.sort signature; git config gpg.program $M", control: "git tag -l"),
    Row(settings: ["gpg.program", "format.pretty"], setup: signed("PGP SIGNATURE") + "\ngit config format.pretty '%G?'; git config gpg.program $M", control: "git log -n 2"),
    // Only the long status, which Corc never asks for, runs the summary. That runs `git log` in the submodule.
    Row(settings: ["status.submoduleSummary"], setup: submodule + "git config status.submoduleSummary true; cd inner\n" + signed("PGP SIGNATURE") + "\ngit config log.showSignature true; git config gpg.program $M", control: "git status"),
    Row(settings: ["core.sshCommand"], setup: "git config remote.o.url ssh://example.invalid/x; git config core.sshCommand $M\n" + lostTree, control: "git status"),
    Row(settings: ["core.gitProxy"], setup: "git config remote.o.url git://example.invalid/x; git config core.gitProxy $M\n" + lostTree, control: "git status"),
    Row(settings: ["remote.<name>.uploadpack"], setup: "git config remote.o.url .; git config remote.o.uploadpack $M\n" + lostTree, control: "git status"),
    Row(settings: ["remote.<name>.vcs"], setup: "git config remote.o.url x; git config remote.o.vcs ${M##*/}; cp $M ../tools/git-remote-${M##*/}\n" + lostTree, control: "git status"),
    Row(settings: ["url.<base>.insteadOf", "protocol.<name>.allow"], setup: "git config remote.o.url x:y; git config \"url.ext::$M .insteadOf\" x:; git config protocol.ext.allow always\n" + lostTree, control: "git status"),
  ]

  // MARK: Settings of commands that Corc runs only on request, or never

  static let notReached: [Row] = [
    Row(settings: ["alias.*", "alias.*.command"], command: "a command that git does not have itself", setup: "for c in status diff log branch stash worktree reflog rev-parse ls-files config for-each-ref update-ref merge-base rev-list cat-file symbolic-ref check-ref-format check-ignore other; do git config alias.$c \"!$M\"; done", control: "git other"),
    Row(settings: ["core.editor"], command: "commit without a message", setup: "git config core.editor $M", control: "git commit --amend"),
    Row(settings: ["sequence.editor"], command: "rebase -i", setup: "git config sequence.editor $M", control: "git stash; git rebase -i HEAD~1"),
    Row(settings: ["core.pager"], command: "output to a terminal", setup: "git config core.pager $M", control: "script -q /dev/null git -p show"),
    Row(settings: ["pager.<cmd>"], command: "output to a terminal", setup: "for c in status diff log branch stash worktree reflog; do git config pager.$c $M; done", control: "script -q /dev/null git log"),
    Row(settings: ["core.askPass"], command: "network", setup: "git config core.askPass $M", control: "printf 'protocol=https\\nhost=example.invalid\\n\\n' | git -c credential.helper= credential fill"),
    Row(settings: ["credential.helper", "credential.<url>.*"], command: "network", setup: "git config credential.https://example.invalid.helper $M", control: "printf 'protocol=https\\nhost=example.invalid\\n\\n' | git credential fill"),
    Row(settings: ["core.alternateRefsCommand"], command: "fetch and push", setup: "git init -q ../alt; echo \"$PWD/../alt/.git/objects\" > .git/objects/info/alternates; git config core.alternateRefsCommand $M", control: "git rev-list -n 1 --alternate-refs"),
    Row(settings: ["remote.<name>.receivepack"], command: "push", setup: "git config remote.p.url .; git config remote.p.receivepack $M", control: "git push p main"),
    Row(settings: ["gc.recentObjectsHook"], command: "gc and prune", setup: "git config gc.recentObjectsHook $M", control: "echo lost | git hash-object -w --stdin; git prune --expire=now"),
    Row(settings: ["gpg.ssh.defaultKeyCommand"], command: "signing", setup: "git config gpg.ssh.defaultKeyCommand $M", control: "git -c gpg.format=ssh commit -S -qm x --allow-empty"),
    Row(settings: ["interactive.diffFilter"], command: "add -p", setup: "git config interactive.diffFilter $M", control: "echo q | git -c color.ui=always add -p"),
    Row(settings: ["trailer.<key-alias>.cmd"], command: "commit --trailer and interpret-trailers", setup: "git config trailer.t.key T; git config trailer.t.cmd $M", control: "echo x | git interpret-trailers --trailer t=y"),
    Row(settings: ["trailer.<key-alias>.command"], command: "commit --trailer and interpret-trailers", setup: "git config trailer.u.key U; git config trailer.u.command $M", control: "echo x | git interpret-trailers --trailer u=y"),
    Row(settings: ["merge.<driver>.driver"], command: "merge, stash pop and rebase", setup: "echo '*.txt merge=d' > .git/info/attributes; git config merge.d.driver $M", control: "git checkout -qf other; git merge main"),
    Row(settings: ["merge.tool", "merge.guitool", "mergetool.<tool>.cmd"], command: "mergetool", setup: "git config merge.tool t; git config merge.guitool t; git config mergetool.t.cmd $M", control: "rm .git/info/attributes; git checkout -qf other; git merge main; git mergetool -y"),
    Row(settings: ["mergetool.<tool>.path"], command: "mergetool", setup: "git config mergetool.vimdiff.path $M", control: "rm .git/info/attributes; git checkout -qf other; git merge main; git mergetool -y -t vimdiff"),
    Row(settings: ["diff.tool", "diff.guitool", "difftool.<tool>.cmd"], command: "difftool", setup: "git config diff.tool t; git config diff.guitool t; git config difftool.t.cmd $M", control: "git difftool -y"),
    Row(settings: ["difftool.<tool>.path"], command: "difftool", setup: "git config difftool.vimdiff.path $M", control: "git difftool -y -t vimdiff"),
    Row(settings: ["man.viewer", "man.<tool>.cmd"], command: "help", setup: "git config man.viewer t; git config man.t.cmd $M", control: "git help -m git"),
    Row(settings: ["man.<tool>.path"], command: "help", setup: "git config man.man.path $M", control: "git config --unset-all man.viewer; git config man.viewer man; git help -m git"),
    Row(settings: ["web.browser", "help.browser", "browser.<tool>.cmd"], command: "help and instaweb", setup: "git config help.browser t; git config web.browser t; git config browser.t.cmd $M", control: "git web--browse http://example.invalid"),
    Row(settings: ["browser.<tool>.path"], command: "help and instaweb", setup: "git config browser.firefox.path $M", control: "git web--browse --browser=firefox http://example.invalid"),
    Row(settings: ["submodule.<name>.update"], command: "submodule update", setup: "git config submodule.inner.url ./inner; git config submodule.inner.active true; git config submodule.inner.update \"!$M\"", control: "git submodule update inner"),
    Row(settings: ["uploadpack.packObjectsHook"], command: "serving a fetch, and git ignores it in a folder's settings", setup: "git config uploadpack.packObjectsHook $M", control: nil),
    Row(settings: ["tar.<format>.command"], command: "archive", setup: "git config tar.zz.command $M", control: "git archive --format=zz HEAD"),
    Row(settings: ["imap.tunnel"], command: "imap-send", setup: "git config imap.tunnel $M", control: nil),
    Row(settings: ["instaweb.httpd", "instaweb.browser", "instaweb.modulePath"], command: "instaweb", setup: "git config instaweb.httpd $M; git config instaweb.browser $M", control: nil),
    Row(settings: ["guitool.<name>.cmd"], command: "git gui", setup: "git config guitool.t.cmd $M", control: nil),
    Row(settings: ["sendemail.toCmd", "sendemail.ccCmd", "sendemail.headerCmd", "sendemail.smtpServer"], command: "send-email", setup: "for k in toCmd ccCmd headerCmd smtpServer; do git config sendemail.$k $M; done", control: nil),
  ]

  /// Names that look like a program and are none.
  private static let noProgram: Set<String> = [
    "completion.commands", "core.fsmonitorHookVersion", "diff.<driver>.cachetextconv", "http.proxy", "rebase.abbreviateCommands",
    "remote.<name>.proxy", "http.<url>.*", "merge.<driver>.name", "gitcvs.dbDriver", "help.htmlPath",
    "advice.ignoredHook", "advice.waitingForEditor", "color.pager", "column.clean", "gc.repackFilter", "remote.<name>.partialclonefilter",
    "uploadpack.allowFilter",
  ]

  // MARK: Every read that Corc builds

  private func reads(_ number: Int) -> [[String]] {
    let copy = repo.path + "-copy"
    return [
      GitCommand.status(), GitCommand.ignoredAwareStatus(), [GitCommand.noOptionalLocks, "status", "--short"], ["diff", "--stat"],
      GitCommand.diff(path: "a.txt", staged: false), GitCommand.diff(path: "a.txt", staged: true), GitCommand.diff(path: "inner", staged: false),
      GitCommand.log(), GitCommand.stashList(), GitCommand.branchList(), GitCommand.worktreeList(), GitCommand.headReflog(),
      GitCommand.branchReflog("main"), GitCommand.trackedFilesWithTags(), GitCommand.trackedFilesWithModes(), GitCommand.deletedTrackedFiles(),
      GitCommand.showToplevel(), GitCommand.showPrefix(), GitCommand.gitCommonDir(), GitCommand.gitDir(), GitCommand.absoluteGitDir(),
      GitCommand.gitPath("index"), GitCommand.isBareRepository(), GitCommand.showSuperprojectWorkingTree(), GitCommand.verifyCommit("HEAD"),
      GitCommand.currentBranchName(), GitCommand.branchExists("main"), GitCommand.branchRefs(under: ""), GitCommand.worktreeOnlyRefs(),
      GitCommand.checkRefFormat(branch: "x"), GitCommand.isAncestor("HEAD", of: "HEAD"), GitCommand.commitCount(from: "HEAD", to: "HEAD"),
      GitCommand.pathExists("a.txt", inCommit: "HEAD"), GitCommand.version(), ["rev-parse", "--git-dir"], ["rev-parse", "--verify", "-q", "HEAD"],
      GitCommand.createBranchRef("made\(number)", at: "HEAD"), GitCommand.deleteBranch("made\(number)", ifAt: "HEAD"),
      GitCommand.worktreeLock(path: copy, reason: "r"), GitCommand.worktreeUnlock(path: copy),
    ]
  }

  private func hitNames() -> Set<String> {
    let text = (try? String(contentsOf: hits, encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(at: hits)
    return Set(text.split(separator: "\n").map(String.init))
  }

  /// Runs every read, and returns the ones that failed.
  @discardableResult
  private func expectQuietReads(_ number: Int, _ name: String) async throws -> [String] {
    var failed: [String] = []
    for arguments in reads(number) + [GitCommand.commitsOnNoRef(limit: 5)] {
      if ["status", "diff"].contains(GitFolderPrograms.Parts(arguments).command) { try touch(repo) }
      _ = hitNames()
      let shown = arguments.joined(separator: " ")
      let input = arguments.contains("--stdin") ? Data("HEAD\n".utf8) : nil
      do { _ = try await runner.run(arguments, in: repo, standardInput: input) } catch { failed.append(shown) }
      let ran = hitNames()
      XCTAssertEqual(ran, [], "\(name): \(shown) started the folder's program")
    }
    return failed
  }

  private func prepare(_ name: String) throws {
    repo = root.appendingPathComponent(name, isDirectory: true)
    try makeRepository(at: repo)
    XCTAssertEqual(try shell("git worktree add -q '\(repo.path)-copy' -b copy", in: repo), 0)
  }

  private func setUp(_ row: Row, number: Int) throws -> String {
    let name = "m\(number)"
    let mine = root.appendingPathComponent(name).path
    try FileManager.default.copyItem(atPath: marker, toPath: mine)
    let status = try shell(
      "set -e; M='\(mine)'; mk() { mkdir \"$1\"; (cd \"$1\"; git init -q; echo one > a.txt; echo two > b.txt; git add .; git commit -qm first); }\n" + row.setup,
      in: repo)
    XCTAssertEqual(status, 0, "\(row.settings): setup")
    return name
  }

  func testNoReadStartsAProgramThatASettingNames() async throws {
    let tools = root.appendingPathComponent("tools").path
    try FileManager.default.createDirectory(atPath: tools, withIntermediateDirectories: true)
    searchPath = tools + ":" + searchPath
    let hasHooks = try await hasConfiguredHooks()
    for (number, row) in Self.reached.enumerated() where hasHooks || row.settings != ["hook.<friendly-name>.command"] {
      try prepare("r\(number)")
      let name = try setUp(row, number: number)
      try touch(repo)
      if row.settings == ["diff.submodule"] { try touch(repo.appendingPathComponent("inner")) }
      _ = hitNames()
      try shell(try XCTUnwrap(row.control), in: repo)
      XCTAssertTrue(hitNames().contains { $0.hasSuffix(name) || ["post-index-change"].contains($0) }, "\(row.settings): the control did not start it")
      try await expectQuietReads(number, "\(row.settings)")
    }
  }

  /// All of these settings at once. Each control runs in a copy of the folder.
  func testNoReadUsesTheProgramsOfOtherCommands() async throws {
    try prepare("all")
    XCTAssertEqual(
      try shell(
        """
        set -e; git init -q inner; cd inner; echo one > a.txt; git add .; git commit -qm first; cd ..
        printf '[submodule "inner"]\\npath = inner\\nurl = ./inner\\n' > .gitmodules; git -c advice.addEmbeddedRepo=false add .; git commit -qm sub
        git -C inner commit -q --allow-empty -m next
        git checkout -qb other; echo theirs > b.txt; git commit -qam theirs; git checkout -q main; echo ours > b.txt; git commit -qm ours b.txt
        """, in: repo), 0)
    var names: [String] = []
    for (number, row) in Self.notReached.enumerated() { names.append(try setUp(row, number: number)) }
    for (row, name) in zip(Self.notReached, names) {
      guard let control = row.control else { continue }
      let copy = root.appendingPathComponent("control-" + name)
      try FileManager.default.copyItem(at: repo, to: copy)
      XCTAssertEqual(try shell("echo more >> a.txt", in: copy), 0)
      _ = hitNames()
      try shell(control, in: copy)
      XCTAssertTrue(hitNames().contains(name), "\(row.settings): the control did not start it")
    }
    let failed = try await expectQuietReads(0, "all")
    XCTAssertEqual(failed, [], "a read that fails proves nothing")
  }

  // MARK: Other Git versions

  /// `Scripts/gate.sh` sets it: a setting that the table does not know then fails on every Git version.
  private static let strictVariable = "CORC_STRICT_GIT_SETTINGS"

  private enum TableCheck: Equatable { case complete, skip(String), fail(String) }

  /// A later git can bring a setting that names a program. On a Git version that nobody checked, that is news for
  /// the maintainer, not a fault in the visitor's copy.
  private func checkTable(isStrict: Bool) async throws -> TableCheck {
    let list = try await runner.run(["--no-pager", "help", "--config"], in: repo).standardOutput
    let all = String(decoding: list, as: UTF8.self).split(separator: "\n").map(String.init).filter { $0.contains(".") && !$0.contains(" ") }
    XCTAssertGreaterThan(all.count, 500)
    let endings = [
      "cmd", "command", "commands", "program", "hook", "helper", "editor", "pager", "askpass", "proxy", "driver", "clean", "smudge", "process",
      "textconv", "external", "tunnel", "browser", "httpd", "viewer", "tool", "vcs", "uploadpack", "receivepack", "filter", "fsmonitor", "hookspath",
      ">.path", "alias.*", "pager.<cmd>", "smtpserver", "sort", "showsignature",
    ]
    let known = Set((Self.reached + Self.notReached).flatMap(\.settings)).union(Self.noProgram)
    let missing = all.filter { name in endings.contains { name.lowercased().hasSuffix($0) } && !known.contains(name) }
    guard !missing.isEmpty else { return .complete }
    let version = try await gitVersion()
    let message = "Git \(version) lists settings that Corc was not checked against: \(missing.joined(separator: ", ")). "
    guard isStrict || Self.checkedGitVersions.contains(version) else {
      return .skip(message + "Corc was checked with Git \(Self.checkedGitVersions.joined(separator: " and ")).")
    }
    return .fail(
      message + "For each one, find out if a read can start its program, then add it to `reached`, `notReached` or `noProgram` in this file.")
  }

  func testTheTableNamesEveryProgramSettingOfThisGit() async throws {
    switch try await checkTable(isStrict: ProcessInfo.processInfo.environment[Self.strictVariable] == "1") {
    case .complete: break
    case .skip(let message): throw XCTSkip(message)
    case .fail(let message): XCTFail(message)
    }
  }

  func testAnUnknownSettingOfAnotherGitSkipsUnlessTheGateAsks() async throws {
    let original = searchPath
    for version in ["2.39.5 (Apple Git-154)", "2.56.0", "3.0.1"] {
      searchPath = original
      try pretendGit(version, listing: ["zeta.<name>.command"])
      guard case .skip(let message) = try await checkTable(isStrict: false) else { return XCTFail("\(version): no skip") }
      XCTAssertTrue(message.contains("zeta.<name>.command") && message.contains("2.54 and 2.55"), message)
      guard case .fail(let alarm) = try await checkTable(isStrict: true) else { return XCTFail("\(version): no failure in the gate") }
      XCTAssertTrue(alarm.contains("zeta.<name>.command") && alarm.contains("add it to"), alarm)
    }
    searchPath = original
    try pretendGit("2.55.0", listing: ["zeta.<name>.command"])
    guard case .fail = try await checkTable(isStrict: false) else { return XCTFail("a checked version must fail") }
  }

  func testTheGateAsksForTheAlarm() throws {
    var folder = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { folder.deleteLastPathComponent() }
    let gate = try String(contentsOf: folder.appendingPathComponent("Scripts/gate.sh"), encoding: .utf8)
    XCTAssertTrue(gate.contains("\nexport \(Self.strictVariable)=1\n"))
  }

  func testOnlyGitBefore254SkipsTheHooksInSettings() async throws {
    let original = searchPath
    for (version, expected) in [("2.39.5 (Apple Git-154)", false), ("2.53.9", false), ("2.54.0", true), ("2.100.1", true), ("3.0.0", true)] {
      searchPath = original
      try pretendGit(version)
      let has = try await hasConfiguredHooks()
      XCTAssertEqual(has, expected, version)
    }
  }
}
