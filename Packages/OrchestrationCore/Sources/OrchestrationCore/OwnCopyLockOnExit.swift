import AgentStateCore
import Foundation

/// Where an exited agent pane's Own-copy lock goes (core-three I1c #4; review-i1c N-A, corc4's ruling):
/// the lock follows the AGENT, not the pane. While another live pane of the same agent runs in the same
/// copy — its rotation successor — the lock moves to that pane; only when none does is it released. The
/// release itself still removes only a lock that names the exited pane (`WorktreeLocker.unlock`).
public enum OwnCopyLockOnExit: Equatable, Sendable {
  case release
  case handOver(to: UUID)

  /// A live agent pane, as the rule needs it.
  public struct LivePane: Sendable, Equatable {
    public let paneID: UUID
    public let agent: AgentID
    /// The Own copy it runs in; nil in the project folder.
    public let copyPath: String?

    public init(paneID: UUID, agent: AgentID, copyPath: String?) {
      self.paneID = paneID
      self.agent = agent
      self.copyPath = copyPath
    }
  }

  /// `agent`: the exited pane's agent (nil when it is not known: the lock is released).
  public static func decide(exitedPane: UUID, agent: AgentID?, copyPath: String, live: [LivePane]) -> Self {
    let copy = URL(fileURLWithPath: copyPath).standardizedFileURL.path
    let heir = live.first { pane in
      pane.paneID != exitedPane && pane.agent == agent
        && pane.copyPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path } == copy
    }
    guard agent != nil, let heir else { return .release }
    return .handOver(to: heir.paneID)
  }

  /// Where a hand-over left the copy's lock.
  public enum HandOverOutcome: Equatable, Sendable {
    case moved
    /// The lock did not move; where it is, in words for the log.
    case notMoved(String)
  }

  /// What `carryOut` reads and does, injected so the rule runs without git.
  public struct Steps: Sendable {
    /// The live agent panes now.
    public let livePanes: @Sendable () -> [LivePane]
    /// Releases the copy's lock, only when it names `pane`.
    public let release: @Sendable (_ pane: UUID) async throws -> Void
    /// Moves the copy's lock from `from` to `to`.
    public let handOver: @Sendable (_ from: UUID, _ to: UUID) async throws -> HandOverOutcome
    public let log: @Sendable (String) -> Void

    public init(
      livePanes: @escaping @Sendable () -> [LivePane], release: @escaping @Sendable (_ pane: UUID) async throws -> Void,
      handOver: @escaping @Sendable (_ from: UUID, _ to: UUID) async throws -> HandOverOutcome,
      log: @escaping @Sendable (String) -> Void
    ) {
      self.livePanes = livePanes
      self.release = release
      self.handOver = handOver
      self.log = log
    }
  }

  /// How many times a hand-over is tried before the exited pane's lock is released instead.
  static let handOverTries = 2

  /// Carries out the rule for `exitedPane`, decided when this runs — never before (I1c residual LOW).
  /// After a hand-over, a heir that is no longer live gets its own exit's rule too: it exited while the
  /// lock moved, and its own exit found the lock not yet its own, so the lock would stay naming a dead
  /// pane. Each such heir was live when it was picked and is not now, so the steps end. A hand-over that
  /// did not move the lock, and a step that threw, are logged. A hand-over that did not move the lock
  /// is tried once more (`handOverTries`), then falls back to releasing the exited pane's lock, so no lock is left naming a pane that has exited.
  ///
  /// `mayRelease` false (lane-mark15 item 1 (d)): the pane's CLI still runs, held for a `git`, so the lock only moves to a live heir and is never released: the copy stays locked
  /// while that CLI's `git` may still write there.
  public static func carryOut(exitedPane: UUID, agent: AgentID?, copyPath: String, steps: Steps, mayRelease: Bool = true) async {
    var exited = exitedPane
    var failedStep = "decide"
    var failedHandOvers = 0
    while true {
      do {
        switch decide(exitedPane: exited, agent: agent, copyPath: copyPath, live: steps.livePanes()) {
        case .release:
          guard mayRelease else { return }
          failedStep = "release"
          try await steps.release(exited)
          return
        case .handOver(let heir):
          guard await handOverMoved(from: exited, to: heir, steps: steps) else {
            // A retry also locks the copy for a live heir, which a release would leave unlocked; decide
            // again, as the heir may have exited meanwhile.
            failedHandOvers += 1
            if failedHandOvers < handOverTries { continue }
            guard mayRelease else { return }
            steps.log(
              "Corc: the lock on an agent's copy did not move after \(handOverTries) tries: releasing it if it still names the exited session")
            failedStep = "release"
            try await steps.release(exited)
            return
          }
          guard !steps.livePanes().contains(where: { $0.paneID == heir }) else { return }
          exited = heir
        }
      } catch {
        steps.log("Corc: the \(failedStep) step for the lock on an agent's copy failed: \(error.localizedDescription)")
        return
      }
    }
  }

  /// Whether the lock moved to `heir`; a hand-over that did not, or threw, is logged.
  private static func handOverMoved(from exited: UUID, to heir: UUID, steps: Steps) async -> Bool {
    do {
      switch try await steps.handOver(exited, heir) {
      case .moved:
        return true
      case .notMoved(let place):
        steps.log("Corc: the lock on an agent's copy did not move to its fresh session: \(place)")
      }
    } catch {
      steps.log("Corc: the hand over step for the lock on an agent's copy failed: \(error.localizedDescription)")
    }
    return false
  }
}
