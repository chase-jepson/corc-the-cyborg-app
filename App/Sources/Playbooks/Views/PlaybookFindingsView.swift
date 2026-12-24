import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// A completed run's findings in the plan's sections and order (§3.7, §3.11): New, Reopened, Still
/// open, Resolved, Not re-checked, Not sent. Empty sections are left out. Titles, locations and
/// details are the agent's text, shown verbatim (never as Markdown) and cleaned (`PlaybookAgentText`).
struct PlaybookFindingsView: View {
  let findings: PlaybookRunFindings

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      ForEach(PlaybookFindingSection.allCases, id: \.self) { section in
        let items = findings.items(in: section)
        if !items.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("\(section.title) (\(items.count))")
              .font(.headline)
            if let note = section.note {
              Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            ForEach(items, id: \.id) { finding in
              PlaybookFindingRow(finding: finding)
            }
          }
        }
      }
      if PlaybookFindingSection.allCases.allSatisfy({ findings.items(in: $0).isEmpty }) {
        Text("No findings.")
          .foregroundStyle(.secondary)
      }
      ForEach(Array(findings.warnings.enumerated()), id: \.offset) { _, warning in
        PlaybookNoteLine(note: PlaybookNote(.attention, PlaybookAgentText.line(warning)))
      }
    }
  }
}

private struct PlaybookFindingRow: View {
  let finding: LedgerFinding

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        PlaybookChipView(text: finding.severity.displayText, tone: finding.severity.tone, layer: .content)
        Text(verbatim: finding.id)
          .font(.caption.monospaced())
          .foregroundStyle(.secondary)
        Text(verbatim: PlaybookAgentText.line(finding.title))
          .fontWeight(.semibold)
          .fixedSize(horizontal: false, vertical: true)
      }
      Text(verbatim: PlaybookAgentText.line(finding.location))
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
      Text(verbatim: PlaybookAgentText.block(finding.detail))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .textSelection(.enabled)
    .frame(maxWidth: .infinity, alignment: .leading)
    // On the window background, where every status color is measured (ThemeContrast).
    .padding(.leading, 10)
    .overlay(alignment: .leading) {
      Rectangle()
        .fill(finding.severity.tone.style(in: .content))
        .frame(width: 2)
    }
    .accessibilityElement(children: .combine)
  }
}

extension PlaybookRunFindings {
  func items(in section: PlaybookFindingSection) -> [LedgerFinding] {
    switch section {
    case .new: new
    case .reopened: reopened
    case .stillOpen: stillOpen
    case .resolved: resolved
    case .notRechecked: notRechecked
    case .notSent: notSent
    }
  }
}
