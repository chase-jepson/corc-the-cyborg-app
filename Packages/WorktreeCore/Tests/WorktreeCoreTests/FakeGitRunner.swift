import Foundation
import GitPanelCore

/// Scripted `GitCommandRunning`: answers by exact argument array and records every call in order.
/// An unscripted command fails loudly (as a git failure), so a test never silently passes because
/// the code under test ran something unexpected.
final class FakeGitRunner: GitCommandRunning, @unchecked Sendable {
  enum Reply {
    case output(String)
    case failure(String)
  }

  private let lock = NSLock()
  /// Each command answers from its queue in order; the last reply repeats once the queue drains.
  private var replies: [[String]: [Reply]]
  private var recorded: [(arguments: [String], directory: URL)] = []

  init(replies: [[String]: Reply]) {
    self.replies = replies.mapValues { [$0] }
  }

  var calls: [[String]] { lock.withLock { recorded.map(\.arguments) } }
  var directories: [URL] { lock.withLock { recorded.map(\.directory) } }

  func setReply(_ reply: Reply, for arguments: [String]) {
    setReplies([reply], for: arguments)
  }

  func setReplies(_ sequence: [Reply], for arguments: [String]) {
    lock.withLock { replies[arguments] = sequence }
  }

  func run(_ arguments: [String], in directory: URL, standardInput: Data?) async throws -> GitProcessResult {
    let reply = lock.withLock { () -> Reply? in
      recorded.append((arguments, directory))
      guard var queue = replies[arguments], let next = queue.first else { return nil }
      if queue.count > 1 {
        queue.removeFirst()
        replies[arguments] = queue
      }
      return next
    }
    switch reply {
    case let .output(text)?:
      return GitProcessResult(standardOutput: Data(text.utf8), standardError: "", exitStatus: 0)
    case let .failure(standardError)?:
      throw GitProcessFailure(arguments: arguments, exitStatus: 1, standardError: standardError)
    case nil:
      throw GitProcessFailure(arguments: arguments, exitStatus: 128, standardError: "unscripted: \(arguments)")
    }
  }

  /// True when any recorded call changes the repository or the disk.
  var ranMutatingCommand: Bool {
    calls.contains { arguments in
      arguments.starts(with: ["worktree", "add"]) || arguments.starts(with: ["worktree", "remove"])
        || arguments.first == "update-ref"
    }
  }
}
