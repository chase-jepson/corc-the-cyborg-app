import XCTest
import CommandOSShell
import GitPanelCore
@testable import WorktreeCore

/// Real-git integration tests: the REAL `GitCommandRunner` against throwaway repositories under the
/// system temp directory (which lives under /var → /private/var, so canonical paths are exercised
/// for free). Each test gets one container folder holding the repo AND its `.worktrees` sibling,
/// removed in tearDown.
final class WorktreeCreatorIntegrationTests: XCTestCase {
  private var container: URL!

  override func setUpWithError() throws {
    container = FileManager.default.temporaryDirectory.appendingPathComponent("worktreecore-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: container)
  }

  // MARK: - Helpers

  private func makeRepo(named name: String = "repo", withCommit: Bool = true) throws -> URL {
    let repo = container.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try shell("git init -q -b main", in: repo)
    try shell("git config user.email test@example.com && git config user.name Test", in: repo)
    if withCommit {
      try "hello".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
      try shell("git add -A && git commit -q -m base", in: repo)
    }
    return repo
  }

  /// Test scaffolding only. Strips GIT_* exactly like the runner does, for the same reason: an
  /// ambient GIT_DIR (e.g. from a pre-push hook running this suite) would redirect these commands
  /// onto the real repository.
  @discardableResult
  private func shell(_ command: String, in directory: URL) throws -> String {
    try Self.shell(command, in: directory)
  }

  @discardableResult
  private static func shell(_ command: String, in directory: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = directory
    process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw NSError(domain: "shell", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: command])
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The production initializer (real runner, GIT_* stripped, C locale).
  private func creator(environment: [String: String] = ProcessInfo.processInfo.environment) -> WorktreeCreator {
    WorktreeCreator(launchEnvironment: ProcessLaunchEnvironment(base: environment))
  }

  /// The real runner, plus a "racer" that runs once, right before the first git call starting with
  /// `trigger` — a deterministic stand-in for another process acting between two of our steps.
  private func racingCreator(before trigger: [String], racer: @escaping @Sendable () throws -> Void) -> WorktreeCreator {
    let real = GitCommandRunner(
      launchEnvironment: ProcessLaunchEnvironment(base: ProcessInfo.processInfo.environment),
      environmentOverrides: WorktreeCreator.gitEnvironmentOverrides)
    return WorktreeCreator(runner: InterposingRunner(base: real, trigger: trigger, racer: racer))
  }

  private func cosBranches(in repo: URL) throws -> String {
    try shell("git for-each-ref '--format=%(refname)' refs/heads/cos/", in: repo)
  }

  private func worktreeCount(in repo: URL) throws -> String {
    try shell("git worktree list --porcelain | grep -c '^worktree '", in: repo)
  }

  private func request(_ folder: URL, task: String? = "Fix login") -> WorktreeRequest {
    WorktreeRequest(projectFolder: folder, taskName: task, provider: "claude", date: Date(), random: "ab12")
  }

  private func expectCreateError(_ expected: WorktreeError, for folder: URL, file: StaticString = #filePath, line: UInt = #line) async {
    do {
      _ = try await creator().create(request(folder))
      XCTFail("expected \(expected)", file: file, line: line)
    } catch {
      XCTAssertEqual(error as? WorktreeError, expected, file: file, line: line)
    }
  }

  private var canonicalContainer: String { PathIdentity.canonical(container.path) }

  // MARK: - Create

  func testCreatesBranchAtHeadShaAndChecksItOutInASiblingFolder() async throws {
    let repo = try makeRepo()
    let head = try shell("git rev-parse HEAD", in: repo)

    let created = try await creator().create(request(repo))

    XCTAssertEqual(created.branch, "cos/fix-login")
    XCTAssertEqual(created.baseCommit, head)
    XCTAssertEqual(created.baseBranch, "main")
    XCTAssertEqual(created.path, canonicalContainer + "/repo.worktrees/fix-login")
    XCTAssertEqual(created.launchDirectory, created.path)
    XCTAssertEqual(created.repositoryToplevel, canonicalContainer + "/repo")
    XCTAssertEqual(try shell("git rev-parse refs/heads/cos/fix-login", in: repo), head)
    XCTAssertEqual(try shell("git rev-parse HEAD", in: URL(fileURLWithPath: created.path)), created.baseCommit)
    XCTAssertEqual(try shell("git symbolic-ref --short HEAD", in: URL(fileURLWithPath: created.path)), "cos/fix-login")
    XCTAssertTrue(FileManager.default.fileExists(atPath: created.path + "/README.md"))
  }

  /// FileManager's temp dir is /var/folders/… — a symlink into /private/var. The stored path must
  /// be the real one. (git ≥ 2.36 already reports real paths, so this real-git test alone cannot go
  /// red by reverting our canonicalization — the fake-runner twin
  /// `WorktreeCreatorTests.testNonCanonicalCommonDirStillYieldsCanonicalPaths` is the revert-checked guard.)
  func testStoredPathIsCanonicalPrivateVar() async throws {
    XCTAssertTrue(container.path.hasPrefix("/var/"), "precondition: temp dir is under the /var symlink")
    let repo = try makeRepo()
    let created = try await creator().create(request(repo))
    XCTAssertTrue(created.path.hasPrefix("/private/var/"), created.path)
    XCTAssertEqual(created.path, PathIdentity.canonical(created.path))
  }

  func testNonRepositoryIsRefused() async throws {
    let plain = container.appendingPathComponent("plain")
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    await expectCreateError(.notAGitRepository, for: plain)
  }

  func testEmptyRepositoryIsRefused() async throws {
    let repo = try makeRepo(withCommit: false)
    await expectCreateError(.noCommitsYet, for: repo)
    XCTAssertFalse(FileManager.default.fileExists(atPath: container.appendingPathComponent("repo.worktrees").path))
  }

  func testExistingFolderMovesToNextSuffix() async throws {
    let repo = try makeRepo()
    let occupied = container.appendingPathComponent("repo.worktrees/Fix-Login")
    try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: true)

    let created = try await creator().create(request(repo))

    XCTAssertEqual(created.branch, "cos/fix-login-2")
    XCTAssertEqual(created.path, canonicalContainer + "/repo.worktrees/fix-login-2")
  }

