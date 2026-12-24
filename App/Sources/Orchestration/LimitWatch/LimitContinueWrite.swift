import AgentSignalsCore
import AgentStateCore
import Foundation
import OSLog
import SessionRotation

/// The one typed resume after a Codex limit resets (core-three §3.10, I14) — the line, or `/goal resume` on a goal's limit screen — only with
/// `codexWritesEnabled` and `codexLimitContinue` on, and only when the limit watch's plan says so. It is A1's
/// one exception, so it goes the only way automation text ever reaches a pane: the agent's arbiter grants a
/// `limitResume` step and `PaneInjector` types one line under its verdict, its version gate and its
/// guarded Enter. The verdict admits it into a limit-blocked pane only as `.limitContinue` with its clearance, once due, on a
/// captured limit screen that asks for what the clearance types (CX5, A3); rotation's Continue still holds there. A refused one says why on the banner.
@MainActor
struct LimitContinueWrite {
  let hub: AgentAutomationHub

  /// Types what `clearance` says into `pane`, due at its time (the reset plus its jitter).
  /// Preserve the injector's Return status for the owner-facing outcome note.
  func type(into pane: UUID, agent: AgentRef, clearance: LimitContinueClearance) async -> AutomationWriteOutcome {
    guard let registry = hub.registry else { return .notWritten("Corc automation is off.") }
    let nonce = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)).lowercased()
    guard let write = AutomationWrite.limitContinue(clearance, nonce: nonce) else {
      return .notWritten("Corc couldn't build the line.")
    }
    let arbiter = await registry.arbiter(for: agent.agentID)
    guard case .granted(let lease) = await arbiter.acquire(.limitResume) else {
      return .notWritten("another automation step holds this session.")
    }
    let outcome = await hub.injector.inject(write, into: pane, lease: lease, writeAhead: LimitResumeRecord())
    await arbiter.release(lease)
    return outcome
  }
}

/// The resume's write-ahead (§3.5): logged before the first byte and after the outcome. Once per reset is
/// the limit watch's `ResumeSchedule` (I14), so nothing here is retried.
private struct LimitResumeRecord: AutomationWriteAhead {
  private static let log = Logger(subsystem: "dev.commandos.app", category: "automation")

  func typing(_ write: AutomationWrite) async throws {
    Self.log.notice("limit resume: typing \(write.id.uuidString, privacy: .public)")
  }

  func finished(_ write: AutomationWrite, outcome: AutomationWriteOutcome) async {
    Self.log.notice("limit resume \(write.id.uuidString, privacy: .public): \(String(describing: outcome), privacy: .public)")
  }
}
