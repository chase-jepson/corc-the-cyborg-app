import Darwin
import Foundation

/// How one launch treats the data folder (plan §4.2's first rows, §4.9), decided from the build and its flags
/// before anything reads the folder: which `DataFolderLaunchKind`, on which Application Support folder, and
/// whether the one-time switch to the Corc theme may run.
///
/// Only a Release build moves this Mac's folder and switches the theme. A Debug build moves a folder only under
/// the rehearsal's fake Application Support folder, and switches the theme only when its defaults are a suite of
/// its own as well — so no lane's Debug run moves Chase's data or writes his theme before the rename install.
public struct DataFolderLaunchPlan: Equatable, Sendable {
  public let kind: DataFolderLaunchKind
  /// The Application Support folder the data folder is in: this Mac's, or the rehearsal's.
  public let applicationSupport: URL
  /// Whether this launch runs the one-time theme switch (`DataFolderLaunch.switchThemeOnce`).
  public let switchesTheme: Bool

  public init(kind: DataFolderLaunchKind, in applicationSupport: URL, switchesTheme: Bool) {
    self.kind = kind
    self.applicationSupport = applicationSupport
    self.switchesTheme = switchesTheme
  }

  /// A Release launch on `thisMac`, this Mac's Application Support folder: the move may run, and the theme
  /// switch after it. A snapshot run never moves and never switches.
  public static func release(thisMac: URL, isSnapshot: Bool) -> DataFolderLaunchPlan {
    guard !isSnapshot else { return snapshot(thisMac: thisMac) }
    return DataFolderLaunchPlan(kind: .migrating, in: thisMac, switchesTheme: true)
  }

  /// A snapshot run: the data folder of its own home (where the data is now), never a move.
  static func snapshot(thisMac: URL) -> DataFolderLaunchPlan {
    DataFolderLaunchPlan(
      kind: .snapshotRun(CommandOSDataFolder.currentURL(inApplicationSupport: thisMac)), in: thisMac,
      switchesTheme: false)
  }

  /// The prefix of every launch flag a Release build refuses here: the Debug-only ones, whose names a Release
  /// build never holds (`Scripts/debug-hook-names.txt`), so it refuses them all by their family. The one `--corc-`
  /// flag a Release build runs, `--corc-move-project` (MV2's headless re-key), never gets here: `CommandOSMain`
  /// runs it first and exits before this refusal.
  public static let debugOnlyFlagPrefix = "--corc-"

  /// Why a Release launch with these `arguments` must stop, or nil. The Debug data folder and every other
  /// `--corc-` flag work only in Debug builds: a Release build that went on without them would use this Mac's
  /// folder and defaults, which is exactly what the flags exist to keep a run away from.
  public static func releaseRefusal(in arguments: [String]) -> String? {
    let flag = arguments.dropFirst().first {
      $0.hasPrefix(debugOnlyFlagPrefix) || $0.hasPrefix(CommandOSDataFolder.overrideArgument)
    }
    return flag.map { "\($0.prefix(200)) works only in Debug builds." }
  }
}

/// Another running app of THIS app (review-r1 L2): the plan's second signal of another instance (§4.2 step 1).
public enum DataFolderOtherApp {
  /// The Release id and the Debug id: a running build of either kind counts.
  public static let bundleIdentifiers: Set<String> = ["dev.commandos.app", "dev.commandos.app.debug"]

  /// One running app, as `NSWorkspace` lists it.
  public struct RunningApp: Equatable, Sendable {
    public let bundleIdentifier: String?
    public let processIdentifier: Int32

    public init(bundleIdentifier: String?, processIdentifier: Int32) {
      self.bundleIdentifier = bundleIdentifier
      self.processIdentifier = processIdentifier
    }
  }

  /// Whether an app in `apps` other than `thisProcess` has one of `bundleIdentifiers`.
  public static func isRunning(in apps: [RunningApp], thisProcess: Int32) -> Bool {
    apps.contains { app in
      app.processIdentifier != thisProcess && app.bundleIdentifier.map(bundleIdentifiers.contains) == true
    }
  }
}

/// What the one-time theme switch did at this launch.
public enum DataFolderThemeStep: Equatable, Sendable {
  /// The plan does not switch at this launch (a Debug run without the full rehearsal, a snapshot).
  case notThisLaunch
  /// The folder holds no record of a move into it: a fresh install, a deferred or failed move, an update.
  case noRecord
  /// The record could not be read (a corrupt file counts): no switch (review-th1).
  case recordUnreadable(code: Int32)
  /// The record says the switch already ran.
  case alreadySwitched
  /// `decide` wrote nothing, though the record says the switch has not run.
  case declined
  /// The theme was switched and the record now says so.
  case switched
  /// The theme was switched, but the record still says it was not: the next launch switches again.
  case switchedRecordNotWritten(code: Int32)
}

/// The data folder's launch path (plan §4.2, §4.9; RN2): the move, the install of its folder, and the one-time
/// theme switch, in that order, before anything else reads the folder or the theme. The App runs this on the
/// real folders; the rehearsal runs the same code on a fake Application Support folder.
public enum DataFolderLaunch {
  /// The folder for this run (R1's call shape): `DataFolderMigration(...).run()` for `plan`, then the
  /// outcome's folder installed in EVERY row (review-r1 L5) — as the override for a Debug override run, else as
  /// the resolved folder. `otherAppRunning`: `DataFolderOtherApp.isRunning` (read only when the move may run).
  public static func resolve(
    _ plan: DataFolderLaunchPlan, otherAppRunning: Bool, appCommit: String, install: (DataFolderInstall) -> Void,
    fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem(), now: @escaping @Sendable () -> Date = { Date() }
  ) -> DataFolderOutcome {
    let migration = DataFolderMigration(
      applicationSupport: plan.applicationSupport, kind: plan.kind, otherAppRunning: otherAppRunning,
      appCommit: appCommit, fileSystem: fileSystem, now: now)
    let outcome = migration.run()
    if case .debugOverride(let folder) = plan.kind {
      install(.override(folder))
    } else {
      install(.resolved(outcome.folder))
    }
    return outcome
  }

  /// The one-time switch to the Corc theme (§4.9, TH1's `ThemeSwitchOnce`), right after `resolve`: only when
  /// `plan.switchesTheme`, and only from the record of a move INTO the folder this run uses
  /// (`DataFolderMigrationRecord.read`). `decide` gets the record's `themeSwitched`, applies the decision to the
  /// settings, and says whether to write `themeSwitched: true`; it is never called without a record. The theme
  /// is written before the record, so a crash between them switches again at the next launch, never not at all.
  public static func switchThemeOnce(
    _ plan: DataFolderLaunchPlan, outcome: DataFolderOutcome,
    fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem(), decide: (_ themeSwitched: Bool) -> Bool
  ) -> DataFolderThemeStep {
    guard plan.switchesTheme else { return .notThisLaunch }
    let record: DataFolderMigrationRecord?
    do {
      record = try DataFolderMigrationRecord.read(inDataFolder: outcome.folder, fileSystem: fileSystem)
    } catch {
      return .recordUnreadable(code: (error as? DataFolderIOError)?.code ?? EINVAL)
    }
    guard let record else { return .noRecord }
    guard decide(record.themeSwitched) else { return record.themeSwitched ? .alreadySwitched : .declined }
    do {
      try record.with(themeSwitched: true).write(inDataFolder: outcome.folder, fileSystem: fileSystem)
    } catch {
      return .switchedRecordNotWritten(code: (error as? DataFolderIOError)?.code ?? EIO)
    }
    return .switched
  }
}
