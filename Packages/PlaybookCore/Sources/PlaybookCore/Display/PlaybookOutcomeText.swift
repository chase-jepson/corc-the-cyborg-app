import Foundation

extension PlaybookRunOutcome {
  /// The sidebar row's last result (plan §3.11): "2 new · 5 open", "Failed", "Fence breach · Stopped".
  /// Only a completed run — a readable findings block — ever says "No new findings" (plan §7).
  public var shortText: String {
    isFenceBreach ? "Fence breach · \(result.shortText)" : result.shortText
  }

  /// The selected run's outcome in full sentences, with the reason when there is one. A fence breach
  /// says what the run's record shows (`fence`), never more (QA pass 4 MED-1).
  public func detailText(_ fence: PlaybookFenceFacts) -> String {
    let text = result.detailText
    guard isFenceBreach else { return text }
    return "\(text) \(fence.breachText)"
  }

  public var tone: PlaybookTone {
    isFenceBreach ? .problem : result.tone
  }
}

/// What a run's record says the fence check and the copy's removal left: the facts a fence breach's
/// sentence rests on (QA pass 4 MED-1). The breach flag alone says too little: an init mismatch is a
/// breach (plan §3.3 step 8) whose copy can be clean and removed.
public struct PlaybookFenceFacts: Equatable, Sendable {
  /// What became of the run's copy.
  public enum Copy: Equatable, Sendable {
    /// On disk for you to check: after a fence breach, or a removal that failed.
    case kept
    /// The run removed it.
    case removed
    /// Kept by the run, then removed: from the Worktrees sheet, or found gone at launch.
    case removedLater
    /// None was made, or a run still holds it.
    case notOnRecord
  }

  /// The fence check after the run did not pass: something in the copy or in an audit-only store
  /// changed, or the copy could not be checked.
  public let hasFenceProblems: Bool
  public let copy: Copy

  public init(hasFenceProblems: Bool, copy: Copy) {
    self.hasFenceProblems = hasFenceProblems
    self.copy = copy
  }

  /// A fence check that did not pass, and the copy kept for it while it is kept. A breach whose check
  /// passed is one the stream watcher stopped: an init mismatch, a tool the CLI was not given, a turn
  /// before its init. It never says the check passed: that check covers only the copy and the
  /// audit-only memory folders, so it would read as all clear. It says the copy was unchanged, and
  /// removed only when the record shows it. A kept copy has its own note (a removal that failed).
  var breachText: String {
    guard hasFenceProblems else {
      let check: String =
        switch copy {
        case .removed: " The run's copy was unchanged, so Corc removed it."
        case .kept, .removedLater: " The run's copy was unchanged."
        case .notOnRecord: ""
        }
      return "Fence breach: Corc stopped the CLI." + check
    }
    switch copy {
    case .kept: return "Fence breach: the fence check did not pass, so Corc kept the run's copy for you to check."
    case .removedLater: return "Fence breach: the fence check did not pass. The copy Corc kept was removed later."
    case .removed, .notOnRecord: return "Fence breach: the fence check did not pass."
    }
  }
}

extension PlaybookRunResult {
  var shortText: String {
    switch self {
    case .completed(let counts):
      var news: [String] = []
      if counts.new > 0 { news.append("\(counts.new) new") }
      if counts.reopened > 0 { news.append("\(counts.reopened) reopened") }
      if news.isEmpty { return counts.open > 0 ? "No new findings · \(counts.open) open" : "No open findings" }
      return (news + ["\(counts.open) open"]).joined(separator: " · ")
    case .findingsUnreadable: return "Findings unreadable"
    case .failed: return "Failed"
    case .timedOut: return "Timed out"
    case .stopped: return "Stopped"
    case .stoppedForUsage: return "Stopped for usage"
    case .interrupted: return "Interrupted"
    case .skipped: return "Skipped"
    case .modelNotFound: return "Model not found"
    }
  }

  var detailText: String {
    switch self {
    case .completed(let counts):
      let parts = PlaybookFindingSection.allCases.compactMap { section -> String? in
        let count = section.count(in: counts)
        return count > 0 ? "\(count) \(section.title.lowercased())" : nil
      }
      return parts.isEmpty ? "Completed: no findings." : "Completed: \(parts.joined(separator: ", "))."
    case .findingsUnreadable:
      return "Completed, but Corc could not read its findings. The report is saved; no finding was marked new or resolved."
    case .failed(let reason): return "Failed: \(Self.sentence(reason))"
    case .timedOut: return "Timed out: it ran past its time limit."
    case .stopped: return "Stopped by you or by quitting Corc."
    case .stoppedForUsage:
      return "Stopped for usage: the account's 5-hour window reached \(Self.percent(PlaybookTunables.stopMidRunAtFiveHour))."
    case .interrupted: return "Interrupted: Corc quit or crashed while it ran."
    case .skipped(let reason): return "Skipped: \(Self.sentence(reason))"
    case .modelNotFound(let model):
      return "Model not found: the CLI does not know “\(PlaybookModelText.shownName(model))”. Check the model name in its PLAYBOOK.md."
    }
  }

  var tone: PlaybookTone {
    switch self {
    case .completed(let counts): counts.hasNews ? .attention : .neutral
    case .findingsUnreadable, .failed, .timedOut, .interrupted, .modelNotFound: .problem
    case .stopped, .stoppedForUsage, .skipped: .neutral
    }
  }

  /// A reason on one line, with no hidden characters, ending in one period.
  private static func sentence(_ reason: String) -> String {
    let text = PlainText.cleaned(reason, limit: 300).trimmingCharacters(in: .whitespaces)
    return text.hasSuffix(".") ? text : text + "."
  }

  /// "52%": no space, as macOS writes a percent in English and as the rest of Corc does.
  static func percent(_ fraction: Double) -> String {
    "\(Int((fraction * 100).rounded()))%"
  }
}

/// The detail pane's findings sections, in the plan's order (§3.7, §3.11).
public enum PlaybookFindingSection: CaseIterable, Sendable {
  case new, reopened, stillOpen, resolved, notRechecked, notSent

  public var title: String {
    switch self {
    case .new: "New"
    case .reopened: "Reopened"
    case .stillOpen: "Still open"
    case .resolved: "Resolved"
    case .notRechecked: "Not re-checked"
    case .notSent: "Not sent"
    }
  }

  /// A line under the section's title where the title alone could mislead: unmentioned is never
  /// resolved (plan §7).
  public var note: String? {
    switch self {
    case .notRechecked: "The agent did not mention these. They stay open."
    case .notSent: "Past the prompt's limit of 100 open findings, so not sent this time. They stay open."
    case .new, .reopened, .stillOpen, .resolved: nil
    }
  }

  func count(in counts: FindingsCounts) -> Int {
    switch self {
    case .new: counts.new
    case .reopened: counts.reopened
    case .stillOpen: counts.stillOpen
    case .resolved: counts.resolved
    case .notRechecked: counts.notRechecked
    case .notSent: counts.notSent
    }
  }
}

extension FindingSeverity {
  public var displayText: String { rawValue.capitalized }

  public var tone: PlaybookTone {
    switch self {
    case .high: .problem
    case .medium: .attention
    case .low: .neutral
    }
  }
}
