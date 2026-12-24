import Foundation

/// The bounds of one call (plan §4.5): 30 s for Claude, 45 s for Codex; the local Codex checks
/// (`--version`, `login status`) a few seconds; SIGTERM, then this grace so `claude -p` can remove its
/// own `sessions/<pid>.json` and socket (LOW-6), then the SIGKILL sweep; and a cap on all stdout.
public struct CorcCallLimits: Sendable, Equatable {
  public static let standard = CorcCallLimits(
    claudeTimeLimit: 30, codexTimeLimit: 45, checkTimeLimit: 10, killGrace: 1, outputLimit: 1 << 20)

  public let claudeTimeLimit: TimeInterval
  public let codexTimeLimit: TimeInterval
  public let checkTimeLimit: TimeInterval
  public let killGrace: TimeInterval
  /// All the stdout one call may print, in bytes: an answer is a few lines.
  public let outputLimit: Int

  public init(
    claudeTimeLimit: TimeInterval, codexTimeLimit: TimeInterval, checkTimeLimit: TimeInterval,
    killGrace: TimeInterval, outputLimit: Int
  ) {
    self.claudeTimeLimit = claudeTimeLimit
    self.codexTimeLimit = codexTimeLimit
    self.checkTimeLimit = checkTimeLimit
    self.killGrace = killGrace
    self.outputLimit = outputLimit
  }

  /// The stdout and stderr heads kept in a process result (diagnostics only).
  static let keptStdout = 64 * 1_024
  static let keptStderr = 16 * 1_024
}

/// What a leg ended with, before the reply is parsed.
enum CorcLegOutcome: Sendable, Equatable {
  case reply(String)
  case signedOut
  case failed
  case lookup(CorcLookupReason)
}

/// Counts every stdout line's bytes; past the limit, the call is killed.
final class CorcOutputBudget: @unchecked Sendable {
  private let limit: Int
  private let lock = NSLock()
  private var seen = 0
  private var over = false

  init(limit: Int) {
    self.limit = limit
  }

  /// Whether `line` still fits.
  func take(_ line: Data) -> Bool {
    lock.withLock {
      seen += line.count + 1
      if seen > limit { over = true }
      return !over
    }
  }

  var isOver: Bool { lock.withLock { over } }
}
