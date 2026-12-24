import Foundation
import PlaybookCore
import SessionAllocation

/// `report.md` (plan §3.3 step 12): a Corc header — date, commit, account, model, duration,
/// outcome, counts — then the agent's report text below a rule. The header is Corc's own words;
/// the text below the rule is the agent's.
enum RunReportText {
  static func make(record: PlaybookRunRecord, agentReport: String?, timeZone: TimeZone) -> String {
    var lines = ["# \(PlainTextLine.cleaned(record.playbookName ?? record.playbook.id)) — \(date(record.startedAt, timeZone))", ""]
    if let outcome = record.outcome { lines.append("- Outcome: \(describe(outcome))") }
    if let commit = record.commit { lines.append("- Commit: \(commit.prefix(12))") }
    if let account = record.account {
      lines.append("- Account: \(account.provider.rawValue.capitalized) \(account.workspace.rawValue.capitalized)"
        + (record.model.map { " · model \(PlainTextLine.cleaned($0))" } ?? ""))
    }
    // The window's words and rounding, so the run line and the report agree (QA pass 4 LOW-5).
    if let ended = record.endedAt {
      lines.append("- Duration: \(PlaybookTimeText.duration(ended.timeIntervalSince(record.startedAt)))")
    }
    if case .completed(let counts)? = record.outcome?.result { lines.append("- Findings: \(describe(counts))") }
    lines += record.fenceProblems.map { "- Fence: \(PlainTextLine.cleaned($0))" }
    lines += record.warnings.map { "- Note: \(PlainTextLine.cleaned($0))" }
    if !record.permissionDenials.isEmpty {
      lines.append("- Refused tool calls: \(record.permissionDenials.map(PlainTextLine.cleaned).joined(separator: ", "))")
    }
    var text = lines.joined(separator: "\n") + "\n"
    if let agentReport, !agentReport.isEmpty { text += "\n---\n\n" + agentReport + "\n" }
    return text
  }

  static func describe(_ outcome: PlaybookRunOutcome) -> String {
    let result: String =
      switch outcome.result {
      case .completed: "Completed"
      case .findingsUnreadable: "Completed, but its findings could not be read"
      case .failed(let reason): "Failed. \(PlainTextLine.cleaned(reason))"
      case .timedOut: "Timed out"
      case .stopped: "Stopped"
      case .stoppedForUsage: "Stopped: the account reached its usage stop line"
      case .interrupted: "Interrupted: Corc quit or stopped before the run ended"
      case .skipped(let reason): "Skipped. \(PlainTextLine.cleaned(reason))"
      case .modelNotFound(let model): "Model not found: \(PlainTextLine.cleaned(model))"
      }
    return outcome.isFenceBreach ? result + " — fence breach" : result
  }

  static func describe(_ counts: FindingsCounts) -> String {
    [
      "\(counts.new) new", "\(counts.reopened) reopened", "\(counts.stillOpen) still open",
      "\(counts.resolved) resolved", "\(counts.notRechecked) not re-checked", "\(counts.notSent) not sent",
    ].joined(separator: " · ")
  }

  private static func date(_ date: Date, _ timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    return String(
      format: "%04d-%02d-%02d %02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
      parts.minute ?? 0)
  }
}
