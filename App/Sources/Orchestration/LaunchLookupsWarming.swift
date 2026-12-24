import OrchestrationCore
import SwiftUI

extension View {
  /// While this view shows, `launcher` reads the launch lookups (status line, MED-4) for `directory`
  /// ahead, off the main thread, and again every `LaunchLookupFreshness.rewarmInterval`. A launch from here
  /// runs on the main thread, which never waits on a file: it then finds an answer younger than
  /// `LaunchLookupFreshness.maximumAge`, never an old one that fails closed (review-f2 B9, N1).
  func keepingLaunchLookupsFresh(_ launcher: AgentLauncher, directory: String) -> some View {
    task(id: directory) {
      while !Task.isCancelled {
        launcher.warmLaunchLookups(launchDirectory: directory)
        try? await Task.sleep(for: .seconds(LaunchLookupFreshness.rewarmInterval))
      }
    }
  }
}