  func testExistingBranchMovesToNextSuffix() async throws {
    let repo = try makeRepo()
    try shell("git branch cos/fix-login", in: repo)
    let created = try await creator().create(request(repo))
    XCTAssertEqual(created.branch, "cos/fix-login-2")
  }

  /// ⟲ Review P3: an agent whose task is named like a playbook's copy ("playbook-security") made its
  /// copy at `cos/playbook-security`, so the playbook's own run then got `playbook-security-2`. Now
  /// the agent's copy is `claude-playbook-security`, and the playbook keeps its name.
  func testAnAgentNeverTakesAPlaybookCopysName() async throws {
    let repo = try makeRepo()
    let agent = try await creator().create(request(repo, task: "playbook-security"))
    let playbook = try await creator().create(
      WorktreeRequest(
        projectFolder: repo, taskName: "playbook-security", provider: "claude", date: Date(), random: "ab12",
        isPlaybookCopy: true))
    XCTAssertEqual(agent.branch, "cos/claude-playbook-security")
    XCTAssertEqual(agent.path, canonicalContainer + "/repo.worktrees/claude-playbook-security")
    XCTAssertEqual(playbook.branch, "cos/playbook-security")
    XCTAssertEqual(playbook.path, canonicalContainer + "/repo.worktrees/playbook-security")
  }

  func testSubfolderProjectLaunchesInTheSameSubfolder() async throws {
    let repo = try makeRepo()
    let subfolder = repo.appendingPathComponent("apps/web")
    try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
    try "x".write(to: subfolder.appendingPathComponent("index.ts"), atomically: true, encoding: .utf8)
    try shell("git add -A && git commit -q -m web", in: repo)

    let created = try await creator().create(request(subfolder))

    XCTAssertEqual(created.path, canonicalContainer + "/repo.worktrees/fix-login")
    XCTAssertEqual(created.launchDirectory, created.path + "/apps/web")
    XCTAssertTrue(FileManager.default.fileExists(atPath: created.launchDirectory + "/index.ts"))
  }

