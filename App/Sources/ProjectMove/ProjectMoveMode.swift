import CommandOSShell
import Darwin
import Foundation
import ProjectMoveCore

/// `--corc-move-project`: the headless re-key that Chase's code-folder script runs in the installed app when the
/// code folder moves (step 6 MV2; Packages/ProjectMoveCore/README.md, "MV2's contract"). `CommandOSMain` calls it
/// before anything else, and it exits here: no app object, no window, no Dock icon, no service, no move of the
/// data folder. The work is ProjectMoveCore's; this file gives it the build's kind, the app's own defaults
/// domain and the App's own defaults keys.
enum ProjectMoveMode {
  /// The App's defaults that store paths, by the App's own keys: AppModel's recents and the project open at
  /// the last quit, and EditorTabMemory's remembered tabs. CommandOSShell's ProjectMoveModeSourceTests pins
  /// each key and form to its owner's line.
  static let defaultsKeys = [
    ProjectMoveAppDefault(key: "commandos.recentProjectPaths", form: .pathList, holdsProjects: true),
    ProjectMoveAppDefault(key: "commandos.lastOpenProjectPath", form: .path, holdsProjects: true),
    ProjectMoveAppDefault(key: "commandos.editor.rememberedTabs", form: .tabLists, holdsProjects: false),
  ]

  #if DEBUG
  static let isDebugBuild = true
  #else
  static let isDebugBuild = false
  #endif

  /// Whether the launch asks for the mode: any argument that starts with its flag.
  static func isAsked(_ arguments: [String]) -> Bool {
    ProjectMoveLaunch.isAsked(arguments)
  }

  /// Runs the mode on `arguments` and exits with its status. Stop signals are ignored first, so a Ctrl-C or a
  /// TERM never stops a step midway; the main thread then only waits.
  static func run(_ arguments: [String]) -> Never {
    ProjectMoveHeadlessRun.ignoreStopSignals()
    let mode = ProjectMoveHeadlessRun(
      isDebugBuild: isDebugBuild, applicationSupport: CommandOSDataFolder.standardApplicationSupport,
      defaultsDomain: Bundle.main.bundleIdentifier, defaultsKeys: defaultsKeys)
    Task.detached {
      exit(await mode.run(arguments))
    }
    dispatchMain()
  }
}
