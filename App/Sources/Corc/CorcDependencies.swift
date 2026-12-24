import CommandOSShell
import Foundation
import SettingsCore

/// What Corc's services read from the rest of the app: the live services the field maps of CorcAsksCore's and
/// CorcAnswerCore's READMEs name. Fixed by I0 and I0b, so a U-lane never changes `AppModel` to reach a service.
///
/// In a snapshot run (`isLive` is false) `automation` is nil, `playbooks` is the fixed stand-in `FakePlaybooks`
/// (not nil), and `waitingAlerts` exists but was never started. A service that reads these gates on `isLive`
/// first, and no service starts at all (`CorcServices.start()` is never called).
@MainActor
struct CorcDependencies {
  let settings: SettingsStore
  let launchEnvironment: ProcessLaunchEnvironment
  let agentLauncher: AgentLauncher
  /// nil in a snapshot run.
  let automation: AgentAutomationController?
  /// `FakePlaybooks` in a snapshot run; read it only when `isLive`.
  let playbooks: (any PlaybooksProviding)?
  let usage: UsageStore
  /// The waiting-alert monitor (`App/Sources/Sessions/WaitingAlertMonitor.swift`): U2 reads the policy for
  /// `AskPane.hasWaitingAlert`. `WaitingAlertMonitor.policy` is private today, so U2 opens it in that file
  /// (U2's file). Built in every run, started only when `isLive`.
  let waitingAlerts: WaitingAlertMonitor
  /// Focus a pane once its project shows (`SessionsLane.requestFocus`, R15's "Go to" path): call it after
  /// `selectProject` / `openProject`; the grid takes the request on its next refresh.
  let focusPane: @MainActor (UUID, ProjectContext.ID) -> Void
  /// The projects the app has open or listed, read when asked.
  let projects: @MainActor () -> [ProjectContext]
  /// Select a listed project (`AppModel.select`): the first step of a route that opens a pane or a file.
  let selectProject: @MainActor (ProjectContext.ID) -> Void
  /// Open a folder as a project (`AppModel.open`): for a project that has left the recents.
  let openProject: @MainActor (URL) -> Void
  /// False in a snapshot run: nothing of Corc starts (no panel, no sound, no call, no notification).
  let isLive: Bool
}
