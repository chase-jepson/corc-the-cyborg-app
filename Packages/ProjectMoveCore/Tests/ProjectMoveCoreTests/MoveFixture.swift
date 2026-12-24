import AgentStateCore
import CommandOSShell
import Darwin
import Foundation
import PlaybookCore
import PlaybookRunner
import SessionAllocation
import SessionPaneCore
import WorktreeCore
import XCTest

@testable import ProjectMoveCore

/// A world under `/private/tmp` for one test: `<root>/Parent/command-os` (the code folder, a plain folder
/// unless the test makes it a repository), its `command-os.worktrees` and `command-os-lanes` siblings, and a
/// data folder. Stored state is written through the owners' own stores and key functions only.
final class MoveFixture {
  static let rootCommit = String(repeating: "a", count: 40)

  let root: URL
  let parent: URL
  let oldRoot: URL
  let newRoot: URL
  let data: URL
  let sources: ProjectMoveSources

  init(parentName: String = "Parent") throws {
    root = URL(fileURLWithPath: "/private/tmp/pmc-\(UUID().uuidString.prefix(8))", isDirectory: true)
    parent = root.appendingPathComponent(parentName, isDirectory: true)
    oldRoot = parent.appendingPathComponent("command-os", isDirectory: true)
    newRoot = parent.appendingPathComponent("corc-the-cyborg", isDirectory: true)
    data = root.appendingPathComponent("data", isDirectory: true)
    sources = ProjectMoveSources(dataFolder: data)
    for folder in [oldRoot, worktrees, lanes, data] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  var worktrees: URL { parent.appendingPathComponent("command-os.worktrees", isDirectory: true) }
  var newWorktrees: URL { parent.appendingPathComponent("corc-the-cyborg.worktrees", isDirectory: true) }
  var lanes: URL { parent.appendingPathComponent("command-os-lanes", isDirectory: true) }

  func remove() { try? FileManager.default.removeItem(at: root) }

  func move() throws -> ProjectMove { try ProjectMove(oldRoot: oldRoot.path, newRoot: newRoot.path) }

  /// What the script does before `--go`: the code folder and its copies' folder renamed.
  func moveCodeFolder() throws {
    XCTAssertEqual(rename(oldRoot.path, newRoot.path), 0)
    XCTAssertEqual(rename(worktrees.path, newWorktrees.path), 0)
  }

  func run(identity: any RepositoryIdentityReading = StubIdentity.same) -> ProjectMoveRun {
    ProjectMoveRun(sources: sources, identity: identity, now: { Date(timeIntervalSince1970: 1_800_000_000) })
  }

  /// A run that stops right after its `count`-th recorded step named `action` (a step that fails there).
  func run(stoppingAfter action: String, count: Int = 1) -> ProjectMoveRun {
    let seen = Counter()
    return ProjectMoveRun(
      sources: sources, identity: StubIdentity.same, now: { Date(timeIntervalSince1970: 1_800_000_000) },
      afterStep: { (step: String) throws(ProjectMoveError) in
        if step == action, seen.next() == count { throw .writeFailed("test stop after \(action)", EIO) }
      })
  }

  // MARK: Records

  /// The one record in `migration/`.
  func recordFile() throws -> URL {
    let folder = data.appendingPathComponent(ProjectMoveRecord.folderName, isDirectory: true)
    let names = names(in: folder).filter { $0.hasPrefix("move-") && $0.hasSuffix(".json") }
    XCTAssertEqual(names.count, 1, "\(names)")
    return folder.appendingPathComponent(try XCTUnwrap(names.first))
  }

  func record() throws -> ProjectMoveRecord {
    try JSONDecoder().decode(ProjectMoveRecord.self, from: Data(contentsOf: try recordFile()))
  }

  /// The record as a kill leaves it: still running, no failure, and without its last `drop` steps (a kill
  /// between a step and its line in the record).
  func markKilled(dropping drop: Int = 0) throws {
    let file = try recordFile()
    var tree = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    tree["result"] = "running"
    tree["failure"] = nil
    let steps = try XCTUnwrap(tree["steps"] as? [Any])
    tree["steps"] = Array(steps.dropLast(drop))
    try JSONSerialization.data(withJSONObject: tree).write(to: file)
  }

  func planFile(_ name: String = "plan.json") -> URL { root.appendingPathComponent(name) }

  // MARK: Saved sessions

  @discardableResult
  func saveSessions(_ descriptors: [AgentSessionDescriptor]) throws -> AgentSessionDescriptorStore {
    let store = AgentSessionDescriptorStore(fileURL: sources.sessionsFile)
    try store.save(descriptors)
    return store
  }

  func session(project: String, worktree: AgentWorktree? = nil, name: String? = nil) -> AgentSessionDescriptor {
    let url = URL(fileURLWithPath: project, isDirectory: true)
    return AgentSessionDescriptor(
      id: UUID(), subscription: .claudePersonal, model: "haiku",
      project: ProjectContext(name: name ?? url.lastPathComponent, url: url),
      conversation: AgentConversation(sessionID: "s-1", startedAt: Date(timeIntervalSince1970: 1_700_000_000.25)),
      worktree: worktree, worktreeRemovedAt: nil, nameOrdinal: 2, rotationOptOut: true, nameModel: "opus")
  }

  func ownCopy(_ leaf: String, repository: String) -> AgentWorktree {
    let path = (repository + WorktreeLocation.rootSuffix) + "/" + leaf
    return AgentWorktree(
      path: path, branch: "cos/\(leaf)", baseCommit: Self.rootCommit, baseBranch: "main",
      launchDirectory: path + "/App", repositoryToplevel: repository)
  }

  // MARK: Messages

  /// `messages/<ProjectKey of project>/ledger.log`, made by the layout.
  @discardableResult
  func messageFolder(for project: String) throws -> URL {
    let layout = try AgentDataLayout(dataFolder: data)
    let key = ProjectKey(projectRoot: URL(fileURLWithPath: project, isDirectory: true))
    try layout.makeMessageFolder(key)
    FileManager.default.createFile(atPath: layout.ledgerFile(key).path, contents: Data("ledger\n".utf8))
    return layout.messageFolder(key)
  }

  // MARK: Playbooks

  var playbooks: PlaybookDataFolder { sources.playbooks }

  func key(_ repository: String, id: String = "security", subpath: String = "") -> PlaybookKey {
    PlaybookKey(repository: repository, projectSubpath: subpath, id: id)
  }

  /// `state.json` with these playbooks On, through the state store under the scheduler lock.
  func saveStates(_ keys: [PlaybookKey]) throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: playbooks))
    defer { lock.release() }
    try PlaybookStateStore(folder: playbooks).update(holding: lock) { _ in
      PlaybookStates(
        entries: keys.map {
          .init(key: $0, record: PlaybookRecord.discovered.turningOn(now: Date(timeIntervalSince1970: 1_700_000_000), spendHash: "h"))
        })
    }
  }

  /// One run of `key` made by the run store, with an own copy at `copyPath` when given (the record's copy
  /// can only be set inside PlaybookRunner, so it goes in through the record's JSON).
  @discardableResult
  func saveRun(_ key: PlaybookKey, projectFolder: String? = nil, copyPath: String? = nil) throws -> URL {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: playbooks))
    defer { lock.release() }
    let store = PlaybookRunStore(folder: playbooks, timeZone: TimeZone(identifier: "UTC")!)
    let runID = try store.makeRun(for: key, startedAt: Date(timeIntervalSince1970: 1_700_000_000), holding: lock)
    var record = PlaybookRunRecord(
      runID: runID, playbook: key, projectFolder: projectFolder ?? key.repository, trigger: .runNow, slot: nil,
      startedAt: Date(timeIntervalSince1970: 1_700_000_000.5))
    if let copyPath {
      let copy = PlaybookRunCopy(
        ownerID: UUID(),
        worktree: CreatedWorktree(
          path: copyPath, branch: "cos/run", baseCommit: Self.rootCommit, baseBranch: nil,
          launchDirectory: copyPath, repositoryToplevel: key.repository),
        status: .kept(reason: "Fence breach: \(copyPath)/App changed"))
      record = try withCopy(record, copy)
    }
    try store.save(record, holding: lock)
    return try store.runFolder(for: key, runID: runID).appendingPathComponent("run.json")
  }

  private func withCopy(_ record: PlaybookRunRecord, _ copy: PlaybookRunCopy) throws -> PlaybookRunRecord {
    var tree = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
    tree["copy"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(copy))
    return try JSONDecoder().decode(PlaybookRunRecord.self, from: JSONSerialization.data(withJSONObject: tree))
  }

  /// A held-runs index, rebuilt by the run store's own background rebuild (what a read of the held copies
  /// starts when there is none); waits up to 10 s for it.
  func rebuildHeldRunsIndex() async throws {
    let lock = try XCTUnwrap(try SchedulerLock.tryAcquire(in: playbooks))
    defer { lock.release() }
    _ = PlaybookRunStore(folder: playbooks).runsThatMayHoldCopies(rebuildingWith: lock)
    let deadline = Date().addingTimeInterval(10)
    while !FileManager.default.fileExists(atPath: playbooks.heldRunsFile.path), Date() < deadline {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    // The rebuild's own lock-held check ends a moment after the file lands.
    try await Task.sleep(nanoseconds: 200_000_000)
    XCTAssertTrue(FileManager.default.fileExists(atPath: playbooks.heldRunsFile.path), "no held-runs index")
  }

  // MARK: Reading back

  func runRecords() -> [PlaybookRunRecord] { PlaybookRunStore(folder: playbooks).allRuns().records }

  func names(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
  }

  /// Every file and folder under the data folder with its bytes' hash: "changes nothing" compares two.
  func snapshot() -> [String: String] {
    var result: [String: String] = [:]
    guard let walker = FileManager.default.enumerator(atPath: data.path) else { return result }
    while let relative = walker.nextObject() as? String {
      let path = data.path + "/" + relative
      var info = stat()
      guard lstat(path, &info) == 0 else { continue }
      if info.st_mode & S_IFMT == S_IFREG {
        result[relative] = (try? StoredProjectState.sha256(of: URL(fileURLWithPath: path))).flatMap { $0 } ?? "?"
      } else {
        result[relative] = "folder \(info.st_ino)"
      }
    }
    return result
  }
}

