import SwiftUI

/// The Settings window (⌘,): one tab per area, each a grouped `Form` in its own file
/// (unpublished plan "settings-and-help" §4).
struct SettingsView: View {
  static let width: CGFloat = 520
  static let height: CGFloat = 360

  @Environment(AppModel.self) private var model
  @State private var selection: Tab = .general

  /// The tabs, in order. The snapshot harness (`Snapshot/`) builds its window from `shownTabs`.
  enum Tab: CaseIterable, Identifiable {
    case general, agents, automation, terminal, editor, files, notifications, corc

    var id: Self { self }

    var title: String {
      switch self {
      case .general: "General"
      case .agents: "Agents"
      case .automation: "Automation"
      case .terminal: "Terminal"
      case .editor: "Editor"
      case .files: "Files"
      case .notifications: "Notifications & Usage"
      case .corc: "Corc"
      }
    }

    var systemImage: String {
      switch self {
      case .general: "gearshape"
      case .agents: "person.2"
      case .automation: "wand.and.stars"
      case .terminal: "terminal"
      case .editor: "doc.text"
      case .files: "folder"
      case .notifications: "bell"
      case .corc: "sparkles"
      }
    }
  }

  /// Whether Settings ▸ Corc is a tab of the real window (step 6 U4: it is). `shownTabs` filters on it, so a
  /// snapshot of any one tab still builds its window from the same list.
  static let isCorcTabShown = true

  /// The tabs the real window shows.
  static var shownTabs: [Tab] { Tab.allCases.filter { $0 != .corc || isCorcTabShown } }

  var body: some View {
    TabView(selection: $selection) {
      ForEach(Self.shownTabs) { tab in
        Self.content(for: tab)
          .tabItem { Label(tab.title, systemImage: tab.systemImage) }
          .tag(tab)
      }
    }
    .frame(width: Self.width, height: Self.height)
    // The Agents tab shows each account's sign-in and the Codex update note, so showing it checks
    // both again (PP5, R25): on a switch to it, and when the window comes back to the front on it. A
    // TabView revisit may skip `onAppear` (F1).
    .onChange(of: selection) { _, tab in checkIfAgents(tab) }
    .onHostingWindowBecomeKey { checkIfAgents(selection) }
  }

  private func checkIfAgents(_ tab: Tab) {
    guard tab == .agents else { return }
    model.usage.checkSignIn()
    model.usage.checkCodexUpdate()
  }

  @ViewBuilder
  static func content(for tab: Tab) -> some View {
    switch tab {
    case .general: GeneralSettingsTab()
    case .agents: AgentsSettingsTab()
    case .automation: AutomationSettingsTab()
    case .terminal: TerminalSettingsTab()
    case .editor: EditorSettingsTab()
    case .files: FilesSettingsTab()
    case .notifications: NotificationsSettingsTab()
    case .corc: CorcSettingsTab()
    }
  }
}