  func testProjectThatIsALinkedWorktreeUsesTheCommonRepositoryForTheRoot() async throws {
    let repo = try makeRepo()
    let linked = container.appendingPathComponent("other-checkout")
    try shell("git worktree add -q -b feature \(linked.path)", in: repo)

    let created = try await creator().create(request(linked))

    XCTAssertEqual(created.path, canonicalContainer + "/repo.worktrees/fix-login")
    XCTAssertEqual(created.repositoryToplevel, canonicalContainer + "/repo")
    XCTAssertEqual(created.baseBranch, "feature")
    XCTAssertFalse(FileManager.default.fileExists(atPath: container.appendingPathComponent("other-checkout.worktrees").path))
  }

  /// An ambient GIT_DIR pointing at a DIFFERENT real repository must not redirect the worktree
  /// there. (Revert-checked by disabling GitCommandRunner's GIT_* strip.)
  func testAmbientGitDirDoesNotRedirectTheWorktree() async throws {
    let repo = try makeRepo()
    let decoy = try makeRepo(named: "decoy")
    var hostile = ProcessInfo.processInfo.environment
    hostile["GIT_DIR"] = decoy.appendingPathComponent(".git").path

    let created = try await creator(environment: hostile).create(request(repo))

    XCTAssertEqual(created.repositoryToplevel, canonicalContainer + "/repo")
    XCTAssertEqual(try shell("git for-each-ref '--format=%(refname)' refs/heads/cos/", in: repo), "refs/heads/cos/fix-login")
    XCTAssertEqual(try shell("git for-each-ref '--format=%(refname)' refs/heads/cos/", in: decoy), "")
    XCTAssertEqual(try shell("git worktree list --porcelain | grep -c '^worktree '", in: decoy), "1")
  }

  // MARK: - Rollback

  func testRollbackLeavesNoFolderAndNoBranch() async throws {
    let repo = try makeRepo()
    let creator = creator()
    let created = try await creator.create(request(repo))

    try await creator.rollback(created)

    XCTAssertFalse(FileManager.default.fileExists(atPath: created.path))
    XCTAssertEqual(try shell("git for-each-ref '--format=%(refname)' refs/heads/cos/", in: repo), "")
    XCTAssertEqual(try shell("git worktree list --porcelain | grep -c '^worktree '", in: repo), "1")
  }

  func testRollbackRefusesWhenTheBranchMovedAndKeepsEverything() async throws {
    let repo = try makeRepo()
    let creator = creator()
    let created = try await creator.create(request(repo))
    try shell("git commit -q --allow-empty -m agent-work", in: URL(fileURLWithPath: created.path))

    do {
      try await creator.rollback(created)
      XCTFail("expected rollbackFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .rollbackFailed(path: created.path))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))
    XCTAssertNotEqual(try shell("git rev-parse refs/heads/cos/fix-login", in: repo), created.baseCommit)
  }

  /// A plain `git worktree remove` deletes gitignored files without complaint. Rollback must refuse
  /// instead, keeping the folder, the ignored file, and the branch.
  func testRollbackRefusesWhenTheWorktreeHoldsAnIgnoredFile() async throws {
    let repo = try makeRepo()
    try "secret.env\n".write(to: repo.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
    let creator = creator()
    let created = try await creator.create(request(repo))
    let secret = URL(fileURLWithPath: created.path).appendingPathComponent("secret.env")
    try "local only".write(to: secret, atomically: true, encoding: .utf8)
    XCTAssertEqual(try shell("git status --porcelain", in: URL(fileURLWithPath: created.path)), "", "precondition: file is ignored")

    do {
      try await creator.rollback(created)
      XCTFail("expected rollbackFailed")
    } catch {
      XCTAssertEqual(error as? WorktreeError, .rollbackFailed(path: created.path))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: secret.path))
    XCTAssertEqual(try shell("git rev-parse refs/heads/cos/fix-login", in: repo), created.baseCommit)
  }

  // MARK: - Failed worktree add

  /// A failing post-checkout hook makes `worktree add` exit 1 AFTER the worktree and branch exist.
  /// create must clean both up, and a retry must not pile up -2, -3 orphans.
  func testFailingPostCheckoutHookLeavesNoWorktreeAndNoBranch() async throws {
    let repo = try makeRepo()
    let hooks = repo.appendingPathComponent(".git/hooks")
    let hook = hooks.appendingPathComponent("post-checkout")
    try "#!/bin/sh\necho hook boom >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    // Absolute hooksPath: a global core.hooksPath on this machine would otherwise bypass .git/hooks.
    try shell("git config core.hooksPath '\(hooks.path)'", in: repo)

    for _ in 0..<2 {
      do {
        _ = try await creator().create(request(repo))
        XCTFail("expected createFailed")
      } catch let error as WorktreeError {
        guard case let .createFailed(standardError, hookFailed) = error else { return XCTFail("expected createFailed, got \(error)") }
        XCTAssertTrue(standardError.contains("hook boom"))
        XCTAssertTrue(hookFailed)
        XCTAssertTrue(error.message.hasPrefix("Couldn't finish creating the copy: a git hook failed."), error.message)
      }
    }

    XCTAssertEqual(try shell("git for-each-ref '--format=%(refname)' refs/heads/cos/", in: repo), "")
    XCTAssertEqual(try shell("git worktree list --porcelain | grep -c '^worktree '", in: repo), "1")
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: container.appendingPathComponent("repo.worktrees").path)) ?? []
    XCTAssertEqual(leftovers, [])
  }