/// The system git for fixtures: time-bounded, no `GIT_*` from the test's environment, HOME in the test's
/// own folder (no real git config is read), a fixed author.
struct TestGit {
  let environment: [String: String]

  init(home: URL) {
    var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
    environment["HOME"] = home.path
    environment["LC_ALL"] = "C"
    self.environment = environment
  }

  @discardableResult
  func output(_ arguments: [String], in folder: URL) async throws -> String {
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/usr/bin/env"),
      arguments: ["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-C", folder.path] + arguments,
      environment: environment.merging(["GIT_CONFIG_NOSYSTEM": "1"]) { $1 }, workingDirectory: folder,
      standardInput: Data(), inputEnd: .afterInput, timeout: 30, killGrace: 1, stdoutLimit: 1 << 20, stderrLimit: 1 << 16)
    let result = await BoundedProcess().run(spec)
    let text = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard result.exitStatus == 0 else {
      throw NSError(domain: "git", code: Int(result.exitStatus ?? -1), userInfo: [
        NSLocalizedDescriptionKey: String(decoding: result.stderr, as: UTF8.self)])
    }
    return text
  }

  func run(_ arguments: [String], in folder: URL) async throws { try await output(arguments, in: folder) }
}

/// A count shared by a `@Sendable` closure.
final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  func next() -> Int { lock.withLock { value += 1; return value } }
}

/// Root commits without git: the same commit for any folder that is there, unless a test says otherwise.
struct StubIdentity: RepositoryIdentityReading {
  let commits: @Sendable (URL) -> [String]?

  static let same = StubIdentity { url in
    FileManager.default.fileExists(atPath: url.path) ? [MoveFixture.rootCommit] : nil
  }

  func rootCommits(of repository: URL) async throws(ProjectMoveError) -> [String] {
    guard let found = commits(repository) else { throw .repositoryUnreadable(repository.path, "not there") }
    return found
  }
}

/// Asserts that `body` throws exactly `expected`.
func XCTAssertMoveError<T>(
  _ expected: ProjectMoveError, file: StaticString = #filePath, line: UInt = #line,
  _ body: () async throws -> T
) async {
  do {
    _ = try await body()
    XCTFail("expected \(expected), nothing was thrown", file: file, line: line)
  } catch let error as ProjectMoveError {
    XCTAssertEqual(error, expected, file: file, line: line)
  } catch {
    XCTFail("expected \(expected), got \(error)", file: file, line: line)
  }
}
