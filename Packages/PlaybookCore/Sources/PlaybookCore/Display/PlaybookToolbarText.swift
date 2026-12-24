/// What the main window's Playbooks toolbar button says beside its dot: its help, and what VoiceOver
/// reads. QA pass 5 B7: with only a self-paused playbook pending it said "new results"; there were none.
public struct PlaybookToolbarText: Equatable, Sendable {
  public let help: String
  public let accessibilityLabel: String

  /// `hasUnread`: the dot shows (an unread run or a self-paused playbook). `hasUnreadRun`: an unread run.
  public init(hasUnread: Bool, hasUnreadRun: Bool) {
    let news: String? =
      if !hasUnread { nil } else if hasUnreadRun { "new results" } else { "a playbook paused itself" }
    help = news.map { "Playbooks: \($0)" } ?? "Playbooks"
    accessibilityLabel = news.map { "Playbooks, \($0)" } ?? "Playbooks"
  }
}
