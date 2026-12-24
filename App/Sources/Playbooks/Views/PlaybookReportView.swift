import PlaybookCore
import SwiftUI
import ThemeCoreSwiftUI

/// A run's `report.md`, read-only (plan §3.11, QA pass 3 B4): its blocks (`PlaybookReportText`) drawn
/// as headings, paragraphs, lists, quotes, code and rules, selectable, and only `https` links open —
/// the report is agent text that can quote anything the audited repository holds. The findings block
/// the runner read is left out while its findings are the sections above.
struct PlaybookReportView: View {
  let report: PlaybookShownReport

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Report")
        .font(.headline)
      // Lazy: only the blocks on screen are views (review-pbfix MED-1). `PlaybookReportText` caps the
      // count too.
      LazyVStack(alignment: .leading, spacing: 8) {
        ForEach(Array(report.blocks.enumerated()), id: \.offset) { _, block in
          PlaybookReportBlockView(block: block)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(12)
      // A border, not a fill: text and accent links stay on the window background (ThemeContrast).
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ThemeRoleStyle(.separator)))
      if report.isCut {
        Text("The report is longer than this window shows. Show Run in Finder opens the whole file.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    // Links that are not https are removed from the text already; this refuses any that slip through.
    .environment(\.openURL, OpenURLAction { url in PlaybookReportText.isOpenable(url) ? .systemAction : .discarded })
  }
}

/// One report block. Code sits on the Help code fill, a text pair ThemeContrast measures.
private struct PlaybookReportBlockView: View {
  let block: PlaybookReportBlock

  var body: some View {
    switch block {
    case .heading(let level, let text):
      prose(text)
        .font(Self.headingFont(level))
        .padding(.top, level <= 2 ? 4 : 0)
        .accessibilityAddTraits(.isHeader)
    case .paragraph(let text):
      prose(text)
    case .listItem(let marker, let depth, let text):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(verbatim: marker)
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .frame(minWidth: 14, alignment: .trailing)
        prose(text)
      }
      .padding(.leading, CGFloat(depth) * 16)
    case .quote(let text):
      prose(text)
        .foregroundStyle(.secondary)
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
          Rectangle()
            .fill(ThemeRoleStyle(.separator))
            .frame(width: 3)
        }
    case .code(let code):
      ScrollView(.horizontal, showsIndicators: false) {
        Text(verbatim: code)
          .font(.callout.monospaced())
          .textSelection(.enabled)
          .fixedSize(horizontal: true, vertical: true)
          .padding(10)
      }
      .background(ThemeRoleStyle(.helpBlockFill), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    case .rule:
      Divider()
        .padding(.vertical, 2)
    }
  }

  /// Text with a link stays plain `Text`, so a click follows the link (as in Help); the rest is
  /// selectable.
  @ViewBuilder
  private func prose(_ text: AttributedString) -> some View {
    if text.runs.contains(where: { $0.link != nil }) {
      Text(text)
        .fixedSize(horizontal: false, vertical: true)
    } else {
      Text(text)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  /// One style step per level down to Headline, never smaller than the body (`PlaybookReportHeadingStyle`).
  private static func headingFont(_ level: Int) -> Font {
    switch PlaybookReportHeadingStyle(level: level) {
    case .title2: .title2.weight(.semibold)
    case .title3: .title3.weight(.semibold)
    case .headline: .headline
    }
  }
}
