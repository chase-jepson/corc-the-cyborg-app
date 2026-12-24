import CommandOSShell
import Foundation
import XCTest

/// The Debug-only isolated data folder (plan §3.7, A14): `--commandos-data-folder <path>` moves the
/// whole data root, so a lane's Debug run never writes the installed app's agents, messages or saved
/// sessions. HOME stays real (Claude signs in with it). A flag that can't be used stops the launch:
/// falling back to the real folder is exactly what the flag exists to prevent.
final class CommandOSDataFolderOverrideTests: XCTestCase {
  private let flag = CommandOSDataFolder.overrideArgument

  func testNoFlagMeansNoOverride() {
    XCTAssertEqual(
      CommandOSDataFolder.override(in: ["/Applications/Corc the Cyborg.app/Contents/MacOS/Corc the Cyborg"]), .success(nil))
    XCTAssertEqual(CommandOSDataFolder.override(in: []), .success(nil))
  }

  func testAnAbsolutePathIsTheOverride() {
    let result = CommandOSDataFolder.override(in: ["app", flag, "/private/tmp/i1a data/CommandOS"])
    XCTAssertEqual(result, .success(URL(fileURLWithPath: "/private/tmp/i1a data/CommandOS", isDirectory: true)))
  }

  /// ⟲ The raw string is checked: `URL(fileURLWithPath:)` makes `run/data` absolute against the
  /// current folder without a word, which would put the data folder wherever the app was started.
  func testARelativePathIsRefusedAsTyped() {
    for raw in ["run/data", "./data", "~/data", "data"] {
      XCTAssertEqual(CommandOSDataFolder.override(in: ["app", flag, raw]), .failure(.notAbsolute(raw)), raw)
    }
  }

  func testDotStepsAndTheRootAreRefused() {
    for raw in ["/private/tmp/../var/x", "/private/tmp/./x", "/"] {
      XCTAssertEqual(CommandOSDataFolder.override(in: ["app", flag, raw]), .failure(.unsafePath(raw)), raw)
    }
  }

  func testAMissingValueIsRefused() {
    XCTAssertEqual(CommandOSDataFolder.override(in: ["app", flag]), .failure(.missingPath))
    XCTAssertEqual(CommandOSDataFolder.override(in: ["app", flag, ""]), .failure(.missingPath))
    XCTAssertEqual(CommandOSDataFolder.override(in: ["app", flag, "--other"]), .failure(.missingPath))
  }

  /// A spelling the parser does not take (`--commandos-data-folder=/x`) is refused, never ignored: an
  /// ignored flag would run against the real data folder.
  func testAnotherSpellingOrASecondFlagIsRefused() {
    XCTAssertEqual(
      CommandOSDataFolder.override(in: ["app", "\(flag)=/private/tmp/x"]), .failure(.malformed("\(flag)=/private/tmp/x")))
    XCTAssertEqual(
      CommandOSDataFolder.override(in: ["app", flag, "/private/tmp/a", flag, "/private/tmp/b"]), .failure(.repeated))
  }

  /// ⟲ (review-i1a NIT) A path that names a file — directly or through a link — is refused; a folder, or
  /// a path not made yet, is the override.
  func testAPathThatNamesAFileIsRefused() throws {
    let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("i1a-fix-data-folder-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("CommandOS")
    try Data("x".utf8).write(to: file)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    for path in [file.path, link.path] {
      XCTAssertEqual(CommandOSDataFolder.override(in: ["app", flag, path]), .failure(.notAFolder(path)), path)
    }
    for path in [root.path, root.appendingPathComponent("not yet").path] {
      XCTAssertEqual(
        CommandOSDataFolder.override(in: ["app", flag, path]), .success(URL(fileURLWithPath: path, isDirectory: true)))
    }
  }

  func testEveryRefusalSaysWhatToPass() {
    let problems: [CommandOSDataFolder.OverrideProblem] = [
      .missingPath, .notAbsolute("x"), .unsafePath("/a/../b"), .malformed("--commandos-data-folder=x"), .repeated,
      .notAFolder("/a/file"),
    ]
    for problem in problems {
      XCTAssertTrue(problem.description.contains(flag), problem.description)
    }
  }
}
