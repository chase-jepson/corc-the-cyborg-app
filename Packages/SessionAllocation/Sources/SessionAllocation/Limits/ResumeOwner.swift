import Foundation

/// Who resumes a session after its limit resets (plan S4 #4, gate A2, PF3, fold A). One owner per
/// session, so Corc never types "continue" into a session whose CLI resumes on its own (that
/// would start a second turn) — and never into Claude at all. Codable: a saved wait keeps its owner across a relaunch (#86 I8).
public enum ResumeOwner: String, Codable, Sendable, Equatable {
  /// Claude's own `autoContinueAtUsageLimit` (Chase's setting; Corc never passes it). Corc
  /// types nothing; it shows "should continue on its own" and follows the `quota_auto_resume_*`
  /// notices. The setting is unconfirmed until it fires, so a resume that never comes takes the stale
  /// path (Show Pane, still no typing).
  case claudeAutoContinue
  /// Claude's auto-continue is known off or not offered: Claude waits at its limit screen, which lists
  /// paid options. "Choose in the pane"; Corc types nothing (A1).
  case limitScreen
  /// Corc types "continue" once after the reset: Codex, only with `codexWritesEnabled` and
  /// `codexLimitContinue` (on once a real limit screen is captured and checked: A1's one exception).
  case typedContinue
  /// Nothing resumes on its own: banner only, the owner resumes (Codex with either switch off, or under Ask me).
  case owner
}

/// A Claude notice about its own auto-continue (`Notification` types `quota_auto_resume_fired`,
/// `_stale`, `_disabled`; gate A2).
public enum ClaudeAutoResumeNotice: String, Codable, Sendable, Equatable, CaseIterable {
  case fired
  /// The Mac slept through the reset: Claude now waits at its screen.
  case stale
  case disabled

  /// The notice a hook's `notification_type` names; nil for any other type.
  public init?(notificationType: String) {
    switch notificationType {
    case "quota_auto_resume_fired": self = .fired
    case "quota_auto_resume_stale": self = .stale
    case "quota_auto_resume_disabled": self = .disabled
    default: return nil
    }
  }
}

/// What Corc knows about Claude's own auto-continue setting (fold A, C0b-8). Corc never sets
/// it — passing it would pin the value and hide its `/config` row. Today nothing reads the setting at
/// run time: it is unknown (`notKnownOff`) unless a `quota_auto_resume_disabled` notice says it is off.
/// `knownOff` and `notOffered` are inputs for a future source only.
public enum ClaudeAutoContinueSetting: Sendable, Equatable, CaseIterable {
  /// On, or not known: Claude should continue on its own (on by default where Claude offers it).
  case notKnownOff
  /// Off, if a future source ever reads the effective value.
  case knownOff
  /// Not offered on this account, if a future source ever tells.
  case notOffered
}

/// What one session can do after a limit. Facts about its launch and the probes, not preferences.
public struct ResumeCapabilities: Sendable, Equatable {
  public let claudeAutoContinue: ClaudeAutoContinueSetting
  /// The `codexWritesEnabled` setting: off until corc3 sets it after C0b (A20). With it on, the
  /// post-limit "continue" is A1's one recorded exception.
  public let codexWritesEnabled: Bool
  /// The limit "continue"'s own switch (CX5, A2, Chase's Q4): off until a real Codex limit screen is captured and
  /// checked, then on by default. With it off and writes on, a Codex limit gets the owner's banner, never a typed
  /// "continue". It says nothing of any other Codex write.
  public let codexLimitContinue: Bool

  public init(
    claudeAutoContinue: ClaudeAutoContinueSetting = .notKnownOff, codexWritesEnabled: Bool = false,
    codexLimitContinue: Bool = false
  ) {
    self.claudeAutoContinue = claudeAutoContinue
    self.codexWritesEnabled = codexWritesEnabled
    self.codexLimitContinue = codexLimitContinue
  }

  /// Corc may type a Codex limit's "continue" now: Codex writes on, and the continue's own switch.
  public var mayTypeCodexContinue: Bool { codexWritesEnabled && codexLimitContinue }

  /// Who resumes a session of `provider` under `policy`. Claude is never typed into after a limit: its
  /// limit screen can put a paid option under Enter (A1). A disabled notice means the setting is off
  /// after all; a stale one is `ResumeSchedule`'s stale path. Ask me types nothing (corc3, F2): a Codex
  /// session waits for its owner; Claude's own setting still decides for Claude.
  public func resumeOwner(
    for provider: Provider, policy: LimitPolicy, lastClaudeNotice: ClaudeAutoResumeNotice? = nil
  ) -> ResumeOwner {
    switch provider {
    case .claude:
      let isArmed = claudeAutoContinue == .notKnownOff && lastClaudeNotice != .disabled
      return isArmed ? .claudeAutoContinue : .limitScreen
    case .codex:
      return mayTypeCodexContinue && policy != .ask ? .typedContinue : .owner
    }
  }
}