  /// `worktree add` fails before checkout when the copies folder is a FILE — but git has already
  /// created the branch. create must compare-and-delete it.
  /// §3c R3: a hung post-checkout hook is stopped at the timeout — hook included — and the checked
  /// out copy is rolled back like any failed hook.
  func testHungPostCheckoutHookIsStoppedAndLeavesNoWorktreeAndNoBranch() async throws {
    let repo = try makeRepo()
    let seconds = "41.\(Int.random(in: 100...999))"
    let hooks = repo.appendingPathComponent(".git/hooks")
    let hook = hooks.appendingPathComponent("post-checkout")
    try "#!/bin/sh\nsleep \(seconds)\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    try shell("git config core.hooksPath '\(hooks.path)'", in: repo)
    let runner = GitCommandRunner(
      launchEnvironment: ProcessLaunchEnvironment(base: ProcessInfo.processInfo.environment),
      environmentOverrides: WorktreeCreator.gitEnvironmentOverrides)
    let startedAt = Date()

    do {
      _ = try await WorktreeCreator(runner: runner, addTimeout: .seconds(1)).create(request(repo))
      XCTFail("expected createFailed")
    } catch let error as WorktreeError {
      guard case let .createFailed(standardError, _) = error else { return XCTFail("expected createFailed, got \(error)") }
      XCTAssertTrue(standardError.contains("didn't finish within 1 second,"), standardError)
    }

    XCTAssertLessThan(Date().timeIntervalSince(startedAt), 15)
    XCTAssertEqual(try cosBranches(in: repo), "")
    XCTAssertEqual(try shell("git worktree list --porcelain | grep -c '^worktree '", in: repo), "1")
    XCTAssertEqual(try shell("pgrep -f 'sleep \(seconds)' || true", in: repo), "", "the hook must be stopped")
  }

