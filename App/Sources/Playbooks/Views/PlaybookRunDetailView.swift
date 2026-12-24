import AppKit
import CommandOSShell
import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// The selected run (plan §3.11): what it used, how it ended, a kept copy (Show in Git Panel), its
/// folder (Show in Finder), its findings in sections and its report (Copy Report). Showing an unread run marks it
/// read, so it stops counting toward the toolbar dot. Reloads when the run changes (a run in flight
/// that ends while it is shown).
struct PlaybookRunDetailView: View {
  let playbooks: any PlaybooksProviding
  let summary: PlaybookRunSummary
  let project: ProjectContext
  let routes: PlaybookRoutes
  let onFailure: (String) -> Void
  @State private var detail: PlaybookRunDetail?
  /// The report as shown, read into blocks once per run.
  @State private var report: PlaybookShownReport?
  @State private var loadError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text(usedLine)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
        Text(outcomeLine)
          .foregroundStyle(summary.outcome?.tone.style(in: .content) ?? PlaybookTone.active.style(in: .content))
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      if let copy = summary.keptCopy {
        keptCopy(copy)
      }
      if let detail {
        HStack(spacing: 16) {
          Button {
            routes.showInFinder(detail.folder)
          } label: {
            Label("Show Run in Finder", systemImage: "folder")
          }
          .help("Show this run's folder (report, findings, log) in Finder")
          // Selection in the report is per block, so this is how to take all of it (corc, review round).
          if let report {
            Button {
              Self.copy(report)
            } label: {
              Label("Copy Report", systemImage: "doc.on.doc")
            }
            .help("Copy the report as plain text, as it shows here")
          }
        }
        .buttonStyle(.cockpitBorderless)
        if let findings = detail.findings {
          PlaybookFindingsView(findings: findings)
        }
      }
      if let loadError {
        PlaybookNoteLine(note: PlaybookNote(.problem, "This run can't be read: \(loadError)"))
      }
      if let report {
        PlaybookReportView(report: report)
      }
    }
    // Inside this view, below its @State: a theme switch rebuilds only what is drawn here.
    .cockpitContentForeground()
    .task(id: summary) { await load() }
  }

  /// "Scheduled · 6 min · Claude · Personal · opus · commit 9f3c2a1".
  private var usedLine: String {
    var parts = [summary.trigger == .scheduled ? "Scheduled" : "Run Now"]
    if let endedAt = summary.endedAt { parts.append(PlaybookTimeText.duration(endedAt.timeIntervalSince(summary.startedAt))) }
    if let account = summary.account { parts.append(PlaybookGuardText.accountText(account)) }
    if let model = summary.model { parts.append(model) }
    if let commit = summary.commit { parts.append("commit \(commit.prefix(7))") }
    return parts.joined(separator: " · ")
  }

  private var outcomeLine: String {
    summary.outcome?.detailText(summary.fence) ?? "Running since \(PlaybookTimeText().runTime(summary.startedAt, now: Date()))."
  }

  private func keptCopy(_ copy: PlaybookCopy) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      PlaybookNoteLine(
        note: PlaybookNote(
          .attention,
          "Corc kept this run's copy: \(copy.keptReason.map(PlaybookAgentText.line) ?? "the run still holds it").")
      )
      Text(verbatim: PlaybookAgentText.line(copy.worktreePath))
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
      HStack(spacing: 16) {
        Button {
          routes.showInGitPanel(copy)
        } label: {
          Label("Show in Git Panel", systemImage: "arrow.triangle.branch")
        }
        .disabled(!routes.reachesMainWindow(copy.projectID))
        .help(routes.gitPanelHelp(for: copy))
        Button {
          routes.showInFinder(URL(fileURLWithPath: copy.worktreePath))
        } label: {
          Label("Show Copy in Finder", systemImage: "folder")
        }
        .help("Show the kept copy in Finder")
      }
      .buttonStyle(.cockpitBorderless)
    }
  }

  /// The report's plain text, exactly as shown, on the general pasteboard.
  private static func copy(_ report: PlaybookShownReport) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(report.plainText, forType: .string)
  }

  /// The report read into blocks off the main actor: a long one takes a moment to parse (review-pbfix
  /// MED-1). The findings block stays in it unless its findings show above (MED-2).
  private func shownReport(_ detail: PlaybookRunDetail?) async -> PlaybookShownReport? {
    guard let text = detail?.report else { return nil }
    let findingsShownAbove = detail?.findings != nil
    return await Task.detached(priority: .userInitiated) {
      PlaybookReportText.shown(text, findingsShownAbove: findingsShownAbove)
    }.value
  }

  private func load() async {
    do {
      // A load the view cancelled (its summary changed: running → ended, unread → read) never lands
      // over the newer load of the same run (review-pbfix round 2 LOW-A).
      let detail = try await PlaybookLoad.fresh { try await playbooks.runDetail(summary.run) }
      let report = try await PlaybookLoad.fresh { await shownReport(detail) }
      self.detail = detail
      self.report = report
      loadError = detail == nil ? "its record is gone." : nil
    } catch is CancellationError {
      return
    } catch {
      loadError = error.localizedDescription
    }
    // Read only once it was shown.
    guard summary.isUnread, detail != nil, loadError == nil else { return }
    do {
      try await playbooks.markRead(summary.run)
    } catch {
      onFailure("Corc could not mark the run as read: \(error.localizedDescription)")
    }
  }
}
