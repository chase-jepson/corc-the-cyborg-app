import Foundation
import SessionAllocation

/// Which CLI versions Corc may write to, and what still keys on a version (§3.11, A17, AP-7, S1 #9, Chase's
/// 2026-10-23 and 2026-10-26 rulings, H1). Writes run on every version `CLIVersion` can read — any typed input, the
/// kickoff argument, the MCP server — for Claude always, and for Codex once Codex writes are on (A20). Safety rests on the
/// live, per-pane, fail-closed checks instead: the verdict's rules, the screen readers' holds, and a pane whose self-check
/// found a change (`AgentPaneSignals.writeGate`). Only a version Corc can't read holds (`versionUnknown`). What keys on a
/// Claude version still — the team footer layout, the scroll inputs, the team hooks — reads the pane's own reported
/// version, never a cached `--version`.
public struct SignalSupport: Sendable, Equatable {
  /// Exact Claude versions whose team footer layout a probe proved (cl5a, review-cl5d LOW-3): the agent list with its
  /// filled dot under the input box, a teammate's `@name` in the box's top rule (V1o, 2.1.302 fullscreen,
  /// `docs/evidence/v1o-claude-team-footer-2026-10-18.md`; 2.1.303, 2.1.308 and 2.1.310, their V1k K10 rows,
  /// `docs/evidence/v1k-claude-2-1-303-2026-10-18.md`, `docs/evidence/v1k-claude-2-1-308-2026-10-22.md`,
  /// `docs/evidence/v1k-claude-2-1-310-2026-10-23.md`). On these, a
  /// session with an agent and no agent list reads as no list, and the region rule reads the lead rows; on any other
  /// version, the first reads as unclear and the second leaves rule 4 to the byte rule (`ClaudeViewReader`,
  /// `ClaudeLeadRegion`). A version joins only after its re-check's K10 row ("team footer layout": the V1o F5 and V4
  /// screens, main and teammate view, 120x40, 80x24, 58x24) passes.
  public static let provenLayoutVersions: Set<String> = ["2.1.302", "2.1.303", "2.1.308", "2.1.310"]
  /// The lowest Claude version proven to take `TeammateIdle` and `SubagentStop` in Corc's `--settings` hooks and
  /// still run every other hook and the fullscreen pin (V1o, 2.1.302; 2.1.303, 2.1.308 and 2.1.310 their V1k K10 rows'
  /// LOW-4 runs; review-cl5d LOW-4). Every launch on it or a later version registers the two (`AutomationLaunchArguments`);
  /// none below it. A later version that dropped them fails closed: one that refused the settings runs no hook, so no
  /// first turn ever reads as ended; one that ignored the two leaves rule 4 to the byte rule off the proven layouts.
  public static let teamHookMinimumVersion = "2.1.302"
  /// Exact Claude versions whose scroll inputs a probe measured (cl5b): which of the keys and mouse reports a Corc
  /// pane sends move the fullscreen flow off its bottom — on 2.1.303 only the wheel up and Page Up
  /// (lane-v1p, `docs/evidence/v1p-claude-scroll-inputs-2026-10-18.md`), and on 2.1.308 and 2.1.310 the same (their V1k
  /// Z rows, `docs/evidence/v1k-claude-2-1-308-2026-10-22.md`, `docs/evidence/v1k-claude-2-1-310-2026-10-23.md`). On
  /// these, the region rule's proof of the flow's bottom survives v1p's proven-harmless inputs
  /// (`PaneScrollInput.Verdict.harmlessWhereProven`); on any other version, only the strict list's. A version joins
  /// with its own scroll probe; a subset of the proven layouts.
  public static let provenScrollInputVersions: Set<String> = ["2.1.303", "2.1.308", "2.1.310"]

  /// `version` (any spelling `CLIVersion` reads) has a proven team footer layout.
  public static func isProvenLayout(_ version: String?) -> Bool {
    CLIVersion.normalized(version).map(provenLayoutVersions.contains) ?? false
  }

  /// `version` takes Corc's team hooks: it reads as numbers, and they are at least `teamHookMinimumVersion`'s.
  public static func takesTeamHooks(_ version: String?) -> Bool {
    CLIVersion.isAtLeast(version, teamHookMinimumVersion)
  }

  /// `version`'s scroll inputs are measured.
  public static func isProvenScrollInputs(_ version: String?) -> Bool {
    CLIVersion.normalized(version).map(provenScrollInputVersions.contains) ?? false
  }

  /// Codex writes stay off until C0b passes and corc3 sets `codexWritesEnabled` (A20).
  public let isCodexWriteEnabled: Bool
  /// The limit "continue"'s own switch now (CX5, `ResumeCapabilities.codexLimitContinue`): read at every drain, so turning it
  /// off stops a "continue" on its way. It lets nothing else through.
  public let isCodexLimitContinueEnabled: Bool

  public init(isCodexWriteEnabled: Bool = false, isCodexLimitContinueEnabled: Bool = false) {
    self.isCodexWriteEnabled = isCodexWriteEnabled
    self.isCodexLimitContinueEnabled = isCodexLimitContinueEnabled
  }

