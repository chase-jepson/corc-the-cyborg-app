import Foundation
import SessionAllocation

/// Every Playbooks number Chase can flip (plan §2, D7–D13), in one place: a change is one line.
/// Fractions are 0.0…1.0 CONSUMED. Guard numbers and the audit default model are constants for v1;
/// Settings never touches them (plan §3.12).
public enum PlaybookTunables {
  // MARK: D8 spend guard (scheduled runs only; Run Now ignores these)

  /// Skip a scheduled run when the account's 5-hour window is at or above this.
  public static let skipAtFiveHour = 0.50
  /// Skip a scheduled run when the account's weekly window is at or above this.
  public static let skipAtWeekly = 0.80
  /// Skip a scheduled run when the model's own bucket is at or above this.
  public static let skipAtModelBucket = 0.80
  /// At most this many scheduled runs a day, across every playbook.
  public static let scheduledRunsPerDay = 4
  /// At most this many scheduled runs a day for one playbook.
  public static let scheduledRunsPerPlaybookPerDay = 1
  /// Stop a running scheduled audit when its account's 5-hour window reaches this (plan A9, §11 Q3).
  public static let stopMidRunAtFiveHour = 0.80

  // MARK: D9 self-pause

  /// Pause a playbook after this many failed runs in a row.
  public static let failuresBeforePause = 2

  // MARK: D10 time limit

  public static let defaultTimeLimitMinutes = 30
  public static let minimumTimeLimitMinutes = 5
  public static let maximumTimeLimitMinutes = 120

  // MARK: D7 missed slots

  /// A slot missed while Corc was closed or asleep runs this long after the launch or wake.
  public static let catchUpDelay: TimeInterval = 10 * 60

  // MARK: D12 Codex

  /// Codex playbooks (Run Now and scheduled) stay off until PB0 V3–V4 pass, a tree-kill sweep exists
  /// (plan O5) and Chase says yes (§11 Q1).
  public static let isCodexAllowed = false

  // MARK: D13 audit model

  /// What `model: default` means: the audit default, not the interactive one. One per provider, so
  /// either provider can run a playbook alone. Claude: `opus`, the latest Opus model (Chase
  /// 2026-10-01, §11 Q2). Codex: `gpt-6-sol` until Codex audits are allowed and a default is picked
  /// for them (§11 Q1).
  public static func auditDefaultModel(for provider: Provider) -> String {
    switch provider {
    case .claude: "opus"
    case .codex: "gpt-6-sol"
    }
  }
}
