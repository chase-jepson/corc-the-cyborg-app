import Foundation
import XCTest

/// The cockpit's type scale (`App/Sources/CockpitStyle.swift`) has no `.caption2`: fine print is
/// `CockpitStyle.finePrint` (`.caption`), the smallest size the app draws (polish wave 2, Q11 rule 2).
/// The app has no test target, so the rule is pinned in its source, like `NavigationLayerSourceTests`.
final class TypeScaleSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // ThemeCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // ThemeCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  /// Fewer app files than this means the scan is looking in the wrong place.
  private static let minimumSourceFiles = 50

  private func appSourceFiles() throws -> [URL] {
    try FileManager.default.subpathsOfDirectory(atPath: Self.appSources.path)
      .filter { $0.hasSuffix(".swift") }
      .map { Self.appSources.appendingPathComponent($0) }
  }

  func testTheScanFindsTheAppSources() throws {
    XCTAssertGreaterThanOrEqual(try appSourceFiles().count, Self.minimumSourceFiles, "App/Sources moved; re-pin")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: Self.appSources.appendingPathComponent("CockpitStyle.swift").path),
      "CockpitStyle.swift moved; re-pin")
  }

  func testNoAppViewUsesCaption2() throws {
    for file in try appSourceFiles() {
      let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
      for (index, text) in lines.enumerated() {
        let code = text.trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("//") { continue }
        if code.contains(".caption2") {
          XCTFail("\(file.lastPathComponent):\(index + 1) uses .caption2; use CockpitStyle.finePrint: \(code)")
        }
      }
    }
  }
}
