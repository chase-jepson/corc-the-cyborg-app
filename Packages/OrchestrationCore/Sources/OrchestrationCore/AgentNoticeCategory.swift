/// The notification category of Corc's agent alarms (e.g. "Codex opened a different
/// conversation"). macOS hides an app's notifications while the app is frontmost unless the app
/// asks; these must be seen right after a Relaunch, when Corc is frontmost. Waiting alerts have
/// their own category (`WaitingAlertPolicy.categoryIdentifier`) and rule.
public enum AgentNoticeCategory {
  public static let identifier = "commandos.agent-notice"

  public static func showsWhileFrontmost(_ categoryIdentifier: String) -> Bool {
    categoryIdentifier == identifier
  }
}
