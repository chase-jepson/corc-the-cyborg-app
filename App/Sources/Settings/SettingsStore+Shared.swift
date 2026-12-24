import Foundation
import SettingsCore

extension SettingsStore {
  /// The app's one settings store, the only writer of `commandos.settings.*` (A4). Views reach it
  /// through `AppModel.settings` in the environment; the launch defaults in
  /// `AgentToolchainConfiguration` read it here, since a launch picker takes them as its initial state.
  static let shared = SettingsStore(defaults: AppDefaults.store)
}
