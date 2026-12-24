/// The notification category of a playbook result: new or reopened findings, unreadable findings, a
/// fence breach, a failed run, a stop for usage, a self-pause (plan D2). macOS hides an app's
/// notifications while the app is frontmost unless the app asks; Chase lives in Corc, so these
/// show then too, like the agent, usage and waiting alerts.
public enum PlaybookNoticeCategory {
  public static let identifier = "commandos.playbook"

  public static func showsWhileFrontmost(_ categoryIdentifier: String) -> Bool {
    categoryIdentifier == identifier
  }
}
