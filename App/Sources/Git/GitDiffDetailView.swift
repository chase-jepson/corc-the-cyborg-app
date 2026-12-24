import SwiftUI
import GitPanelCore
import ThemeCoreSwiftUI

/// The diff-detail pane: a selected file's hunks, monospaced, +/- lines tinted. No selection, a
/// binary file, and a content-free rename each get their own short explanatory state instead of an
/// empty scroll view.
struct GitDiffDetailView: View {
  let selection: GitFileSelection?
  let diff: FileDiff?

  var body: some View {
    Group {
      if selection == nil {
        emptyState("Select a file to view its diff")
      } else if let diff {
        if diff.isBinary {
          emptyState("Binary file — no text diff")
        } else if diff.hunks.isEmpty {
          emptyState(diff.changeType == .renamed ? "Renamed, no content changes" : "No changes to show")
        } else {
          diffScrollView(diff)
        }
      } else {
        emptyState("Loading…")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func emptyState(_ text: String) -> some View {
    Text(text)
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func diffScrollView(_ diff: FileDiff) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        pathHeader(diff)
        ForEach(Array(diff.hunks.enumerated()), id: \.offset) { _, hunk in
          hunkHeader(hunk)
          ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
            diffLineRow(line)
          }
        }
      }
    }
  }

  private func pathHeader(_ diff: FileDiff) -> some View {
    HStack(spacing: 4) {
      if diff.changeType == .renamed, let oldPath = diff.oldPath, let newPath = diff.newPath {
        Text(oldPath).strikethrough()
        Text("→")
        Text(newPath)
      } else {
        Text(diff.newPath ?? diff.oldPath ?? "")
      }
    }
    .font(CockpitStyle.diff)
    .foregroundStyle(.secondary)
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func hunkHeader(_ hunk: DiffHunk) -> some View {
    Text("@@ -\(hunk.oldStart),\(hunk.oldCount) +\(hunk.newStart),\(hunk.newCount) @@ \(hunk.sectionHeading)")
      .font(CockpitStyle.diff)
      // System tertiary, not the theme's: the Git panel sits in the window's sidebar, which keeps the
      // system's colors in every theme (themes plan A14.1).
      .foregroundStyle(.tertiary)
      .padding(.horizontal, 8)
      .padding(.vertical, 2)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(SystemRoleStyle(.hunkFill))
  }

  private func diffLineRow(_ line: DiffLine) -> some View {
    HStack(spacing: 8) {
      Text(marker(for: line.kind))
        .foregroundStyle(.secondary)
      Text(line.text.isEmpty ? " " : line.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(CockpitStyle.diff)
    .padding(.horizontal, 8)
    .background(background(for: line.kind))
  }

  private func marker(for kind: DiffLine.Kind) -> String {
    switch kind {
    case .context: " "
    case .addition: "+"
    case .deletion: "-"
    }
  }

  /// System's diff tints in every theme: this diff draws inside the Git panel, in the window's sidebar
  /// (A14.1). The editor, in the content area, keeps the theme's diff colors.
  private func background(for kind: DiffLine.Kind) -> AnyShapeStyle {
    switch kind {
    case .context: AnyShapeStyle(Color.clear)
    case .addition: AnyShapeStyle(SystemRoleStyle(.diffAdded))
    case .deletion: AnyShapeStyle(SystemRoleStyle(.diffRemoved))
    }
  }
}