  /// A version with no reading of its own: writes off first (Codex), then a version Corc can't read. Any version it can
  /// read writes, a made-up one too: the pane's own checks hold it if it changed what Corc reads.
  public func writeGate(provider: Provider, version: String?) -> WriteGate {
    if provider == .codex, !isCodexWriteEnabled { return .paused(.providerWritesOff(provider)) }
    guard CLIVersion.normalized(version) != nil else { return .paused(.versionUnknown(provider)) }
    return .allowed
  }
}

public enum WriteGate: Sendable, Equatable {
  case allowed
  case paused(WritePause)

  public var isAllowed: Bool { self == .allowed }
}

public enum WritePause: Sendable, Equatable {
  case providerWritesOff(Provider)
  case versionUnknown(Provider)
  /// The pane's own self-check found a change in what Corc reads (`SignalSelfCheck`, `.failed`): positive
  /// evidence the CLI's contract moved. `version`: the version the pane itself reported, if any. `findings`: the
  /// self-check's words, which name events and fields only, never a value. No override (Chase, 2026-10-23: "Stop until
  /// fixed"): the pane says what changed, and Corc types nothing there until a code fix.
  case contractChanged(Provider, version: String?, findings: [String])
  /// A Codex pane's self-check is still waiting for what it rests on, with a turn seen or the pane's one first write gone
  /// (A4, CX6). `waitingFor`: its words. It clears by itself once they come: at the owner's next turn, say.
  case selfCheckWaiting(Provider, waitingFor: [String])

  /// What a pane says when its LAUNCH had this pause: reads only for its life, so a toggle turned on since reaches it only by a
  /// Relaunch (A14, CX7). True with the toggle on or off. `hasConversation`: Corc knows the pane has one. Relaunch fails on a pane with none (Chase's 2026-09-24 ruling), so with
  /// no such proof the words are true either way (#87).
  public func atLaunchText(hasConversation: Bool) -> String {
    guard case .providerWritesOff(let provider) = self else { return text }
    let start = "This session started with Type into \(provider.displayName) sessions off. With it on in Settings ▸ Automation, "
    return start + (hasConversation
      ? "a Relaunch lets Corc type here."
      : "type a first prompt by hand if it has had none, then Relaunch so Corc can type here. A new session also works.")
  }

  public var text: String {
    switch self {
    case .providerWritesOff(let provider):
      "Type into \(provider.displayName) sessions is off in Settings ▸ Automation."
    case .versionUnknown(let provider):
      "Automation paused: Corc can't tell which \(provider.displayName) version runs here."
    case .contractChanged(let provider, let version, let findings):
      (["Automation paused: \([provider.displayName, version].compactMap { $0 }.joined(separator: " ")) changed in a way "
        + "Corc can't read."] + findings).joined(separator: " ")
    case .selfCheckWaiting(let provider, let waiting):
      "Automation paused: Corc is waiting for \(waiting.joined(separator: " and ")) from this \(provider.displayName) session."
    }
  }
}

/// An exact CLI version from a raw string (`2.1.293`, `v2.1.293`, `V2.1.400`, `2.1.293 (Claude Code)`,
/// `codex-cli 0.157.1`): the first word that starts with a digit (after an optional `v` or `V`) is the version word,
/// and it must be whole numbers joined by dots, two parts or more — nothing else is guessed: `2..302`, `2.1.302.` and
/// `2.1.310-beta` read as no version (lane-anyver review LOW-6), and so does `2.1.310-beta (built 1.2)`, never `1.2`
/// (delta LOW-D3). A pane on no version holds (`WritePause.versionUnknown`).
public enum CLIVersion {
  public static func normalized(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let words = raw.split(whereSeparator: { $0.isWhitespace || $0 == "(" || $0 == ")" })
    for word in words {
      let candidate = word.first == "v" || word.first == "V" ? word.dropFirst() : word[...]
      guard let first = candidate.first, first.isNumber else { continue }
      return isDottedNumber(candidate) ? String(candidate) : nil
    }
    return nil
  }

  /// `text` is whole numbers joined by single dots, two parts or more: `2.1.302`, never `2..302` or `2.1.302.`.
  private static func isDottedNumber(_ text: Substring) -> Bool {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    return parts.count > 1 && parts.allSatisfy { part in !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } }
  }

  /// `version`'s numbers (`2.1.310` → [2, 1, 310]); nil when it can't be read, or a part is too large for an Int.
  static func numbers(_ version: String?) -> [Int]? {
    guard let normalized = normalized(version) else { return nil }
    var numbers: [Int] = []
    for part in normalized.split(separator: ".") {
      guard let number = Int(part) else { return nil }
      numbers.append(number)
    }
    return numbers
  }

  /// `version` reads as numbers, part by part at least `minimum`'s: `2.1.1000` and `2.2` are past `2.1.302`, `2.1.30`
  /// and `2.1` are not. A version that doesn't read as numbers is not.
  public static func isAtLeast(_ version: String?, _ minimum: String) -> Bool {
    guard let parts = numbers(version), let floor = numbers(minimum) else { return false }
    return !parts.lexicographicallyPrecedes(floor)
  }
}
