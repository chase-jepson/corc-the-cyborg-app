import DocumentCore
import SwiftUI
import ThemeCoreSwiftUI

/// Surfaces a refused save: the file changed on disk since it was opened. The three choices map
/// directly to `DocumentReconciler`'s ruled paths (`FileWorkspaceViewModel.resolveConflict` applies
/// whichever the owner picks) — nothing here silently discards either side.
struct SaveConflictBanner: View {
  let conflict: Conflict
  /// Why the last choice changed nothing (an unreadable disk file or unsafe merge bytes).
  var note: String?
  let onChoose: (ReconciliationChoice) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(
        "This file changed on disk since you opened it.",
        systemImage: "exclamationmark.triangle.fill"
      )
      .foregroundStyle(ThemeRoleStyle(.warning))
      .font(CockpitStyle.sectionHeader)

      Text("Choose how to reconcile your edit with the file on disk.")
        .font(CockpitStyle.metadata)
        .foregroundStyle(.secondary)

      if let note {
        Text(note)
          .font(CockpitStyle.metadata)
          .foregroundStyle(ThemeRoleStyle(.errorText))
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack {
        Button("Reload From Disk") { onChoose(.reload) }
        Button("Keep Mine") { onChoose(.keepLocal) }
        Button("Merge") { onChoose(.merge) }
        Spacer()
      }
    }
    .padding(10)
    .background(ThemeRoleStyle(.saveConflictTint))
    .accessibilityElement(children: .contain)
  }
}
