import XCTest
import CommandOSShell
import GitPanelCore
@testable import WorktreeCore

/// A real repository in a temp folder with one real CommandOS copy made by `WorktreeCreator`, and the
/// saved-session record that owns it. Shells to git with GIT_* stripped, like the runner.
final class CleanupFixture {
  let container: URL
  let repo: URL
  let copy: CreatedWorktree
  let agentID = UUID()

  static var environment: ProcessLaunchEnvironment {
    ProcessLaunchEnvironment(base: ProcessInfo.processInfo.environment)
  }

  /// The base commit ignores `.env` and `node_modules/`, like a typical project.
  static func make(baseBranch: String = "main") async throws -> CleanupFixture {
    let container = FileManager.default.temporaryDirectory.appendingPathComponent("cleanup-\(UUID().uuidString)")
    let repo = container.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try shell(
      "git init -q -b \(baseBranch) && printf '.env\\nnode_modules/\\n' > .gitignore && echo one > file.txt"
        + " && git add . && \(commitCommand) -m base", in: repo)
    let copy = try await WorktreeCreator(launchEnvironment: environment).create(
      WorktreeRequest(projectFolder: repo, taskName: "Cleanup", provider: "claude", date: Date(), random: "ab12"))
    return CleanupFixture(container: container, repo: repo, copy: copy)
  }

  private init(container: URL, repo: URL, copy: CreatedWorktree) {
    self.container = container
    self.repo = repo
    self.copy = copy
  }

  deinit {
    try? FileManager.default.removeItem(at: container)
  }

  static let commitCommand = "git -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false commit -q"

  var copyURL: URL { URL(fileURLWithPath: copy.path) }

  var record: RecordedCopy {
    RecordedCopy(
      path: copy.path, branch: copy.branch, baseCommit: copy.baseCommit, baseBranch: copy.baseBranch,
      agentIDs: [agentID])
  }

  var recorded: RecordedCopies { .loaded([record]) }

  var inspector: WorktreeInspector { WorktreeInspector(launchEnvironment: Self.environment) }

  var remover: WorktreeRemover { WorktreeRemover(launchEnvironment: Self.environment) }

  func inspect(liveAgentIDs: Set<UUID> = [], recorded: RecordedCopies? = nil) async throws -> WorktreeInspection {
    try await inspector.inspect(
      path: copy.path, repositoryToplevel: copy.repositoryToplevel, recorded: recorded ?? self.recorded,
      liveAgentIDs: liveAgentIDs)
  }

  func plan(liveAgentIDs: Set<UUID> = []) async throws -> WorktreeCleanupPlan {
    WorktreeCleanupPlanner.plan(try await inspect(liveAgentIDs: liveAgentIDs))
  }

  /// A commit on the copy's branch, made inside the copy.
  func commitInCopy(_ name: String = "work.txt") throws {
    try shell("echo work > \(name) && git add \(name) && \(Self.commitCommand) -m work", in: copyURL)
  }

  func branchExists(_ branch: String) throws -> Bool {
    (try? shell("git rev-parse --verify --quiet refs/heads/\(branch)", in: repo)) != nil
  }

  @discardableResult
  static func shell(_ command: String, in directory: URL) throws -> String {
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

  @discardableResult
  func shell(_ command: String, in directory: URL) throws -> String {
    try Self.shell(command, in: directory)
  }
}

extension WorktreeCleanupPlan {
  var blockers: [WorktreeBlocker] {
    if case let .blocked(blockers) = self { return blockers }
    return []
  }
}
