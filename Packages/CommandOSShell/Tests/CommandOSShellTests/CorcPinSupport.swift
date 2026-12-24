import Foundation
import XCTest

/// Shared helpers for the Corc source pins (step 6 I0 and I0b). The App has no test target, so the pins read
/// SOURCE TEXT. This file is fixed by I0b: no U-lane edits it. Each U-lane has its own pin file
/// (`CorcPanelStubPinTests` U1, `CorcAsksStubPinTests` U2, `CorcAnswersStubPinTests` U3, `CorcSoundsStubPinTests` U4),
/// and a pin file names only its own lane's files.
enum CorcPin {
  static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  static let marker = "// I0 STUB"

  static func text(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  /// Source with comments removed (line and block). `//` inside a string literal is NOT a comment.
  static func code(_ path: String) throws -> String {
    StubScan.strip(try text(path), blankStrings: false)
  }

  static func swiftFiles(under path: String) throws -> [String] {
    let base = root.appendingPathComponent(path)
    let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: base.path))
    return walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.sorted()
      .map { "\(path)/\($0)" }
  }

  /// ⟲ A file that still holds the marker passes the allow-list (`StubScan.violations`). Returns whether it is a stub.
  @discardableResult
  static func assertStubDoesNothing(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
    let source = try text(path)
    guard source.contains(marker) else { return false }
    for violation in StubScan.violations(in: source) {
      XCTFail("\(path) is still an I0 stub but \(violation.message)", file: file, line: line)
    }
    return true
  }

  /// ⟲ A still-marked stub's inits, `attach(bubble:)` and stored-property defaults only assign parameters, literals,
  /// nil, empty collections or the one allowed constructor each.
  static func assertStubInitOnlyAssigns(_ path: String, file: StaticString = #filePath, line: UInt = #line) throws {
    let source = try text(path)
    guard source.contains(marker) else { return }
    for violation in StubScan.violations(in: source) where violation.kind == .initialization {
      XCTFail("\(path): \(violation.message)", file: file, line: line)
    }
  }

  /// The lines of the first `init` of a type at two-space indent (`  init(` ... `  }`), without the braces.
  static func initBody(of path: String) throws -> [String]? {
    let lines = try code(path).components(separatedBy: "\n")
    guard let start = lines.firstIndex(where: { $0.hasPrefix("  init(") }) else { return nil }
    guard let open = lines[start...].firstIndex(where: { $0.hasSuffix("{") }) else { return nil }
    guard let close = lines[(open + 1)...].firstIndex(of: "  }") else { return nil }
    return Array(lines[(open + 1)..<close])
  }

  static func assertFileExists(_ path: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path), "\(path) is missing",
      file: file, line: line)
  }

  static func assertConforms(
    _ path: String, to seams: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let normalized = try code(path).split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ")
    XCTAssertTrue(
      normalized.contains(": \(seams) {"), "\(path) does not conform to \(seams)", file: file, line: line)
  }
}
