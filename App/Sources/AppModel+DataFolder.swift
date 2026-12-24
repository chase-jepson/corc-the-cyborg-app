import AppKit
import CommandOSShell
import OSLog
import SettingsCore
import ThemeCore

/// The data folder at launch (plan §4.2, §4.9): the Debug-only flags, the one move of the data folder and the
/// one-time switch to the Corc theme. `AppModel.init` runs `resolveDataFolder()` first and `switchThemeOnce`
/// right after it, before anything reads the folder or the theme. The logic is `DataFolderLaunch`'s
/// (CommandOSShell, tested there, and rehearsed there on a fake Application Support folder); this file only
/// hands it this Mac's facts.
extension AppModel {
  private static let dataFolderLog = Logger(subsystem: "dev.commandos.app", category: "data-folder")

  /// What `resolveDataFolder()` decided and did, for `switchThemeOnce(after:)`.
  struct DataFolderLaunchStep {
    let plan: DataFolderLaunchPlan
    let outcome: DataFolderOutcome
  }

  /// The plan for this build and its flags, the move, and the install of the folder this run uses. A flag
  /// that can't be used stops the launch: falling back to this Mac's folder is what the flags exist to prevent.
  static func resolveDataFolder() -> DataFolderLaunchStep {
    let plan = dataFolderPlan(ProcessInfo.processInfo.arguments)
    let outcome = DataFolderLaunch.resolve(
      plan, otherAppRunning: plan.kind == .migrating && otherAppRunning(), appCommit: appCommit,
      install: { CommandOSDataFolder.install($0) })
    dataFolderLog.notice(
      "data folder: \(String(describing: outcome.row), privacy: .public) -> \(outcome.folder.path, privacy: .public)")
    for warning in outcome.warnings {
      dataFolderLog.error("data folder warning: \(String(describing: warning), privacy: .public)")
    }
    if let notice = DataFolderNotice(outcome: outcome, applicationSupport: plan.applicationSupport) {
      dataFolderLog.error("data folder notice: \(notice.message, privacy: .public)")
      DataFolderNoticePresenter.showAfterLaunch(notice)
    }
    return DataFolderLaunchStep(plan: plan, outcome: outcome)
  }

  /// The one-time switch to the Corc theme (TH1's `ThemeSwitchOnce`), only when the plan allows it (Release;
  /// in Debug only under both rehearsal flags) and only from the move's record.
  static func switchThemeOnce(after step: DataFolderLaunchStep) {
    let result = DataFolderLaunch.switchThemeOnce(step.plan, outcome: step.outcome) { themeSwitched in
      let stored = AppDefaults.store.string(forKey: SettingKey.appTheme.rawValue).flatMap(ThemeID.init(rawValue:))
      let decision = ThemeSwitchOnce.decide(themeSwitched: themeSwitched, storedTheme: stored)
      if let theme = decision.setTheme { SettingsStore.shared.appTheme = theme }
      return decision.writeThemeSwitched
    }
    dataFolderLog.notice("theme switch: \(String(describing: result), privacy: .public)")
  }

  private static func dataFolderPlan(_ arguments: [String]) -> DataFolderLaunchPlan {
    let thisMac = CommandOSDataFolder.standardApplicationSupport
    #if DEBUG
      let plan = DataFolderLaunchPlan.debug(
        thisMac: thisMac, isSnapshot: SnapshotMode.isActive,
        override: launchFlag(CommandOSDataFolder.override(in: arguments), CommandOSDataFolder.overrideArgument),
        migrationRoot: launchFlag(
          DataFolderRehearsalFlags.migrationRoot(in: arguments), DataFolderRehearsalFlags.migrationRoot),
        hasOwnDefaults: AppDefaults.store !== UserDefaults.standard)
      switch plan {
      case .success(let plan): return plan
      case .failure(let problem): stopLaunch(problem.description)
      }
    #else
      if let refusal = DataFolderLaunchPlan.releaseRefusal(in: arguments) { stopLaunch(refusal) }
      return DataFolderLaunchPlan.release(thisMac: thisMac, isSnapshot: SnapshotMode.isActive)
    #endif
  }

  #if DEBUG
    /// A Debug flag's folder, or the launch stops with what to pass instead.
    private static func launchFlag(
      _ result: Result<URL?, CommandOSDataFolder.OverrideProblem>, _ flag: String
    ) -> URL? {
      switch result {
      case .success(let folder): return folder
      case .failure(let problem): stopLaunch(problem.description(for: flag))
      }
    }
  #endif

  /// Another running Release or Debug build of this app, besides this process (review-r1 L2).
  private static func otherAppRunning() -> Bool {
    let apps = NSWorkspace.shared.runningApplications.map {
      DataFolderOtherApp.RunningApp(bundleIdentifier: $0.bundleIdentifier, processIdentifier: $0.processIdentifier)
    }
    return DataFolderOtherApp.isRunning(in: apps, thisProcess: ProcessInfo.processInfo.processIdentifier)
  }

  /// The commit `install.sh` stamped into the app, for the move's record.
  private static var appCommit: String {
    Bundle.main.object(forInfoDictionaryKey: "CommandOSSourceCommit") as? String ?? "unknown"
  }

  /// Stops the launch with `message` on standard error. Also for `AppDefaults`, which decides before AppModel.
  nonisolated static func stopLaunch(_ message: String) -> Never {
    FileHandle.standardError.write(Data("Corc: \(message)\n".utf8))
    exit(EX_USAGE)
  }
}

/// Shows the data folder's notice once the app has finished launching: one alert with Show in Finder (when
/// the notice names places) and Dismiss. Never in a snapshot run.
@MainActor
enum DataFolderNoticePresenter {
  private static var observer: NSObjectProtocol?

  static func showAfterLaunch(_ notice: DataFolderNotice) {
    guard !SnapshotMode.isActive, observer == nil else { return }
    observer = NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
    ) { _ in
      MainActor.assumeIsolated {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        // After the other launch observers, so the alert never holds them up.
        DispatchQueue.main.async { present(notice) }
      }
    }
  }

  private static func present(_ notice: DataFolderNotice) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = notice.message
    if !notice.reveal.isEmpty { alert.addButton(withTitle: "Show in Finder") }
    alert.addButton(withTitle: "Dismiss")
    let answer = alert.runModal()
    if !notice.reveal.isEmpty && answer == .alertFirstButtonReturn {
      NSWorkspace.shared.activateFileViewerSelecting(notice.reveal)
    }
  }
}
