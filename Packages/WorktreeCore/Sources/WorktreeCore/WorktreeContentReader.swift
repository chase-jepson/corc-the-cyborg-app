import Foundation
import GitPanelCore

/// Reads `WorktreeContents` from one copy: status (with ignored files), hidden files, commits only
/// this copy remembers (M2), its private refs, and submodules (L3). Read-only; every git call is
/// cancellable. Used for the inspection AND for the remover's last look right before `worktree remove`.
struct WorktreeContentReader: Sendable {
  /// How many commits-only-here to name; one is enough to block.
  private static let onlyHereSample = 5
  private static let modulesFolder = "modules"

  let runner: any GitCommandRunning

  /// `branch`: the branch removal keeps (the recorded one, or a lost copy's own); nil for a lost copy on
  /// a detached HEAD, which has none.
  func read(copy: URL, branch: String?) async throws -> WorktreeContents {
    let status = try await run(GitCommand.ignoredAwareStatus(), in: copy)
    let tagged = try await run(GitCommand.trackedFilesWithTags(), in: copy)
    let staged = try await run(GitCommand.trackedFilesWithModes(), in: copy)
    var contents = WorktreeContents.parse(status.standardOutput)
    contents.hidden = WorktreeContents.hiddenFiles(fromTaggedFiles: tagged.standardOutput) { path in
      // lstat, not stat: a skip-worktree path that is now a symlink is still something on disk.
      (try? FileManager.default.attributesOfItem(atPath: copy.appendingPathComponent(path).path)) != nil
    }
    contents.readWarnings = [status, tagged, staged].flatMap { WorktreeContents.warningLines($0.standardError) }
    contents.submodules = WorktreeContents.submodules(fromStagedFiles: staged.standardOutput)
    if contents.submodules.isEmpty, try await hasSubmoduleStore(copy) {
      contents.submodules = [Self.modulesFolder + "/"]
    }
    let headReflog = try await reflog(GitCommand.headReflog(), in: copy)
    // A deleted or renamed branch has no reflog (git exits 128): the planner blocks it as
    // branchMissing, so read it as empty here instead of failing the whole inspection.
    var branchReflog: [String] = []
    if let branch, try await branchExists(branch, in: copy) {
      branchReflog = try await reflog(GitCommand.branchReflog(branch), in: copy)
    }
    contents.onlyHereCommits = try await commitsOnNoRef(
      headReflog + branchReflog.map { "^" + $0 }, ignoringBranch: nil, in: copy)
    contents.lostIfBranchDeleted = try await commitsOnNoRef(headReflog + branchReflog, ignoringBranch: branch, in: copy)
    contents.worktreeRefs = lines(try await run(GitCommand.worktreeOnlyRefs(), in: copy).standardOutput)
    return contents
  }

  private func branchExists(_ branch: String, in copy: URL) async throws -> Bool {
    do {
      _ = try await runner.runCancellable(GitCommand.branchExists(branch), in: copy)
      return true
    } catch let failure as GitProcessFailure where failure.exitStatus == 1 {
      return false
    } catch let cancelled as CancellationError {
      throw cancelled
    } catch {
      throw WorktreeError.gitFailed(standardError: WorktreeInspector.describe(error))
    }
  }

  private func reflog(_ arguments: [String], in copy: URL) async throws -> [String] {
    Array(Set(lines(try await run(arguments, in: copy).standardOutput))).sorted()
  }

  /// Revisions go to git on stdin (H2): a reflog can hold more SHAs than a command line.
  private func commitsOnNoRef(_ revisions: [String], ignoringBranch: String?, in copy: URL) async throws -> [String] {
    guard revisions.contains(where: { !$0.hasPrefix("^") }) else { return [] }
    let input = Data((revisions.joined(separator: "\n") + "\n").utf8)
    let arguments = GitCommand.commitsOnNoRef(limit: Self.onlyHereSample, ignoringBranch: ignoringBranch)
    return lines(try await run(arguments, in: copy, standardInput: input).standardOutput)
  }

  /// A `modules/` folder in the copy's own git dir: submodules checked out there at some point.
  private func hasSubmoduleStore(_ copy: URL) async throws -> Bool {
    let gitDir = GitOutput.line(try await run(GitCommand.gitDir(), in: copy).standardOutput)
    return FileManager.default.fileExists(atPath: (gitDir as NSString).appendingPathComponent(Self.modulesFolder))
  }

  private func lines(_ data: Data) -> [String] {
    String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
  }

  private func run(_ arguments: [String], in directory: URL, standardInput: Data? = nil) async throws -> GitProcessResult {
    do {
      return try await runner.runCancellable(arguments, in: directory, standardInput: standardInput)
    } catch let cancelled as CancellationError {
      throw cancelled
    } catch {
      throw WorktreeError.gitFailed(standardError: WorktreeInspector.describe(error))
    }
  }
}
