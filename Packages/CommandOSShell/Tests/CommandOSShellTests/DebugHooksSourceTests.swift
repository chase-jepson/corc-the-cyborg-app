import Foundation
import XCTest

/// The Debug-only test hooks V1 drives in headed QA (core-three §10): Debug ▸ Simulate … (a usage limit,
/// with a reset or a stale or off auto-continue, and a full context) and `--commandos-rotation-percent`.
/// Their logic is OrchestrationCore's `SignalSimulation` and `RotationThresholdOverride`, tested there;
/// these pin that every line of them is Debug only — so a Release build has none — that a simulation only
/// appends spool lines, and that the override never reaches Settings. Comments are removed first.
final class DebugHooksSourceTests: XCTestCase {
  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let simulation = "App/Sources/Orchestration/Debug/DebugSimulation.swift"
  private static let packageDebug = "Packages/OrchestrationCore/Sources/OrchestrationCore/Debug"
  private static let rotation = "App/Sources/Orchestration/Rotation/RotationService.swift"
  /// The list of what only Debug code may name, which `check-debug-hooks.sh` also reads: `install.sh` fails
  /// when its Release build names one.
  private static let hookNames = "Scripts/debug-hook-names.txt"

  /// What only Debug code may name: `hookNames`' lines, less blank and `#` ones.
  private static func debugNames() throws -> [String] {
    try String(contentsOf: root.appendingPathComponent(hookNames), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("#") }
  }

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8))
  }

  private static func lines(_ code: String) -> [String] {
    code.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  /// Every Swift file under `folder` (from the repository root), with its code.
  private static func sources(in folder: String) throws -> [(path: String, code: String)] {
    let url = root.appendingPathComponent(folder)
    let files = try XCTUnwrap(FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil))
    return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { file in
      let path = String(file.path.dropFirst(root.path.count + 1))
      return (path, try code(path))
    }
  }

  /// `code` as a Release build compiles it: DEBUG blocks out, an `#else` part kept (the scanner is shared
  /// with `DebugPtyTapSourceTests`).
  private static func releaseCode(_ code: String) -> String {
    DebugPtyTapSourceTests.releaseCode(code)
  }

  /// ⟲ A hook name in the `#else` part of a DEBUG block is Release code, and is found.
  func testAHookNameInAnElsePartIsReleaseCode() {
    let code = "#if DEBUG\nlet a = 1\n#else\nlet b = DebugSimulationCommands()\n#endif\nlet c = 3\n"
    let release = Self.releaseCode(code)
    XCTAssertTrue(release.contains("DebugSimulationCommands"))
    XCTAssertFalse(release.contains("let a = 1"))
  }

  /// ⟲ The simulation's App file and OrchestrationCore's Debug folder are Debug only from their first line
  /// to their last, with no other condition inside.
  func testTheDebugFilesAreDebugOnlyWhole() throws {
    let packageFiles = try Self.sources(in: Self.packageDebug)
    XCTAssertEqual(packageFiles.count, 3, "SignalSimulation, RotationThresholdOverride and CodexTestHomeFlag")
    for (path, code) in [(Self.simulation, try Self.code(Self.simulation))] + packageFiles {
      let lines = Self.lines(code)
      XCTAssertEqual(lines.first, "#if DEBUG", path)
      XCTAssertEqual(lines.last, "#endif", path)
      XCTAssertEqual(lines.filter { $0.hasPrefix("#if") || $0.hasPrefix("#else") || $0.hasPrefix("#endif") }, ["#if DEBUG", "#endif"], path)
    }
  }

  /// ⟲ Outside `#if DEBUG` blocks, no App, OrchestrationCore, CorcAvatarCore or CommandOSShell source names a
  /// Debug hook: the menu's one use in the app, the rotation override's in RotationService, the Corc web host's
  /// WebContent probe and the data-folder rehearsal's flags (RN2) are inside one.
  func testOnlyDebugCodeNamesTheHooks() throws {
    let corc = try Self.sources(in: "Packages/CorcAvatarCore/Sources")
    XCTAssertTrue(corc.contains { $0.path.hasSuffix("/CorcWebHost.swift") }, "the Corc sources were not found")
    let shell = try Self.sources(in: "Packages/CommandOSShell/Sources")
    XCTAssertTrue(shell.contains { $0.path.hasSuffix("/DataFolderRehearsal.swift") }, "the shell sources were not found")
    let panes = try Self.sources(in: "Packages/SessionPaneCore/Sources")
    XCTAssertTrue(panes.contains { $0.path.hasSuffix("/SessionLauncher.swift") }, "the pane sources were not found")
    let sources = try Self.sources(in: "App/Sources") + Self.sources(in: "Packages/OrchestrationCore/Sources") + corc
      + shell + panes
    XCTAssertGreaterThan(sources.count, 100, "the sources were not found")
    let names = try Self.debugNames()
    for (path, code) in sources {
      let release = Self.releaseCode(code)
      for name in names {
        XCTAssertFalse(release.contains(name), "\(path) names \(name) outside #if DEBUG")
      }
    }
    let app = Self.lines(try Self.code("App/Sources/CommandOSApp.swift"))
    let use = try XCTUnwrap(app.firstIndex(of: "DebugSimulationCommands(model: model)"), "the Debug menu is not in the app")
    XCTAssertEqual(app[use - 1], "#if DEBUG")
    XCTAssertEqual(app[use + 1], "#endif")
    let rotation = try Self.code(Self.rotation)
    XCTAssertTrue(
      rotation.contains("#if DEBUG\n      if let thresholds = Self.debugThresholds { return thresholds.applied(to: trigger) }\n    #endif"))
  }

  /// ⟲ (review-pol1) The shared list names each type the Debug files declare (behind any attributes and
  /// modifiers, review-hard L4) and the override's launch argument — what a Debug binary holds and
  /// `check-debug-hooks.sh` looks for in the Release one — so neither check is emptied by a short list.
  func testTheHookListNamesEveryDebugTypeAndTheArgument() throws {
    let names = try Self.debugNames()
    let files = [(Self.simulation, try Self.code(Self.simulation))] + (try Self.sources(in: Self.packageDebug))
    let type = try NSRegularExpression(
      pattern: #"(?m)^(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:public|package|internal|fileprivate|private|open|final|indirect)\s+)*"#
        + #"(?:struct|enum|class|actor)\s+(\w+)"#)
    let declared = files.flatMap { _, code in
      type.matches(in: code, range: NSRange(code.startIndex..., in: code)).compactMap { match in
        Range(match.range(at: 1), in: code).map { String(code[$0]) }
      }
    }
    XCTAssertEqual(
      declared.count, 5,
      "the Debug menu, SignalSimulation, RotationThresholdOverride, CodexTestHomeFlag and CodexTestHomeProblem")
    for name in declared {
      XCTAssertTrue(names.contains(name), "\(Self.hookNames) misses \(name)")
    }
    for file in ["RotationThresholdOverride", "CodexTestHomeFlag"] {
      let code = try Self.code(Self.packageDebug + "/\(file).swift")
      let argument = try XCTUnwrap(code.range(of: #"(?<=argument = "--)[^"]+"#, options: .regularExpression), file)
      XCTAssertTrue(names.contains(String(code[argument])), "\(Self.hookNames) misses \(file)'s launch argument")
    }
  }

  /// ⟲ (RN2 #4, #7) The list names both rehearsal flags as `DataFolderRehearsalFlags` spells them, and the
  /// file that declares them is Debug only from its first line to its last.
  func testTheHookListNamesTheRehearsalFlags() throws {
    let names = try Self.debugNames()
    let path = "Packages/CommandOSShell/Sources/CommandOSShell/DataFolderRehearsal.swift"
    let code = try Self.code(path)
    for flag in ["migrationRoot", "defaultsSuite"] {
      let value = try XCTUnwrap(
        code.range(of: #"(?<=static let \#(flag) = "--)[^"]+"#, options: .regularExpression), "no \(flag)")
      XCTAssertTrue(names.contains(String(code[value])), "\(Self.hookNames) misses \(code[value])")
    }
    for type in ["DataFolderRehearsalFlags", "DataFolderLaunchProblem"] {
      XCTAssertTrue(names.contains(type), "\(Self.hookNames) misses \(type)")
    }
    let lines = Self.lines(code)
    XCTAssertEqual(lines.first, "#if DEBUG", path)
    XCTAssertEqual(lines.last, "#endif", path)
  }

  /// ⟲ (review-pol1 G2, G3) Each hook has one way in, Debug or not: only the Debug menu's file names the
  /// simulations, and only RotationService's launch-argument read names the rotation override. No other
  /// Debug code can run a simulation without the menu, or store the override in Settings.
  func testEachHookHasOneEntryInTheApp() throws {
    let app = try Self.sources(in: "App/Sources")
    XCTAssertGreaterThan(app.count, 100, "the App sources were not found")
    for name in [".simulate(", "SignalSimulation"] {
      XCTAssertEqual(app.filter { $0.code.contains(name) }.map(\.path), [Self.simulation], "only the Debug menu names \(name)")
    }
    let override = app.flatMap { file in
      Self.lines(file.code).filter { $0.contains("RotationThresholdOverride") }.map { "\(file.path): \($0)" }
    }
    XCTAssertEqual(
      override,
      [
        "\(Self.rotation): private static let debugThresholds = "
          + "RotationThresholdOverride.parse(ProcessInfo.processInfo.arguments)"
      ])
  }

  /// ⟲ A simulation only appends its lines to the agent's signal file, as the helpers do: it never writes to
  /// the pane. The lines are built only by the helpers' own projections.
  func testASimulationOnlyAppendsSpoolLines() throws {
    let app = try Self.code(Self.simulation)
    XCTAssertTrue(app.contains("let outcome = SpoolAppender.append(line, to: layout.signalsFile(agent.agentID).path)"))
    XCTAssertTrue(app.contains("switch simulation.input(for: target, at: now) {"))
    // A Codex pane's limit goes into the monitor's fold of its rollout: nothing is written to Codex's file.
    XCTAssertTrue(app.contains("signals.monitor(of: pane)?.simulateRollout(records)"))
    let lines = try Self.code(Self.packageDebug + "/SignalSimulation.swift")
    XCTAssertTrue(lines.contains("return ClaudeHookProjection.line("))
    XCTAssertTrue(lines.contains("return StatusLineProjection.line(stdin: data, agent: pane.agent, generation: pane.generation, at: now)"))
    for code in [app, lines] {
      for writer in ["injector", "inject(", "PaneInjector", ".send(", "write("] {
        XCTAssertFalse(code.contains(writer), "a simulation names \(writer)")
      }
    }
  }

  /// ⟲ The rotation override is read from the launch arguments once and applied to the trigger only:
  /// it never reaches Settings or the defaults.
  func testTheRotationOverrideNeverReachesSettings() throws {
    let rotation = try Self.code(Self.rotation)
    let lines = Self.lines(rotation)
    let read = try XCTUnwrap(
      lines.firstIndex(
        of: "private static let debugThresholds = RotationThresholdOverride.parse(ProcessInfo.processInfo.arguments)"))
    XCTAssertEqual(lines[read - 1], "#if DEBUG")
    XCTAssertEqual(lines[read + 1], "#endif")
    XCTAssertEqual(rotation.components(separatedBy: "debugThresholds").count - 1, 2, "one definition, one use")
    let override = try Self.code(Self.packageDebug + "/RotationThresholdOverride.swift")
    for store in ["UserDefaults", "Settings", "defaults"] {
      XCTAssertFalse(override.contains(store), "the override names \(store)")
    }
  }
}
