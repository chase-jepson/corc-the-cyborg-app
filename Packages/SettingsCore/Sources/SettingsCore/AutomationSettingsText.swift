import Foundation
import SessionAllocation

extension RotationMode {
  /// Settings ▸ Automation's words (core-three plan §4).
  public var title: String {
    switch self {
    case .automatic: "Automatic"
    case .ask: "Ask first"
    case .off: "Off"
    }
  }
}

extension LimitPolicySetting {
  /// Settings ▸ Automation's words (plan §6).
  public var title: String {
    switch self {
    case .waitAndResume: "Wait and resume"
    case .keepWorking: "Keep working"
    case .ask: "Ask me"
    }
  }
}

/// The "Also rotate past" field being edited (PF4), like a `SettingTextDraft`: checked as it is typed,
/// stored only through `SettingsStore.commit(_:)` — on Return, when the field loses focus, or when the
/// tab closes — and only when valid. Empty is no cap. A draft nobody edited stores nothing, so a draft
/// left in a hidden tab never writes its old cap back over a reset or a newer value.
public struct TokenCapDraft: Equatable, Sendable {
  /// The saved cap when the draft was taken; nil is no cap.
  public let baseline: Int?
  public var text: String

  public init(baseline: Int?) {
    self.baseline = baseline
    text = baseline.map(String.init) ?? ""
  }

  /// What a commit stores (nil inside is no cap), or why the text is refused.
  public var result: Result<Int?, TokenCapProblem> { TokenCapRule.validate(text) }

  /// The text no longer means the cap the draft started from.
  public var isEdited: Bool {
    guard case .success(let cap) = result else { return true }
    return cap != baseline
  }

  /// Why the draft cannot be saved, and the cap that stays in use; nil when it can be saved.
  public func refusal(inUse saved: Int?) -> String? {
    guard case .failure(let problem) = result else { return nil }
    return "\(problem.message) Not saved: still using \(Self.describe(saved))."
  }

  /// "no cap", or "200,000 tokens".
  public static func describe(_ cap: Int?) -> String {
    cap.map { "\($0.formatted()) tokens" } ?? "no cap"
  }
}

/// Settings ▸ Automation's values as the tab writes them.
public enum AutomationText {
  /// The Working-time budget: "45 min", "2 h", "2 h 30 min".
  public static func duration(minutes: Int) -> String {
    let hours = minutes / 60
    let rest = minutes % 60
    switch (hours, rest) {
    case (0, _): return "\(minutes) min"
    case (_, 0): return "\(hours) h"
    default: return "\(hours) h \(rest) min"
    }
  }

  /// One CLI's row under Versions: "Every version" (Chase's 2026-10-23 ruling, H1), or — until the owner turns on
  /// "Type into Codex sessions" (CX7) — Codex off.
  public static func versionsRow(for provider: Provider, codexWritesEnabled: Bool) -> String {
    if provider == .codex, !codexWritesEnabled { return "Off" }
    return everyVersion
  }

  /// The toggle's title (CX7, the plan's words).
  public static let codexTypingTitle = "Type into Codex sessions"

  /// What the toggle does, plainly: off by default, what on does, and that a running session needs a Relaunch (A14).
  public static let codexTypingFooter =
    "Off by default. When on, Corc types messages and handoffs into Codex sessions and holds any pane it can't read, "
    + "with the reason. A Codex session that is already running needs a Relaunch before Corc can type into it. "
    + "Turning this off stops Corc's typing into every Codex session at its next check."

  /// The row of a CLI Corc types into.
  public static let everyVersion = "Every version"
}
