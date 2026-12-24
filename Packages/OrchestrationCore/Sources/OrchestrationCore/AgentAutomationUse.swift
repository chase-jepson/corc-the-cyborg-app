import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation

/// The facts of one agent pane's automation launch, kept for its life (review-i1a MED-2, MED-6): its
/// CLI, the write gate as that launch saw it — which holds the exact version it checked (A17) — what the
/// agent's lineage allowed, and why the launch itself was reads only, if it was (a Codex launch through
/// Codex's background server, `CodexDaemonRoute`).
public struct AgentLaunchFacts: Sendable, Equatable {
  public let provider: Provider
  public let writeGate: WriteGate
  public let lineage: AgentLineageUse
  public let readsOnlyReason: String?
  /// The launch registered the team's hooks (`AutomationLaunchArguments.Parts.teamHooks`): the pane's signals read it
  /// as a fact, never the `--version` cache again (review-anyver LOW-2).
  public let hasTeamHooks: Bool
  /// The CLI's `--version` line this launch's gate read (K1); nil: it could read none. The pane's signals start from
  /// it, never from the cache read again at watch time, which a Claude that rewrote itself since would answer
  /// "unknown" (review-kickoff MUST-1).
  public let cliVersion: String?

  public init(
    provider: Provider, writeGate: WriteGate, lineage: AgentLineageUse, readsOnlyReason: String? = nil,
    hasTeamHooks: Bool = false, cliVersion: String? = nil
  ) {
    self.provider = provider
    self.writeGate = writeGate
    self.lineage = lineage
    self.readsOnlyReason = readsOnlyReason
    self.hasTeamHooks = hasTeamHooks
    self.cliVersion = cliVersion
  }

  /// The same launch after its journal refused the start: reads only from now on (A23).
  public func recordRefused(_ problem: LineageProblem) -> AgentLaunchFacts {
    AgentLaunchFacts(
      provider: provider, writeGate: writeGate, lineage: .readsOnly(problem.description), readsOnlyReason: readsOnlyReason,
      hasTeamHooks: hasTeamHooks, cliVersion: cliVersion)
  }
}

/// What automation may do for one agent pane now (review-i1a MED-6). F2–F5 ask before any write for
/// the agent; the pane menu asks before it offers one.
public enum AgentAutomationUse: Sendable, Equatable {
  /// Reads and writes.
  case full
  /// Reads only, and why: the CLI version may not be written to (A17, A20: a version Corc can't read, Codex), or
  /// the agent's lineage can't be used (A23).
  case readsOnly(String)
  /// No automation at all, and why.
  case off(String)

  public var allowsWrites: Bool { self == .full }

  /// Why it is not `full`; nil when it is.
  public var reason: String? {
    switch self {
    case .full: nil
    case .readsOnly(let reason), .off(let reason): reason
    }
  }

  /// From why automation is off for every launch (nil: it is on), the pane's launch facts (nil: it started without
  /// automation) and, for the routes that end or move its session, its live write pause (`livePause`, the pane's own
  /// gate as the verdict reads it: a change its self-check found, a version Corc can't read; lane-anyver review
  /// F1). The launch's reasons come first: they stay for the session's life. `hasConversation`: Corc knows the pane has one, so a Relaunch can help it (#87).
  public static func of(
    launch facts: AgentLaunchFacts?, offReason: String?, livePause: WritePause? = nil, hasConversation: Bool = false
  ) -> AgentAutomationUse {
    if let offReason { return .off(offReason) }
    guard let facts else { return .off("This session started without automation.") }
    if case .readsOnly(let reason) = facts.lineage { return .readsOnly(reason) }
    if let reason = facts.readsOnlyReason { return .readsOnly(reason) }
    if case .paused(let pause) = facts.writeGate { return .readsOnly(pause.atLaunchText(hasConversation: hasConversation)) }
    if let livePause { return .readsOnly(livePause.text) }
    return .full
  }
}

extension SignalSupport {
  /// The write gate from Settings ▸ Automation (A17): Codex writes only once they are on (A20). Any stored
  /// `automation.allowedVersions` entry is read and ignored: writes run on every version Corc can read (Chase's 2026-10-23
  /// ruling, H1). The one place the settings become a `SignalSupport` — the launch planner and I1b's signals both use it.
  public static func automation(codexWritesEnabled: Bool, codexLimitContinue: Bool = false) -> SignalSupport {
    SignalSupport(isCodexWriteEnabled: codexWritesEnabled, isCodexLimitContinueEnabled: codexLimitContinue)
  }
}

/// An exact CLI version a pane's own generation reports from the session itself (I1b's signals).
public struct ReportedCLIVersion: Sendable, Equatable {
  public let provider: Provider
  public let version: String

  public init(provider: Provider, version: String) {
    self.provider = provider
    self.version = version
  }
}

/// A pane whose launch left its writes out, and whose own session now names a version the gate allows: only a Relaunch
/// uses it (lane-f6). A Claude pane gets here when its launch couldn't read the CLI's `--version` and the session itself
/// has reported one since; a Codex pane when its writes were off at its launch and are on now, from the launch's facts alone (#87 gap 3): a pane with no
/// first turn reports no version, and it needs the Relaunch most. A report of another CLI than the launch's is not this pane's and is ignored. `support`: the
/// write gate as it is now. The pane's board says so (`PausedVersionBanner`).
public enum VersionRelaunch {
  public static let words = "Corc can type into this version now. Relaunch this session to use it."
  /// A Codex pane's: its launch's reads-only stays for its life, so the toggle reaches it only by a Relaunch (A14, CX7).
  public static let codexTypingWords = "Type into Codex sessions is on now. Relaunch this session so Corc can type into it."
  /// The same, for a pane Corc doesn't know to have a conversation: Relaunch fails on none (Chase's 2026-09-24 ruling), and a prompt typed by hand makes one (#87). True either way.
  public static let codexFirstPromptWords = "Type into Codex sessions is on now. Type a first prompt by hand if this session has had none, then Relaunch it so Corc can type into it. A new session also works."

  public static func words(for provider: Provider, hasConversation: Bool) -> String {
    guard provider == .codex else { return words }
    return hasConversation ? codexTypingWords : codexFirstPromptWords
  }

  public static func isNeeded(
    launch facts: AgentLaunchFacts?, reported: ReportedCLIVersion?, support: SignalSupport
  ) -> Bool {
    guard let facts, !facts.writeGate.isAllowed else { return false }
    if facts.writeGate == .paused(.providerWritesOff(.codex)) {
      // A Relaunch fixes only the toggle: a launch reads only for another reason would come back the same.
      return support.isCodexWriteEnabled && facts.readsOnlyReason == nil && facts.lineage == .usable
    }
    guard let reported, facts.provider == reported.provider else { return false }
    return support.writeGate(provider: reported.provider, version: reported.version).isAllowed
  }
}
