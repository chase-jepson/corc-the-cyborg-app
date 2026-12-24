/// History's explanation while a failed rotation offers Show Details. The board's own banner holds
/// the exact reason; generation lineage records starts and endings, not rollback causes.
public enum RotationHistoryNotice {
  public static func failure(in banners: [PaneAutomationBanner]) -> String? {
    banners.first {
      $0.source == .rotation && $0.buttons.contains { $0.action == .showDetails }
    }?.text
  }
}
