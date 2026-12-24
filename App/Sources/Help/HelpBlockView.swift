import HelpCore
import SwiftUI
import ThemeCoreSwiftUI

/// One parsed Help block: heading, paragraph, list, table, code or callout.
struct HelpBlockView: View {
  let block: HelpBlock

  var body: some View {
    switch block {
    case .heading(let level, let text):
      Text(text.text)
        .font(level == 2 ? .title2.weight(.semibold) : .headline)
        .padding(.top, level == 2 ? 14 : 6)
        .accessibilityAddTraits(.isHeader)
    case .paragraph(let text):
      prose(text)
    case .bulletList(let items):
      list(items) { _ in "•" }
    case .numberedList(let items):
      list(items) { "\($0 + 1)." }
    case .table(let table):
      HelpTableView(table: table)
    case .code(let code):
      ScrollView(.horizontal, showsIndicators: false) {
        Text(code)
          .font(.callout.monospaced())
          .textSelection(.enabled)
          .padding(12)
      }
      .background(ThemeRoleStyle(.helpBlockFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    case .callout(let text):
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Image(systemName: "info.circle")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
        prose(text)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(ThemeRoleStyle(.helpBlockFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
  }

  private func prose(_ text: HelpInline) -> some View {
    HelpText(inline: text)
      .lineSpacing(3)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func list(_ items: [HelpInline], marker: @escaping (Int) -> String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(marker(index))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(minWidth: 14, alignment: .trailing)
          prose(item)
        }
      }
    }
  }
}

/// Inline Help text. Runs without links are selectable, so paths and names can be copied; runs
/// with links stay plain `Text`, so a click follows the link.
struct HelpText: View {
  let inline: HelpInline

  var body: some View {
    if inline.links.isEmpty {
      Text(inline.text).textSelection(.enabled)
    } else {
      Text(inline.text)
    }
  }
}

/// A Help table on a `Grid`: header in secondary text, hairlines between rows, shortcut cells as
/// key caps. Leading columns take their natural width (topics keep them short); the last column
/// takes the rest, so long text wraps there.
struct HelpTableView: View {
  let table: HelpTable

  var body: some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
      GridRow {
        ForEach(Array(table.header.enumerated()), id: \.offset) { column, cell in
          self.cell(Text(cell.text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary), column)
        }
      }
      ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
        Divider()
          .gridCellUnsizedAxes(.horizontal)
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
            if let keys = ShortcutText.keyCapTokens(cell.plainText) {
              self.cell(KeyCapsView(tokens: keys), column)
            } else {
              self.cell(HelpText(inline: cell).lineSpacing(2), column)
            }
          }
        }
      }
    }
  }

  @ViewBuilder
  private func cell(_ content: some View, _ column: Int) -> some View {
    if column == table.header.count - 1 {
      content
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      content
        .fixedSize()
    }
  }
}

/// Shortcut glyphs as small key caps: ⌘P, Return, ⌘1 – ⌘9.
struct KeyCapsView: View {
  let tokens: [KeyCapToken]

  var body: some View {
    HStack(spacing: 4) {
      ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
        switch token {
        case .key(let key):
          Text(key)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(ThemeRoleStyle(.keyCapFill), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(ThemeRoleStyle(.keyCapBorder)))
        case .separator(let separator):
          Text(separator.trimmingCharacters(in: .whitespaces))
            .foregroundStyle(.secondary)
        }
      }
    }
    .fixedSize()
    .accessibilityElement(children: .combine)
  }
}
