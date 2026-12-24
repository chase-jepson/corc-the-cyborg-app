import Foundation
import SnapshotCore

/// The app's entry point. A normal launch runs `CommandOSApp` exactly as before. Only an explicit
/// `--commandos-snapshot <run folder>` runs the headless snapshot harness instead (`Snapshot/`), which
/// renders views to PNG files and never puts a window on screen. A malformed snapshot flag stops here:
/// falling through to a normal launch would open the app's windows.
///
/// `--corc-move-project` comes first: the headless re-key that Chase's code-folder script runs
/// (`ProjectMove/`). It exits before any app object, window or service exists, a malformed use included.
@main
enum CommandOSMain {
  @MainActor
  static func main() {
    if ProjectMoveMode.isAsked(CommandLine.arguments) {
      ProjectMoveMode.run(CommandLine.arguments)
    }
    switch SnapshotLaunch.parse(arguments: CommandLine.arguments) {
    case .normal:
      CommandOSApp.main()
    case .snapshot(let run):
      SnapshotRunner.run(run)
    case .invalid(let reason):
      FileHandle.standardError.write(Data("Corc: \(reason)\n".utf8))
      exit(SnapshotRunner.ExitCode.usage)
    }
  }
}
