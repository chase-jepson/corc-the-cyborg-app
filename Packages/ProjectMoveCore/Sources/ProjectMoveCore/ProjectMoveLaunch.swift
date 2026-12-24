import CommandOSShell
import Foundation

/// MV2's headless mode on the command line (README, "MV2's contract"):
///
///     <app> --corc-move-project <old> <new> --save-plan <file>   the dry run: changes nothing, saves the plan
///     <app> --corc-move-project <old> <new> --go <file>          runs the saved plan, or goes on with it
///
/// A Debug build also takes `--commandos-data-folder <folder>`, a test data folder (`ProjectMoveDataFolder`).
/// The dry run is the default: only `--go` changes anything. The flag comes first, and nothing else may follow
/// it: a flag the mode does not read stops it (exit 64), and never falls through to the app's normal launch,
/// which would open its windows.
public enum ProjectMoveLaunch: Equatable, Sendable {
  /// Not the mode: the app launches as it always does.
  case notThisMode
  case run(ProjectMoveRequest)
  /// The mode's flag with arguments it can't use.
  case invalid(String)

  public static let goFlag = "--go"
  public static let savePlanFlag = "--save-plan"
  public static let usage =
    "Use: \(ProjectMoveHeadless.flag) <old folder> <new folder> \(savePlanFlag) <file>, "
    + "or \(ProjectMoveHeadless.flag) <old folder> <new folder> \(goFlag) <file>."

  /// Whether `arguments` (the first is the executable) ask for the mode: any argument that starts with its
  /// flag does, so a misspelled use stops in the mode instead of launching the app.
  public static func isAsked(_ arguments: [String]) -> Bool {
    arguments.dropFirst().contains { $0.hasPrefix(ProjectMoveHeadless.flag) }
  }

  public static func parse(arguments: [String]) -> ProjectMoveLaunch {
    guard isAsked(arguments) else { return .notThisMode }
    let rest = Array(arguments.dropFirst())
    guard rest.first == ProjectMoveHeadless.flag else {
      return .invalid("\(ProjectMoveHeadless.flag) must come first, as its own word.")
    }
    guard rest.count >= 3, !rest[1].hasPrefix("-"), !rest[2].hasPrefix("-") else {
      return .invalid("\(ProjectMoveHeadless.flag) needs the old folder and the new folder after it.")
    }
    var values: [String: String] = [:]
    var index = 3
    while index < rest.count {
      let option = rest[index]
      guard [goFlag, savePlanFlag, CommandOSDataFolder.overrideArgument].contains(option) else {
        return .invalid("\(option.prefix(200)) is not a word this mode reads.")
      }
      guard values[option] == nil else { return .invalid("\(option) is given more than once.") }
      guard index + 1 < rest.count, !rest[index + 1].isEmpty, !rest[index + 1].hasPrefix("-") else {
        return .invalid("\(option) needs a full path after it.")
      }
      values[option] = rest[index + 1]
      index += 2
    }
    for option in [goFlag, savePlanFlag] {
      if let path = values[option], !path.hasPrefix("/") { return .invalid("\(option) needs a full path, not \(path.prefix(200)).") }
    }
    let action: ProjectMoveRequest.Action
    switch (values[savePlanFlag], values[goFlag]) {
    case (_?, _?): return .invalid("Give \(savePlanFlag) or \(goFlag), not both.")
    case (nil, let plan?): action = .go(savedPlan: URL(fileURLWithPath: plan))
    case (let plan?, nil): action = .dryRun(savingTo: URL(fileURLWithPath: plan))
    case (nil, nil): return .invalid("The dry run saves its plan: give \(savePlanFlag) <file>.")
    }
    return .run(
      ProjectMoveRequest(
        oldRoot: rest[1], newRoot: rest[2], action: action,
        dataFolderOverride: values[CommandOSDataFolder.overrideArgument]))
  }
}

/// What one run of the mode is asked to do.
public struct ProjectMoveRequest: Equatable, Sendable {
  public enum Action: Equatable, Sendable {
    /// The dry run: the plan computed and saved to a new file. Nothing else changes.
    case dryRun(savingTo: URL)
    /// The saved plan run, or a stopped run of it gone on with.
    case go(savedPlan: URL)
  }

  public let oldRoot: String
  public let newRoot: String
  public let action: Action
  /// `--commandos-data-folder`'s folder as given: Debug builds only (`ProjectMoveDataFolder`).
  public let dataFolderOverride: String?

  public init(oldRoot: String, newRoot: String, action: Action, dataFolderOverride: String? = nil) {
    self.oldRoot = oldRoot
    self.newRoot = newRoot
    self.action = action
    self.dataFolderOverride = dataFolderOverride
  }
}
