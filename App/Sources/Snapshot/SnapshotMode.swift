import SnapshotCore

/// Whether this process is a snapshot run (`--commandos-snapshot`), decided once from the launch
/// arguments. What would reach outside the app on Chase's behalf checks it and stays quiet: a snapshot
/// never asks macOS about notifications (so it can never prompt), and keeps its defaults in the run.
enum SnapshotMode {
  static let run: SnapshotRun? = {
    guard case .snapshot(let run) = SnapshotLaunch.parse(arguments: CommandLine.arguments) else { return nil }
    return run
  }()

  static var isActive: Bool { run != nil }
}
