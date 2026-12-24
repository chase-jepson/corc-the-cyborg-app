import Foundation
import XCTest

/// Step 6 U2 #7: Corc's sample asks (Debug ▸ Show Corc's Sample Asks) are Debug-only. Their names are not in
/// `Scripts/debug-hook-names.txt` yet (RN2 owns that list; corc adds them at merge), so this pins them on its own: the
/// simulation file is Debug-only whole, and outside `#if DEBUG` no App source names them. Comments removed first.
final class CorcAskSimulationDebugSourceTests: XCTestCase {
  private static let simulation = "App/Sources/Corc/Bubble/CorcAskSimulation.swift"
  /// What only Debug code may name.
  static let debugNames = ["CorcAskSimulation", "showsSampleAsks", "Sample Asks"]

  private static func code(_ path: String) throws -> String {
    ToolbarSourcePin.withoutComments(try String(contentsOf: CorcPin.root.appendingPathComponent(path), encoding: .utf8))
  }

  /// ⟲ The simulation file is one `#if DEBUG` block, from its first line to its last.
  func testTheSimulationFileIsDebugOnlyWhole() throws {
    let lines = try Self.code(Self.simulation).components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    XCTAssertEqual(lines.first, "#if DEBUG")
    XCTAssertEqual(lines.last, "#endif")
    XCTAssertEqual(lines.filter { $0.hasPrefix("#if") || $0.hasPrefix("#else") || $0.hasPrefix("#endif") }, ["#if DEBUG", "#endif"])
  }

  /// ⟲ Outside `#if DEBUG`, no App source names the samples; inside, the asks service and the Debug menu do.
  func testOnlyDebugCodeNamesTheSamples() throws {
    var named: Set<String> = []
    for path in try CorcPin.swiftFiles(under: "App/Sources") {
      let code = try Self.code(path)
      let release = DebugPtyTapSourceTests.releaseCode(code)
      for name in Self.debugNames where code.contains(name) {
        named.insert(path)
        XCTAssertFalse(release.contains(name), "\(path) names \(name) outside #if DEBUG")
      }
    }
    XCTAssertTrue(named.contains("App/Sources/Corc/Bubble/CorcAsksService.swift"))
    XCTAssertTrue(named.contains("App/Sources/Orchestration/Debug/DebugSimulation.swift"))
  }

  /// A planted name outside the DEBUG block is found.
  func testAPlantedNameOutsideDebugIsFound() {
    let code = "#if DEBUG\nlet a = CorcAskSimulation.self\n#endif\nlet b = showsSampleAsks\n"
    XCTAssertTrue(DebugPtyTapSourceTests.releaseCode(code).contains("showsSampleAsks"))
    XCTAssertFalse(DebugPtyTapSourceTests.releaseCode(code).contains("CorcAskSimulation"))
  }
}
