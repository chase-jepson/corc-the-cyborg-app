import CommandOSShell
import SwiftUI
import ThemeCoreSwiftUI

/// Above a workspace whose folder went missing while it still has unsaved tabs: the workspace stays
/// open — those edits may be the only copy.
struct MissingFolderBanner: View {
  let project: ProjectContext

  var body: some View {
    Label(
      "Folder not found: “\(project.name)” is not at \(project.url.path). Your unsaved tabs stay open — copy what you need before you close them.",
      systemImage: "folder.badge.questionmark"
    )
    .font(.callout)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(ThemeRoleStyle(.missingFolderTint))
    .cockpitContentForeground()
  }
}

/// Shown when the selected recent project's folder is not there: moved, deleted, on a drive that is not
/// connected, or blocked by folder permissions. The project stays in recents until it is removed.
struct MissingProjectView: View {
  let project: ProjectContext

  var body: some View {
    ContentUnavailableView {
      Label("Folder Not Found", systemImage: "folder.badge.questionmark")
    } description: {
      Text("“\(project.name)” is not at \(project.url.path). It may be on a drive that is not connected, or it was moved or deleted.")
    } actions: {
      MissingFolderActions(project: project)
    }
    .cockpitContentForeground()
  }
}

/// What a missing folder offers wherever it says "Folder Not Found": the project view, and the file
/// tree of a workspace kept up for its unsaved tabs (QA pass 5 B6: the tree said it with no way on).
struct MissingFolderActions: View {
  @Environment(AppModel.self) private var model
  let project: ProjectContext

  var body: some View {
    Button("Remove from Recents") { model.removeRecent(project) }
    Button("Open Project…") { model.openProjectViaPanel() }
  }
}

extension EnvironmentValues {
  /// False while the open project's folder is missing: New Shell, New Agent and New Session are not
  /// offered (`MissingFolderPresentation.offersNewSessions`, QA pass 5 B6).
  var offersNewSessions: Bool {
    get { self[OffersNewSessionsKey.self] }
    set { self[OffersNewSessionsKey.self] = newValue }
  }
}

private struct OffersNewSessionsKey: EnvironmentKey {
  static let defaultValue = true
}
