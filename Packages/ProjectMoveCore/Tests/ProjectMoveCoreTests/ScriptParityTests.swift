import CommandOSShell
import Foundation
import PlaybookRunner
import ProjectMoveCore
import XCTest

/// Q7: `Scripts/rename-code-folder.sh` names Claude's project folders with its own `claude_name`, a copy of
/// the owner's `AuditMemoryStores.claudeProjectKey` (PlaybookRunner). The two must agree on every path the
/// script meets, in the locale it runs in: spaces, dots, letters past ASCII, and the real repo's shapes.
final class ScriptParityTests: XCTestCase {
  private static let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Scripts/rename-code-folder.sh")

  /// The value of the script's line `<name>="<value>"`.
  private func scriptValue(_ name: String) throws -> String {
    let text = try String(contentsOf: Self.script, encoding: .utf8)
    let line = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix(name + "=\"") }, "the script has no \(name)")
    return String(line.dropFirst(name.count + 2).dropLast())
  }

  /// ⟲ (mutant: the script's nothing-to-change line spelled otherwise) MV2's flag, first line, nothing-to-change
  /// line and record format are the script's, and the script's words for a refusal of changed data are the core's.
  func testTheScriptReadsMV2sOwnWords() throws {
    XCTAssertEqual(try scriptValue("APP_MODE_FLAG"), ProjectMoveHeadless.flag)
    XCTAssertEqual(try scriptValue("APP_FIRST_LINE"), ProjectMoveHeadless.firstLine)
    XCTAssertEqual(try scriptValue("APP_NOTHING_LINE"), ProjectMoveHeadless.nothingToChangeLine)
    XCTAssertEqual(try scriptValue("APP_RECORD_FORMAT"), ProjectMoveRecord.formatName)
    XCTAssertTrue(ProjectMoveError.planChanged.description.contains(try scriptValue("APP_DATA_CHANGED")))
  }

  /// The script's one-line `claude_name() { … }`.
  private func claudeNameFunction() throws -> String {
    let text = try String(contentsOf: Self.script, encoding: .utf8)
    let line = text.split(separator: "\n").first { $0.hasPrefix("claude_name() {") }
    return String(try XCTUnwrap(line, "rename-code-folder.sh has no one-line claude_name()"))
  }

  private func scriptName(_ path: String, locale: String) async throws -> String {
    let function = try claudeNameFunction()
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/bin/bash"), arguments: ["-c", function + "\nclaude_name \"$1\"", "_", path],
      environment: ["PATH": "/usr/bin:/bin", "LC_ALL": locale], workingDirectory: URL(fileURLWithPath: "/", isDirectory: true),
      standardInput: Data(), inputEnd: .afterInput, timeout: 20, killGrace: 1, stdoutLimit: 1 << 16, stderrLimit: 1 << 12)
    let result = await BoundedProcess().run(spec)
    XCTAssertEqual(result.exitStatus, 0, String(decoding: result.stderr, as: UTF8.self))
    return String(decoding: result.stdout, as: UTF8.self)
  }

  /// ⟲ (mutant: the script's old byte-wise `sed`, under the C locale) every sample agrees, in both locales.
  func testTheScriptsClaudeFolderNameIsTheOwners() async throws {
    let home = "/" + "Users" + "/someone"
    let samples = [
      home + "/Projects/command-os", home + "/projects/command-os", home + "/Projects/command-os.worktrees/fix-1",
      home + "/Projects/command-os-lanes/mv1-wt", home + "/Projects/corc-the-cyborg", "/private/tmp/a b/c.d_e",
      "/private/tmp/caf\u{E9}/na\u{EF}ve", "/private/tmp/e\u{301}", "/private/tmp/\u{65E5}\u{672C}/x\u{1F600}y",
    ]
    for locale in ["C", "en_US.UTF-8"] {
      for path in samples {
        let name = try await scriptName(path, locale: locale)
        XCTAssertEqual(name, AuditMemoryStores.claudeProjectKey(path), "\(locale): \(path)")
      }
    }
  }
}