  /// Review M1: a hook that backgrounds a child leaves git's pipes open after a SUCCESSFUL add. That
  /// must stay a success — not wait out the child, time out falsely, and roll the good copy back.
  func testHookThatBackgroundsAChildStillGivesASuccessfulCopy() async throws {
    let repo = try makeRepo()
    let seconds = "9.\(Int.random(in: 100...999))"
    let hooks = repo.appendingPathComponent(".git/hooks")
    let hook = hooks.appendingPathComponent("post-checkout")
    try "#!/bin/sh\nsleep \(seconds) &\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    try shell("git config core.hooksPath '\(hooks.path)'", in: repo)
    let runner = GitCommandRunner(
      launchEnvironment: ProcessLaunchEnvironment(base: ProcessInfo.processInfo.environment),
      environmentOverrides: WorktreeCreator.gitEnvironmentOverrides)
    let startedAt = Date()

    let created = try await WorktreeCreator(runner: runner, addTimeout: .seconds(3)).create(request(repo))

    XCTAssertLessThan(Date().timeIntervalSince(startedAt), 3)
    XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))
    XCTAssertEqual(try cosBranches(in: repo), "refs/heads/cos/fix-login")
  }

  /// §3c R2: cancelled once the branch exists → the add still finishes, then everything is rolled
  /// back, and the caller sees `CancellationError`.
  func testCancelAfterTheBranchExistsLeavesNoWorktreeAndNoBranch() async throws {
    let repo = try makeRepo()
    let creator = racingCreator(before: ["update-ref"]) { withUnsafeCurrentTask { $0?.cancel() } }
    do {
      _ = try await creator.create(request(repo))
      XCTFail("expected CancellationError")
    } catch {
      XCTAssertTrue(error is CancellationError, "got \(error)")
    }
    XCTAssertEqual(try cosBranches(in: repo), "")
    XCTAssertEqual(try shell("git worktree list --porcelain | grep -c '^worktree '", in: repo), "1")
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: container.appendingPathComponent("repo.worktrees").path)) ?? []
    XCTAssertEqual(leftovers, [])
  }

  func testAddFailingBeforeCheckoutLeavesNoBranch() async throws {
    let repo = try makeRepo()
    try "not a folder".write(to: container.appendingPathComponent("repo.worktrees"), atomically: true, encoding: .utf8)

    do {
      _ = try await creator().create(request(repo))
      XCTFail("expected createFailed")
    } catch let error as WorktreeError {
      guard case .createFailed = error else { return XCTFail("expected createFailed, got \(error)") }
    }
    XCTAssertEqual(try shell("git for-each-ref '--format=%(refname)' refs/heads/cos/", in: repo), "")
  }

  // MARK: - Preflight refusals on real repositories

  func testUntrackedProjectSubfolderIsRefusedBeforeAnythingIsCreated() async throws {
    let repo = try makeRepo()
    let scratch = repo.appendingPathComponent("scratch")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    try "x".write(to: scratch.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

    await expectCreateError(.projectFolderNotCommitted, for: scratch)
    XCTAssertEqual(try shell("git for-each-ref '--format=%(refname)' refs/heads/cos/", in: repo), "")
    XCTAssertFalse(FileManager.default.fileExists(atPath: container.appendingPathComponent("repo.worktrees").path))
  }

  func testIgnoredProjectSubfolderIsRefused() async throws {
    let repo = try makeRepo()
    try "build/\n".write(to: repo.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
    let build = repo.appendingPathComponent("build")
    try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
    await expectCreateError(.projectFolderNotCommitted, for: build)
  }

  func testBareRepositoryIsNamedAsBare() async throws {
    let bare = container.appendingPathComponent("bare.git")
    try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
    try shell("git init -q --bare", in: bare)
    await expectCreateError(.unsupportedRepository(.bareRepository), for: bare)
  }

  /// ⟲ review-nits L4/L5: a repository CommandOS can't copy is refused with its real kind: a bare
  /// repository (or a folder in one), a folder that uses one through its `.git` file (the
  /// `proj/.bare` layout), a checkout of one, a submodule, or Git data kept in another folder.
  func testARepositoryCommandOSCantCopyIsNamedByItsKind() async throws {
    let source = try makeRepo(named: "source")
    let bare = container.appendingPathComponent("bare.git")
    try shell("git clone -q --bare '\(source.path)' '\(bare.path)'", in: container)
    let checkout = container.appendingPathComponent("bare-checkout")
    try shell("git worktree add -q '\(checkout.path)' main", in: bare)
    let project = container.appendingPathComponent("project")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    try shell("git clone -q --bare '\(source.path)' .bare && echo 'gitdir: ./.bare' > .git", in: project)
    let superproject = try makeRepo(named: "super")
    try shell("git -c protocol.file.allow=always submodule add -q '\(source.path)' sub", in: superproject)
    let separate = container.appendingPathComponent("separate")
    try shell(
      "git init -q -b main --separate-git-dir='\(container.appendingPathComponent("separate-data").path)' "
        + "'\(separate.path)'", in: container)

    await expectCreateError(.unsupportedRepository(.bareRepository), for: bare)
    await expectCreateError(.unsupportedRepository(.bareRepository), for: bare.appendingPathComponent("refs"))
    await expectCreateError(.unsupportedRepository(.usesBareRepository), for: project)
    await expectCreateError(.unsupportedRepository(.checkoutOfBareRepository), for: checkout)
    await expectCreateError(.unsupportedRepository(.submodule), for: superproject.appendingPathComponent("sub"))
    await expectCreateError(.unsupportedRepository(.gitDataElsewhere), for: separate)
  }

  // MARK: - Races (review round 2 probes)

  /// Probe A: another process creates `cos/fix-login` between our preflight and our branch creation.
  /// Our create-only branch creation fails; their branch must survive untouched.
  func testRacingBranchIsNeverDeleted() async throws {
    let repo = try makeRepo()
    let creator = racingCreator(before: ["update-ref"]) { try Self.shell("git branch cos/fix-login", in: repo) }

    do {
      _ = try await creator.create(request(repo))
      XCTFail("expected createFailed")
    } catch let error as WorktreeError {
      guard case .createFailed(_, hookFailed: false) = error else { return XCTFail("expected createFailed, got \(error)") }
    }
    XCTAssertEqual(try cosBranches(in: repo), "refs/heads/cos/fix-login", "their branch must survive")
    XCTAssertEqual(try worktreeCount(in: repo), "1")
  }

  /// Probe B: another process runs a full `worktree add -b cos/fix-login` at our path first.
  /// Their worktree and branch must survive untouched.
  func testRacingWorktreeOnOurBranchAndPathIsNeverRolledBack() async throws {
    let repo = try makeRepo()
    let target = container.appendingPathComponent("repo.worktrees/fix-login").path
    let creator = racingCreator(before: ["update-ref"]) {
      try Self.shell("git worktree add -q -b cos/fix-login '\(target)'", in: repo)
    }

    do {
      _ = try await creator.create(request(repo))
      XCTFail("expected createFailed")
    } catch is WorktreeError {}
    XCTAssertTrue(FileManager.default.fileExists(atPath: target + "/README.md"), "their worktree must survive")
    XCTAssertEqual(try cosBranches(in: repo), "refs/heads/cos/fix-login")
    XCTAssertEqual(try worktreeCount(in: repo), "2")
  }

  /// Probe B': another worktree (their own branch) lands at our path after our branch exists.
  /// Theirs is untouched; only our branch is removed.
  func testRacingWorktreeAtOurPathOnAnotherBranchIsLeftAlone() async throws {
    let repo = try makeRepo()
    let target = container.appendingPathComponent("repo.worktrees/fix-login").path
    let creator = racingCreator(before: ["worktree", "add"]) {
      try Self.shell("git worktree add -q -b theirs '\(target)'", in: repo)
    }

    do {
      _ = try await creator.create(request(repo))
      XCTFail("expected createBlockedByExistingFolder")
    } catch let error as WorktreeError {
      XCTAssertEqual(error, .createBlockedByExistingFolder(
        path: PathIdentity.canonical(target), leftoverBranch: nil, standardError: Self.standardError(of: error)))
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: target + "/README.md"))
    XCTAssertEqual(try shell("git rev-parse --abbrev-ref HEAD", in: URL(fileURLWithPath: target)), "theirs")
    XCTAssertEqual(try cosBranches(in: repo), "")
  }

  /// Probe C: a plain folder with the user's notes appears at our path after preflight. It is never
  /// called a leftover, never touched, and our own branch is removed.
  func testRacingFolderIsLeftAloneAndNotCalledALeftover() async throws {
    let repo = try makeRepo()
    let target = container.appendingPathComponent("repo.worktrees/fix-login")
    let racer: @Sendable () throws -> Void = {
      try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
      try "my notes".write(to: target.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    }
    let creator = racingCreator(before: ["worktree", "add"], racer: racer)

    do {
      _ = try await creator.create(request(repo))
      XCTFail("expected createBlockedByExistingFolder")
    } catch let error as WorktreeError {
      guard case let .createBlockedByExistingFolder(path, leftoverBranch, _) = error else {
        return XCTFail("expected createBlockedByExistingFolder, got \(error)")
      }
      XCTAssertEqual(path, PathIdentity.canonical(target.path))
      XCTAssertNil(leftoverBranch)
      XCTAssertTrue(error.message.contains("left that folder alone"), error.message)
      XCTAssertFalse(error.message.contains("may still exist"), error.message)
    }
    XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("notes.txt"), encoding: .utf8), "my notes")
    XCTAssertEqual(try cosBranches(in: repo), "")
  }

  /// Probe D: two real concurrent creates with the same task name, repeated. Both must succeed on
  /// different leaves, and neither may undo the other.
  func testConcurrentCreatesWithTheSameNameBothSucceedAndNeitherUndoesTheOther() async throws {
    let repo = try makeRepo()
    let creator = creator()
    for round in 0..<Self.concurrentRounds {
      let sameRequest = request(repo, task: "race \(round)")
      async let first = creator.create(sameRequest)
      async let second = creator.create(sameRequest)
      let results = try await [first, second]

      XCTAssertEqual(Set(results.map(\.branch)), ["cos/race-\(round)", "cos/race-\(round)-2"], "round \(round)")
      for created in results {
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path + "/README.md"), "round \(round): \(created.path)")
        XCTAssertEqual(try shell("git rev-parse --abbrev-ref HEAD", in: URL(fileURLWithPath: created.path)), created.branch)
      }
    }
  }

  private static let concurrentRounds = 10

  // MARK: - Environment

  /// `status.showStash=true` plus a stash made every rollback refuse (`# stash 1` header).
  func testRollbackSucceedsWithShowStashConfiguredAndAStashPresent() async throws {
    let repo = try makeRepo()
    try shell("git config status.showStash true", in: repo)
    try "edited".write(to: repo.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try shell("git stash -q", in: repo)
    let creator = creator()
    let created = try await creator.create(request(repo))

    try await creator.rollback(created)

    XCTAssertFalse(FileManager.default.fileExists(atPath: created.path))
    XCTAssertEqual(try cosBranches(in: repo), "")
  }

  /// Homebrew git ships Spanish: under es_MX the progress chatter would be "Preparando árbol de
  /// trabajo…" and slip past the English filter. The production creator forces the C locale.
  func testSpanishLocaleStillGivesAPlainEnglishFailureMessage() async throws {
    let repo = try makeRepo()
    let hooks = repo.appendingPathComponent(".git/hooks")
    let hook = hooks.appendingPathComponent("post-checkout")
    try "#!/bin/sh\necho boom >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    try shell("git config core.hooksPath '\(hooks.path)'", in: repo)
    var spanish = ProcessInfo.processInfo.environment
    spanish["LANG"] = "es_MX.UTF-8"
    spanish["LC_ALL"] = "es_MX.UTF-8"

    do {
      _ = try await creator(environment: spanish).create(request(repo))
      XCTFail("expected createFailed")
    } catch let error as WorktreeError {
      XCTAssertEqual(error.message, "Couldn't finish creating the copy: a git hook failed. Nothing was left behind. Git said: boom")
    }
  }

  private static func standardError(of error: WorktreeError) -> String {
    if case let .createBlockedByExistingFolder(_, _, standardError) = error { return standardError }
    return ""
  }
}

/// Real runner with a one-shot "racer" fired right before the first command matching `trigger`.
private final class InterposingRunner: GitCommandRunning, @unchecked Sendable {
  private let base: GitCommandRunner
  private let trigger: [String]
  private let racer: @Sendable () throws -> Void
  private let lock = NSLock()
  private var hasFired = false

  init(base: GitCommandRunner, trigger: [String], racer: @escaping @Sendable () throws -> Void) {
    self.base = base
    self.trigger = trigger
    self.racer = racer
  }

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    let shouldFire = lock.withLock { () -> Bool in
      guard !hasFired, arguments.starts(with: trigger) else { return false }
      hasFired = true
      return true
    }
    if shouldFire { try racer() }
    return try await base.run(arguments, in: directory, standardInput: standardInput)
  }
}
