import HelpCore
import SwiftUI
import ThemeCoreSwiftUI

/// A place in Help: a topic, and optionally one of its `##` sections.
struct HelpSelection: Hashable {
  let topicID: String
  var sectionID: String?
}

/// The Corc the Cyborg Help window (Help ▸ Corc the Cyborg Help): grouped topics and a search field in the sidebar, the selected
/// topic rendered natively on the right. Help ▸ Keyboard Shortcuts opens it on that topic through
/// `HelpNavigator`.
struct HelpView: View {
  static let windowID = "help"

  /// Column and window widths. The window minimum is the widest sidebar plus the detail minimum (the split view keeps the sidebar width), so the content
  /// always fits the window (11-07: at 900 pt the content drew wider than the window, clipped on both sides).
  static let sidebarMinWidth: CGFloat = 200
  static let detailMinWidth: CGFloat = 520
  static let sidebarMaxWidth: CGFloat = 320
  static let windowMinWidth: CGFloat = sidebarMaxWidth + detailMinWidth
  static let windowDefaultWidth: CGFloat = 920
  static let windowDefaultHeight: CGFloat = 680
  static let windowMinHeight: CGFloat = 480

  /// Parsed once per launch; the topics are bundled, so they cannot change while the app runs.
  private static let library = Result { try HelpLibrary.bundled() }

  @State private var selection: HelpSelection?
  @State private var query = ""
  private let navigator = HelpNavigator.shared

  var body: some View {
    Group {
      switch Self.library {
      case .success(let library):
        splitView(library)
      case .failure(let error):
        ContentUnavailableView(
          "Help could not be loaded", systemImage: "exclamationmark.triangle",
          description: Text(String(describing: error)))
      }
    }
    .frame(minWidth: Self.windowMinWidth, minHeight: Self.windowMinHeight)
    // Never restored at launch, so a relaunch cannot bring Help back without the workspace window.
    .background(HostWindowReader { $0.isRestorable = false })
  }

  private func splitView(_ library: HelpLibrary) -> some View {
    NavigationSplitView {
      HelpSidebar(library: library, query: query, selection: $selection)
        .navigationSplitViewColumnWidth(min: Self.sidebarMinWidth, ideal: 240, max: Self.sidebarMaxWidth)
    } detail: {
      // The theme's text colors for the topic, not for the sidebar (A14.2).
      Group {
        if let selection, let topic = library.topic(selection.topicID) {
          HelpTopicView(topic: topic, sectionID: selection.sectionID) { self.selection = HelpSelection(topicID: $0) }
            .id(topic.id)
        } else {
          ContentUnavailableView("Select a topic", systemImage: "book")
        }
      }
      .frame(minWidth: Self.detailMinWidth)
      .cockpitContentForeground()
    }
    .searchable(text: $query, placement: .sidebar, prompt: "Search Help")
    .onChange(of: query) {
      // A section picked from search results has no row once the search clears; keep the topic.
      if query.isEmpty, let current = selection { selection = HelpSelection(topicID: current.topicID) }
    }
    .onAppear { applyRequest(in: library, fallback: true) }
    .onChange(of: navigator.request) { applyRequest(in: library, fallback: false) }
  }

  /// Shows the topic Help ▸ Keyboard Shortcuts asked for; otherwise, on first appearance, the
  /// first topic.
  private func applyRequest(in library: HelpLibrary, fallback: Bool) {
    if let request = navigator.takeRequest(), library.topic(request.topicID) != nil {
      query = ""
      selection = HelpSelection(topicID: request.topicID)
    } else if fallback, selection == nil, let first = library.topics.first {
      selection = HelpSelection(topicID: first.id)
    }
  }
}
