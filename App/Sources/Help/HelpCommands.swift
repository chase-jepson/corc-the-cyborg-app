import AppKit
import CommandOSShell
import HelpCore
import SwiftUI

/// The Help menu, replacing the stock "Corc the Cyborg Help" item (which only said Help isn't available):
/// Corc the Cyborg Help (⌘?), Keyboard Shortcuts, Send Feedback…, Report an Issue…, Show Data Folder.
struct HelpCommands: View {
  @Environment(\.openWindow) private var openWindow

  private static var newIssueURL: URL {
    FeedbackIssue.newIssueURL(
      appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
      macOS: ProcessInfo.processInfo.operatingSystemVersion)
  }

  var body: some View {
    CatalogMenuButton(.help) { openWindow(id: HelpView.windowID) }
    Button("Keyboard Shortcuts") {
      HelpNavigator.shared.show(topicID: HelpLibrary.keyboardShortcutsTopicID)
      openWindow(id: HelpView.windowID)
    }
    Divider()
    Button("Send Feedback…") { NSWorkspace.shared.open(Self.newIssueURL) }
    Button("Report an Issue…") { NSWorkspace.shared.open(FeedbackIssue.issuesURL) }
    Button("Show Data Folder") { Self.revealDataFolder() }
  }

  /// Selects the data folder in Finder — `~/Library/Application Support/CommandOS`, or the Debug-only
  /// override this run uses (`CommandOSDataFolder.url`) — creating it if it is not there yet.
  private static func revealDataFolder() {
    let folder = CommandOSDataFolder.url
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    NSWorkspace.shared.activateFileViewerSelecting([folder])
  }
}
