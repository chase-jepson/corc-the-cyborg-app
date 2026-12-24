import Foundation
import XCTest

/// Step 6 MV2: the headless re-key mode `--corc-move-project` (App/Sources/ProjectMove, ProjectMoveCore). The App
/// has no test target, so these pin the SOURCE TEXT: the mode runs first in `CommandOSMain` and exits there, in
/// Release builds too; its glue names no app object, window, service or data-folder move; it chooses no action
/// itself (the core's parse makes the dry run the default); its defaults keys and domain are the App's own; and
/// `project.yml` links ProjectMoveCore. Text only: the core's tests and the synthetic run prove the behavior.
final class ProjectMoveModeSourceTests: XCTestCase {
  private static let main = "App/Sources/CommandOSMain.swift"
  private static let glueFolder = "App/Sources/ProjectMove"
  private static let glue = "App/Sources/ProjectMove/ProjectMoveMode.swift"

  private func code(_ path: String) throws -> String { try CorcPin.code(path) }

  private func trimmedLines(_ source: String) -> [String] {
    source.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  /// The trimmed lines of `static func main()` in CommandOSMain.
  private func mainBody() throws -> [String] {
    let lines = trimmedLines(try code(Self.main))
    let start = try XCTUnwrap(lines.firstIndex(of: "static func main() {"))
    return Array(lines[(start + 1)...])
  }

  /// ⟲ (mutant: the mode's branch after the snapshot switch) The mode is the FIRST thing `main()` does: its branch
  /// comes before the snapshot parse and before `CommandOSApp.main()`, and holds only the mode's run, which never
  /// returns.
  func testTheModeRunsFirstAndExits() throws {
    let body = try mainBody()
    XCTAssertEqual(Array(body.prefix(3)), [
      "if ProjectMoveMode.isAsked(CommandLine.arguments) {",
      "ProjectMoveMode.run(CommandLine.arguments)",
      "}",
    ])
    let snapshot = try XCTUnwrap(body.firstIndex { $0.contains("SnapshotLaunch.parse(") })
    let app = try XCTUnwrap(body.firstIndex(of: "CommandOSApp.main()"))
    XCTAssertGreaterThan(snapshot, 2)
    XCTAssertGreaterThan(app, snapshot)
    let glue = try code(Self.glue)
    XCTAssertTrue(glue.contains("static func run(_ arguments: [String]) -> Never {"))
    XCTAssertTrue(glue.contains("exit(await mode.run(arguments))"))
    XCTAssertTrue(trimmedLines(glue).contains("dispatchMain()"))
  }

  /// ⟲ (mutant: the branch inside `#if DEBUG`) The mode is in Release builds, where the script runs it and looks for
  /// its flag in the binary: CommandOSMain holds no `#if`, and the glue's one `#if DEBUG` only sets the build's kind.
  func testTheModeIsInReleaseBuilds() throws {
    XCTAssertFalse(try code(Self.main).contains("#if"))
    let glue = trimmedLines(try code(Self.glue))
    XCTAssertEqual(glue.filter { $0.hasPrefix("#") }, ["#if DEBUG", "#else", "#endif"])
    let start = try XCTUnwrap(glue.firstIndex(of: "#if DEBUG"))
    XCTAssertEqual(Array(glue[start...(start + 4)]), [
      "#if DEBUG", "static let isDebugBuild = true", "#else", "static let isDebugBuild = false", "#endif",
    ])
  }

  /// ⟲ (mutant: the glue imports AppKit, or names the app's model) The mode's glue names no app object, window,
  /// activation, service, defaults store or data-folder move, and imports neither AppKit nor SwiftUI.
  func testTheModeNamesNoAppWindowOrService() throws {
    let files = try CorcPin.swiftFiles(under: Self.glueFolder)
    XCTAssertEqual(files, [Self.glue])
    let banned = [
      "CommandOSApp", "AppDelegate", "AppModel", "NSApplication", "NSApp", "NSWindow", "NSWorkspace", "activate(",
      "setActivationPolicy", "AppDefaults", "UserDefaults", "SettingsStore", "UsageStore", "AgentAutomationHub",
      "PlaybookService", "DataFolderMigration", "DataFolderLaunch", "install(", "ProjectMoveDefaultsDomain",
      "CFPreferences", ".write(", "ProjectMove(",
    ]
    for file in files {
      let source = try code(file)
      for name in banned { XCTAssertFalse(source.contains(name), "\(file) names \(name)") }
      for line in trimmedLines(source) where line.hasPrefix("import ") {
        XCTAssertTrue(
          ["import CommandOSShell", "import Darwin", "import Foundation", "import ProjectMoveCore"].contains(line),
          "\(file): \(line)")
      }
    }
  }

  /// ⟲ (mutant: the glue adds `--go`) The glue chooses no action: it hands the launch arguments, whole, to the
  /// core, whose parse makes the dry run the default and runs a plan only on `--go`.
  func testTheGlueChoosesNoAction() throws {
    let glue = try code(Self.glue)
    for word in ["--go", "--save-plan", ".go(", ".dryRun(", "dryRun(", "go(savedPlanAt"] {
      XCTAssertFalse(glue.contains(word), "the glue names \(word)")
    }
    XCTAssertEqual(glue.components(separatedBy: "mode.run(").count - 1, 1)
    XCTAssertTrue(glue.contains("mode.run(arguments)"))
    XCTAssertTrue(try code(Self.main).contains("ProjectMoveMode.run(CommandLine.arguments)"))
  }

  /// ⟲ (mutant, review-mv2's: a defaults write inside `run(_:)` before `let mode =`) `run(_:)` is exactly its four
  /// statements: the signals ignored, the core's run built, the core run in a detached task that exits, the main
  /// thread parked. Nothing of the App's glue reads or writes the defaults or the data folder before the core's
  /// own checks.
  func testRunIsExactlyItsFourStatements() throws {
    let lines = try code(Self.glue).components(separatedBy: "\n")
    let start = try XCTUnwrap(lines.firstIndex(of: "  static func run(_ arguments: [String]) -> Never {"))
    let end = try XCTUnwrap(lines[start...].firstIndex(of: "  }"), "run(_:) has no closing brace at two-space indent")
    let body = lines[start...end].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    XCTAssertEqual(body, [
      "static func run(_ arguments: [String]) -> Never {",
      "ProjectMoveHeadlessRun.ignoreStopSignals()",
      "let mode = ProjectMoveHeadlessRun(",
      "isDebugBuild: isDebugBuild, applicationSupport: CommandOSDataFolder.standardApplicationSupport,",
      "defaultsDomain: Bundle.main.bundleIdentifier, defaultsKeys: defaultsKeys)",
      "Task.detached {",
      "exit(await mode.run(arguments))",
      "}",
      "dispatchMain()",
      "}",
    ])
  }

  /// ⟲ (mutant: the signals ignored after the run starts) The stop signals are ignored before anything else runs.
  func testTheStopSignalsAreIgnoredFirst() throws {
    let lines = trimmedLines(try code(Self.glue))
    let start = try XCTUnwrap(lines.firstIndex(of: "static func run(_ arguments: [String]) -> Never {"))
    XCTAssertEqual(lines[start + 1], "ProjectMoveHeadlessRun.ignoreStopSignals()")
  }

  /// The literal of `<declaration> = "<value>"` in `path`'s code.
  private func literal(_ declaration: String, in path: String) throws -> String {
    let line = try XCTUnwrap(trimmedLines(try code(path)).first { $0.hasPrefix(declaration + " = \"") }, "\(path): \(declaration)")
    return String(line.dropFirst(declaration.count + 4).dropLast())
  }

  /// ⟲ (mutant: a key spelled otherwise in the glue) The glue's defaults keys are the App's own: AppModel's recents
  /// and last project and EditorTabMemory's tabs, each in the form its owner stores (a string array, a string,
  /// `RememberedTabs.encode`'s data).
  func testTheDefaultsKeysAreTheAppsOwn() throws {
    let model = "App/Sources/AppModel.swift"
    let tabs = "App/Sources/Files/EditorTabMemory.swift"
    let recents = try literal("private let recentsKey", in: model)
    let last = try literal("private let lastOpenKey", in: model)
    let remembered = try literal("private static let key", in: tabs)
    let glue = try code(Self.glue)
    XCTAssertEqual(glue.components(separatedBy: "ProjectMoveAppDefault(").count - 1, 3)
    XCTAssertTrue(glue.contains(#"ProjectMoveAppDefault(key: "\#(recents)", form: .pathList, holdsProjects: true)"#))
    XCTAssertTrue(glue.contains(#"ProjectMoveAppDefault(key: "\#(last)", form: .path, holdsProjects: true)"#))
    XCTAssertTrue(glue.contains(#"ProjectMoveAppDefault(key: "\#(remembered)", form: .tabLists, holdsProjects: false)"#))
    let modelCode = try code(model)
    XCTAssertTrue(modelCode.contains("AppDefaults.store.set(recentProjects.map(\\.url.path), forKey: recentsKey)"))
    XCTAssertTrue(modelCode.contains("AppDefaults.store.set(selection, forKey: lastOpenKey)"))
    XCTAssertTrue(try code(tabs).contains("store.set(RememberedTabs.encode(lists), forKey: Self.key)"))
  }

  /// ⟲ (mutant: a written-out bundle id) The defaults domain is the running app's own bundle id, never a written-out
  /// one: the installed app writes its own settings, a re-id'd test copy its own.
  func testTheDefaultsDomainIsTheAppsOwn() throws {
    let glue = try code(Self.glue)
    XCTAssertTrue(glue.contains("defaultsDomain: Bundle.main.bundleIdentifier"))
    XCTAssertFalse(glue.contains("dev.commandos"))
    XCTAssertTrue(glue.contains("applicationSupport: CommandOSDataFolder.standardApplicationSupport"))
  }

  /// ⟲ (mutant: the dependency line left out) The App links ProjectMoveCore, by its own product.
  func testTheAppLinksProjectMoveCore() throws {
    let yml = try CorcPin.text("App/project.yml")
    XCTAssertTrue(yml.contains("  ProjectMoveCore:\n    path: ../Packages/ProjectMoveCore\n"))
    XCTAssertTrue(yml.contains("      - package: ProjectMoveCore\n        product: ProjectMoveCore\n"))
  }
}
