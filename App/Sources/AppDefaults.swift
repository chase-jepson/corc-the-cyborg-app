import CommandOSShell
import Foundation

/// Where Corc keeps its own defaults (settings, recents, usage opt-ins): the standard domain on a normal
/// launch. On a snapshot run it is a suite inside the run folder, so a snapshot can never read or write
/// Chase's real settings; a Debug run with `--corc-defaults-suite <path>` (the data-folder rehearsal, plan
/// §4.2) uses that suite the same way. Decided once, from the launch arguments, before anything reads a
/// default. A Release build never reads the Debug flag (`AppModel.resolveDataFolder` refuses it).
enum AppDefaults {
  /// The snapshot run's suite path; nil on a normal launch.
  static let snapshotSuitePath = SnapshotMode.run?.defaultsSuitePath

  /// The suite this run uses instead of the standard domain: the snapshot run's, else the Debug flag's.
  static let ownSuitePath: String? = snapshotSuitePath ?? debugSuitePath

  #if DEBUG
    /// `--corc-defaults-suite <path>`. A flag that can't be used stops the launch: never the standard domain, and
    /// never this Mac's own Release or Debug domain by its path (review-rn2 L3), checked before the suite opens.
    private static let debugSuitePath: String? = {
      switch DataFolderRehearsalFlags.defaultsSuite(in: ProcessInfo.processInfo.arguments) {
      case .success(let path):
        if let path, let problem = DataFolderRehearsalFlags.refusal(
          ofDefaultsSuite: path, preferences: DataFolderRehearsalFlags.thisMacPreferences)
        {
          AppModel.stopLaunch(problem.description)
        }
        return path
      case .failure(let problem): AppModel.stopLaunch(problem.description(for: DataFolderRehearsalFlags.defaultsSuite))
      }
    }()
  #else
    private static let debugSuitePath: String? = nil
  #endif

  /// `nonisolated(unsafe)`: set once, and `UserDefaults` is safe to use from any thread.
  nonisolated(unsafe) static let store: UserDefaults = {
    guard let ownSuitePath else { return .standard }
    // Never fall back to the standard domain on a snapshot run or a rehearsal.
    guard let suite = UserDefaults(suiteName: ownSuitePath) else {
      fatalError("Corc: the defaults suite \(ownSuitePath) could not be opened")
    }
    return suite
  }()
}
