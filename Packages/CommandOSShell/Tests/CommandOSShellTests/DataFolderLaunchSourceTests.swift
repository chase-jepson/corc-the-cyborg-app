import Foundation
import XCTest

/// Step 6 RN2: the App has no test target, so these pin its launch-path SOURCE TEXT: the data folder resolves
/// first in `AppModel.init`, the theme switch right after it, both through `DataFolderLaunch` (tested and
/// rehearsed in this package); the Debug flags exist in Debug only; and the defaults suite never falls back to
/// the standard domain. Comments are removed first, so a comment can neither trip a pin nor satisfy one.
final class DataFolderLaunchSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App")

  private static let launchFile = "Sources/AppModel+DataFolder.swift"

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8))
  }

  /// Every App Swift file, with its code.
  private static func appSources() throws -> [(path: String, code: String)] {
    let base = app.appendingPathComponent("Sources")
    let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: base.path))
    return try walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.sorted().map {
      ("Sources/\($0)", try code("Sources/\($0)"))
    }
  }

  /// The body of the first `marker` in `code`, from its `{` to the matching `}`.
  private static func body(after marker: String, in code: String) throws -> String {
    let start = try XCTUnwrap(code.range(of: marker), "no \(marker)")
    let open = try XCTUnwrap(code.range(of: "{", range: start.lowerBound..<code.endIndex))
    var depth = 0
    var index = open.lowerBound
    while index < code.endIndex {
      if code[index] == "{" { depth += 1 }
      if code[index] == "}" {
        depth -= 1
        if depth == 0 { return String(code[open.upperBound..<index]) }
      }
      index = code.index(after: index)
    }
    throw XCTSkip("unbalanced braces after \(marker)")
  }

  private static func statements(_ body: String) -> [String] {
    body.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  /// The App files whose code holds `token`.
  private static func files(naming token: String) throws -> [String] {
    try appSources().filter { $0.code.contains(token) }.map(\.path)
  }

  // MARK: The order (RN2 #2, #3)

  /// ⟲ The data folder resolves first in `AppModel.init`, before the automation hub, Playbooks, the usage
  /// probes or any relaunch can read it, and the theme switch runs right after it, before the theme is read.
  func testTheDataFolderResolvesFirstAndTheThemeSwitchesNext() throws {
    let model = try Self.code("Sources/AppModel.swift")
    let body = try Self.body(after: "init(launchEnvironment: ProcessLaunchEnvironment? = nil", in: model)
    let lines = Self.statements(body)
    XCTAssertEqual(lines.first, "let dataFolder = Self.resolveDataFolder()")
    XCTAssertEqual(lines.dropFirst().first, "Self.switchThemeOnce(after: dataFolder)")
    let theme = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("theme = ThemeController(") }, "no theme")
    XCTAssertGreaterThan(theme, 1)
    // Nothing reads the folder or starts a service before init's body: the stored properties build none.
    let beforeInit = String(model[..<(try XCTUnwrap(model.range(of: "  init(launchEnvironment:")).lowerBound)])
    for early in ["CommandOSDataFolder", "UsageStore(", "AgentAutomationHub(", "PlaybookService(", "AgentLauncher("] {
      XCTAssertFalse(beforeInit.contains(early), "a stored property of AppModel builds \(early)")
    }
  }

  /// The only stored-property initializers of `AppModel` that are not literals (review-rn2 L1). Each runs
  /// before `init`'s first statement, so before the data folder resolves: none may read the folder or start a
  /// service. Add one only after checking that it does neither.
  private static let allowedInitializers: Set<String> = [
    "MissingFolderCheckQueue()", "SettingsStore.shared", "GitPanelFocus()", "MainWindowSheets()", "MenuBarPaneList()",
  ]

  /// Whether `expression` is a literal: a plain string, a number, true, false, nil or an empty collection.
  private static func isLiteral(_ expression: String) -> Bool {
    if ["true", "false", "nil", "[]", "[:]"].contains(expression) { return true }
    return expression.range(of: #"^("[^"\\]*"|-?[0-9][0-9_]*(\.[0-9]+)?)$"#, options: .regularExpression) != nil
  }

  /// The initializer of each stored instance property in `classBody` (a `static` one is lazy, so it never runs
  /// before `init`), whole: from its `=` to the end of its statement, across lines while a bracket is open.
  private static func storedInitializers(in classBody: String) -> [String] {
    let declaration = #"^((private|fileprivate|internal|public|package)(\(set\))?\s+|final\s+|lazy\s+|weak\s+|unowned\s+|nonisolated(\(unsafe\))?\s+)*(let|var)\s"#
    func braces(_ text: Substring) -> Int { text.reduce(0) { $0 + ($1 == "{" ? 1 : $1 == "}" ? -1 : 0) } }
    func open(_ text: String) -> Int { text.reduce(0) { $0 + ("([{".contains($1) ? 1 : ")]}".contains($1) ? -1 : 0) } }
    func isChained(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix(".") }
    var lines = classBody.split(separator: "\n", omittingEmptySubsequences: false)[...]
    var depth = 0
    var initializers: [String] = []
    while let line = lines.popFirst() {
      let atTop = depth == 0
      depth += braces(line)
      let text = String(withoutAttributes(line.trimmingCharacters(in: .whitespaces)))
      guard atTop, text.range(of: declaration, options: .regularExpression) != nil,
        let equals = text.firstIndex(of: "="), text.firstIndex(of: "{").map({ equals < $0 }) ?? true
      else { continue }
      var expression = String(text[text.index(after: equals)...])
      // Across lines while a bracket is open, and through a call chained on the next line (review-rn2b INFO-1).
      while let next = lines.first,
        open(expression) > 0 || expression.trimmingCharacters(in: .whitespaces).isEmpty || isChained(next)
      {
        lines.removeFirst()
        depth += braces(next)
        expression += "\n" + next
      }
      initializers.append(expression.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return initializers
  }

  /// `text` without its leading attributes: `@Name`, or `@Name(…)` with nested parentheses too (review-rn2b INFO-1).
  private static func withoutAttributes(_ text: String) -> Substring {
    var rest = Substring(text)
    while rest.hasPrefix("@") {
      rest = rest.dropFirst().drop { $0.isLetter || $0.isNumber || $0 == "_" }
      if rest.first == "(" {
        var depth = 0
        var index = rest.startIndex
        repeat {
          if rest[index] == "(" { depth += 1 } else if rest[index] == ")" { depth -= 1 }
          index = rest.index(after: index)
        } while depth > 0 && index < rest.endIndex
        rest = rest[index...]
      }
      rest = rest.drop { $0.isWhitespace }
    }
    return rest
  }

  /// ⟲ (review-rn2 L1) Every stored property of `AppModel`, wherever it is declared, starts as a literal or as one
  /// of `allowedInitializers`: no other call runs before `init` resolves the data folder.
  func testAppModelsStoredPropertiesRunNothingBeforeTheDataFolderResolves() throws {
    let model = try Self.code("Sources/AppModel.swift")
    let initializers = Self.storedInitializers(in: try Self.body(after: "final class AppModel {", in: model))
    XCTAssertTrue(initializers.contains("SettingsStore.shared"), "the stored properties were not read: \(initializers)")
    XCTAssertGreaterThanOrEqual(initializers.count, 8, "the stored properties were not read: \(initializers)")
    let offenders = initializers.filter { !Self.isLiteral($0) && !Self.allowedInitializers.contains($0) }
    XCTAssertEqual(offenders, [], "a stored property of AppModel runs code before the data folder resolves")
    XCTAssertLessThanOrEqual(Self.allowedInitializers.count, 15)
  }

  /// ⟲ One launch path: the App resolves, installs and switches only through `DataFolderLaunch`, once each,
  /// in the launch file; `CommandOSDataFolder.install` has no other caller (review-r1 L5: the outcome's
  /// folder, in every row).
  func testTheAppHasOneLaunchPath() throws {
    XCTAssertEqual(try Self.files(naming: "DataFolderLaunch.resolve("), [Self.launchFile])
    XCTAssertEqual(try Self.files(naming: "DataFolderLaunch.switchThemeOnce("), [Self.launchFile])
    XCTAssertEqual(try Self.files(naming: "CommandOSDataFolder.install("), [Self.launchFile])
    XCTAssertEqual(try Self.files(naming: "ThemeSwitchOnce."), [Self.launchFile])
    XCTAssertEqual(try Self.files(naming: "DataFolderMigration("), [])
    let launch = try Self.code(Self.launchFile)
    XCTAssertEqual(launch.components(separatedBy: "CommandOSDataFolder.install(").count - 1, 1)
    let resolve = try Self.body(after: "static func resolveDataFolder()", in: launch)
    XCTAssertTrue(resolve.contains("install: { CommandOSDataFolder.install($0) })"))
    XCTAssertTrue(resolve.contains("otherAppRunning: plan.kind == .migrating && otherAppRunning()"))
    XCTAssertTrue(resolve.contains("DataFolderNotice(outcome: outcome, applicationSupport: plan.applicationSupport)"))
    let theme = try Self.body(after: "static func switchThemeOnce(after step: DataFolderLaunchStep)", in: launch)
    XCTAssertTrue(theme.contains("DataFolderLaunch.switchThemeOnce(step.plan, outcome: step.outcome) {"))
    XCTAssertTrue(theme.contains("ThemeSwitchOnce.decide(themeSwitched: themeSwitched, storedTheme: stored)"))
  }

  /// ⟲ (review-r1 L2) The running-app signal reads every running app, and counts both bundle ids through
  /// `DataFolderOtherApp`.
  func testTheRunningAppSignalReadsEveryApp() throws {
    let body = try Self.body(after: "private static func otherAppRunning()", in: try Self.code(Self.launchFile))
    XCTAssertTrue(body.contains("NSWorkspace.shared.runningApplications.map"))
    XCTAssertTrue(
      body.contains(
        "return DataFolderOtherApp.isRunning(in: apps, thisProcess: ProcessInfo.processInfo.processIdentifier)"))
  }

  // MARK: Debug only (RN2 #4, #7)

  /// ⟲ The rehearsal flags and the Debug plan are read in Debug only; a Release build refuses every Debug flag
  /// before it plans, and plans the move on this Mac's folder. The Debug plan switches the theme only when the
  /// run's defaults are a suite of its own, so a Debug run without `--corc-defaults-suite` never writes a theme.
  func testOnlyADebugBuildReadsTheRehearsalFlags() throws {
    let body = try Self.body(
      after: "private static func dataFolderPlan(_ arguments: [String])", in: try Self.code(Self.launchFile))
    let lines = Self.statements(body)
    let debug = try XCTUnwrap(lines.firstIndex(of: "#if DEBUG"))
    let otherwise = try XCTUnwrap(lines.firstIndex(of: "#else"))
    let end = try XCTUnwrap(lines.firstIndex(of: "#endif"))
    let debugPart = lines[debug..<otherwise].joined(separator: "\n")
    XCTAssertTrue(debugPart.contains("DataFolderLaunchPlan.debug("))
    XCTAssertTrue(debugPart.contains("DataFolderRehearsalFlags.migrationRoot(in: arguments)"))
    XCTAssertTrue(debugPart.contains("hasOwnDefaults: AppDefaults.store !== UserDefaults.standard)"))
    XCTAssertTrue(debugPart.contains("case .failure(let problem): stopLaunch(problem.description)"))
    XCTAssertEqual(
      Array(lines[(otherwise + 1)..<end]),
      [
        "if let refusal = DataFolderLaunchPlan.releaseRefusal(in: arguments) { stopLaunch(refusal) }",
        "return DataFolderLaunchPlan.release(thisMac: thisMac, isSnapshot: SnapshotMode.isActive)",
      ])
    for (path, code) in try Self.appSources() {
      let release = DebugPtyTapSourceTests.releaseCode(code)
      XCTAssertFalse(release.contains("DataFolderRehearsalFlags"), "\(path) names the rehearsal flags outside #if DEBUG")
      XCTAssertFalse(release.contains("DataFolderLaunchPlan.debug("), "\(path) plans a Debug launch outside #if DEBUG")
    }
  }

  /// ⟲ The defaults suite: the snapshot run's, else the Debug flag's (Debug only); a suite that can't open
  /// stops the launch, never the standard domain.
  func testTheDefaultsSuiteNeverFallsBackToTheStandardDomain() throws {
    let defaults = try Self.code("Sources/AppDefaults.swift")
    XCTAssertTrue(defaults.contains("static let ownSuitePath: String? = snapshotSuitePath ?? debugSuitePath"))
    let release = DebugPtyTapSourceTests.releaseCode(defaults)
    XCTAssertTrue(release.contains("private static let debugSuitePath: String? = nil"))
    XCTAssertFalse(release.contains("DataFolderRehearsalFlags"))
    XCTAssertTrue(defaults.contains("DataFolderRehearsalFlags.defaultsSuite(in: ProcessInfo.processInfo.arguments)"))
    // (review-rn2 L3) This Mac's own domain, by its path, stops the launch before the suite opens.
    XCTAssertTrue(
      defaults.contains(
        """
        case .success(let path):
                if let path, let problem = DataFolderRehearsalFlags.refusal(
                  ofDefaultsSuite: path, preferences: DataFolderRehearsalFlags.thisMacPreferences)
                {
                  AppModel.stopLaunch(problem.description)
                }
                return path
        """))
    XCTAssertTrue(defaults.contains("guard let ownSuitePath else { return .standard }"))
    XCTAssertTrue(defaults.contains("guard let suite = UserDefaults(suiteName: ownSuitePath) else {\n      fatalError("))
    XCTAssertEqual(defaults.components(separatedBy: ".standard").count - 1, 1, "one way to the standard domain")
  }
}

/// Step 6 RN2 #1: the bundle's names in `App/project.yml`. The app, its menu, its Dock label and its executable
/// are "Corc the Cyborg"; the Swift module keeps its name. YAML comment lines are removed first.
final class BundleNameSourceTests: XCTestCase {
  private static func yaml() throws -> String {
    let file = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("App/project.yml")
    return try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
      .joined(separator: "\n")
  }

  /// ⟲ The bundle name and display name, 15 characters (`CFBundleName`'s limit), and the copyright.
  func testTheBundleIsNamedCorcTheCyborg() throws {
    let yaml = try Self.yaml()
    XCTAssertTrue(yaml.contains("\n        CFBundleName: Corc the Cyborg\n"))
    XCTAssertTrue(yaml.contains("\n        CFBundleDisplayName: Corc the Cyborg\n"))
    XCTAssertEqual("Corc the Cyborg".count, 15)
    XCTAssertTrue(yaml.contains("\n        NSHumanReadableCopyright: \"Corc the Cyborg — personal dev cockpit\"\n"))
    XCTAssertEqual(yaml.components(separatedBy: "CFBundleName:").count - 1, 1)
  }

  /// ⟲ The product (the .app and the executable) is "Corc the Cyborg", and the Swift module stays `CommandOS`:
  /// without the pin a new product name renames the module.
  func testTheProductIsRenamedAndTheModuleIsNot() throws {
    let yaml = try Self.yaml()
    XCTAssertTrue(
      yaml.contains("\n      base:\n        PRODUCT_NAME: Corc the Cyborg\n        PRODUCT_MODULE_NAME: CommandOS\n"))
    XCTAssertEqual(yaml.components(separatedBy: "PRODUCT_NAME:").count - 1, 1, "one product name")
    XCTAssertEqual(yaml.components(separatedBy: "PRODUCT_MODULE_NAME:").count - 1, 1, "one module name")
    XCTAssertFalse(yaml.contains("EXECUTABLE_NAME"), "the executable takes the product name (plan §8 LOW-4)")
  }
}
