import CommandOSShell
import SessionAllocation
import SessionPaneCore
import SwiftUI
import ThemeCoreSwiftUI

/// The toolbar's "Agents…" sheet: Launch, Sessions and Messages (core-three F2 #4). A segmented picker
/// over them, not a `TabView`: in a sheet, macOS 27 drew the TabView's tab strip as one tiny "S…" chip
/// until it was clicked (QA 2026-09-30), and it is the only way to reach Previous sessions. Every tab
/// stays built (`KeptTabs`): the Launch tab keeps its pick, its messages and its agent, and its sheet-open advice
/// runs once per sheet (A9). Done closes it with a click: once the Launch tab's terminal has focus, Esc
/// goes to the agent (`SheetDoneBar`).
struct AgentsSheet: View {
  enum Tab: String, CaseIterable {
    case launch = "Launch"
    case sessions = "Sessions"
    case messages = "Messages"
  }

  let project: ProjectContext
  let launcher: AgentLauncher
  let usage: UsageStore

  @Environment(\.dismiss) private var dismiss
  @State private var tab = Tab.launch
  /// A Relaunch ask's Sign In from the Sessions tab, for the Launch tab to show (R23).
  @State private var signInRequest: Subscription?

  /// `initialTab`: the tab it opens on (Corc's bubble opens Messages, step 6 U2).
  init(project: ProjectContext, launcher: AgentLauncher, usage: UsageStore, initialTab: Tab = .launch) {
    self.project = project
    self.launcher = launcher
    self.usage = usage
    _tab = State(initialValue: initialTab)
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("Agents", selection: $tab) {
        ForEach(Tab.allCases, id: \.self) { tab in
          Text(tab.rawValue).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      .padding(8)
      Divider()
      KeptTabs(selection: tab) { tab, isShown in
        switch tab {
        case .launch:
          AgentLaunchView(
            project: project, launcher: launcher, usage: usage, isShown: isShown, signInRequest: $signInRequest)
        case .sessions:
          AgentSessionsView(project: project, launcher: launcher, usage: usage, isShown: isShown) { subscription in
            signInRequest = subscription
            self.tab = .launch
          }
        case .messages:
          MessagesView(project: project, isShown: isShown)
        }
      }
      SheetDoneBar(help: "Close the Agents sheet. Agents keep running.") { dismiss() }
    }
    .frame(minWidth: 560, minHeight: 420)
    // Only the theme's background here. Each tab applies the theme's text colors inside its own body:
    // they switch structure between System and a named theme, and here they would rebuild both kept
    // tabs, and lose what the Launch tab holds, on a theme switch.
    .cockpitSheetBackground()
  }
}
