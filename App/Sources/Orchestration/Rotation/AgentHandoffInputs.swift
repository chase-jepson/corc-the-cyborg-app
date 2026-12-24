import AgentSignalsCore
import AgentStateCore
import CommandOSShell
import Foundation
import GitPanelCore
import OrchestrationCore
import SessionAllocation
import SessionRotation

/// The Corc-built handoff's inputs (core-three F3 #8, fold B), in the one App helper F5 reuses for
/// a hard-limit failover: the transcript through the signals service (the CLI's own file, read off the
/// main thread by `HandoffTranscript`), the folder's `git status --short` and `git diff --stat` through
/// GitPanelCore's runner, and the agent's unconfirmed messages.
struct AgentHandoffInputs: HandoffInputCollector {
  let hub: AgentAutomationHub
  let runner: any GitCommandRunning
  let messages: any RotationMessages

  enum Failure: Error, LocalizedError {
    case notWatched
    case noTranscript

    var errorDescription: String? {
      switch self {
      case .notWatched: "Corc isn't watching this session"
      case .noTranscript: "the session's transcript isn't known yet"
      }
    }
  }

  func collect(for agent: AgentRef) async throws -> HandoffBuilderInput {
    let facts = await MainActor.run { () -> (path: String?, provider: Provider, folder: String?, reason: String?)? in
      guard let pane = hub.signals.pane(of: agent), let monitor = hub.signals.monitor(of: pane) else { return nil }
      let signals = monitor.current.signals
      let folder = hub.launcher?.rotationRecord(of: pane)?.launchDirectory
      return (signals.cliFilePath, signals.provider, folder, Self.reason(signals.machine.state))
    }
    guard let facts else { throw Failure.notWatched }
    guard let path = facts.path else { throw Failure.noTranscript }
    let entries = try await OwnThread.run { try HandoffTranscript.entries(path: path, provider: facts.provider) }
    let folder = facts.folder.map { URL(fileURLWithPath: $0, isDirectory: true) }
    // Corc's own status takes no index lock (lane-mark12 item 10): a rotation's tick would read it as the folder's git.
    async let status = git([GitCommand.noOptionalLocks, "status", "--short"], in: folder)
    async let diffStat = git(["diff", "--stat"], in: folder)
    let unconfirmed = await messages.unconfirmed(for: agent)
    return HandoffBuilderInput(
      entries: entries, gitStatus: await status, diffStat: await diffStat, unconfirmed: unconfirmed,
      reason: facts.reason)
  }

  /// Why the agent could not write its own handoff.
  static func reason(_ state: AgentInputState) -> String? {
    switch state {
    case .contextExhausted: "The context is full"
    case .limitBlocked: "The account hit its usage limit"
    default: nil
    }
  }

  /// A git command's output; nil outside a repository or when git fails (the handoff says less).
  private func git(_ arguments: [String], in folder: URL?) async -> String? {
    guard let folder, let result = try? await runner.run(arguments, in: folder), result.succeeded else { return nil }
    return String(decoding: result.standardOutput, as: UTF8.self)
  }
}
