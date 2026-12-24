import CommandOSShell
import Foundation
import PlaybookCore
import XCTest

@testable import PlaybookRunner

/// R29 (Chase, 2026-10-03): Codex's locked tool list. The pinned catalog is Codex 0.157.1's own
/// (`codex debug models --bundled`) with `tool_mode` and `multi_agent_version` null on every model and
/// nothing else changed (`docs/evidence/codex-tool-lock/codex-cli-0.157.1.json`).
final class CodexToolListTests: XCTestCase {
  private static let record = "docs/evidence/codex-tool-lock/codex-cli-0.157.1.json"

  private func record() throws -> [String: Any] {
    let url = PB0Evidence.repositoryRoot.appendingPathComponent(Self.record)
    return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }

  private func recorded(_ part: String, _ key: String) throws -> Any {
    let section = try XCTUnwrap(try record()[part] as? [String: Any], part)
    return try XCTUnwrap(section[key], "\(part).\(key)")
  }

  /// The file a run passes Codex: 0.157.1's list, found in the resource bundle as the app finds it.
  private func shipped() throws -> (url: URL, data: Data) {
    let list = try XCTUnwrap(CodexToolList.pinned.first)
    let url = try list.catalogFile(
      for: PlaybookTunables.auditDefaultModel(for: .codex), searching: CodexToolList.defaultSearchFolders)
    return (url, try Data(contentsOf: url))
  }

  private func models(_ data: Data) throws -> [[String: Any]] {
    try XCTUnwrap(CodexToolList.models(in: data))
  }

  /// One list, for 0.157.1 exactly, named for its version; the shipped file is the repository's,
  /// byte for byte, with the SHA-256 the evidence records.
  func testOneListIsPinnedForTheExactVersion() throws {
    XCTAssertEqual(CodexToolList.pinned.map(\.version), [AuditCLIVersion(major: 0, minor: 157, patch: 1)])
    XCTAssertEqual(CodexToolList.pinned.map(\.fileName), ["codex-cli-0.157.1.json"])
    let (url, data) = try shipped()
    XCTAssertEqual(url.lastPathComponent, "codex-cli-0.157.1.json")
    XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, CodexToolList.folderName)
    let repository = PB0Evidence.repositoryRoot.appendingPathComponent(try XCTUnwrap(try recorded("pinned", "file") as? String))
    XCTAssertEqual(data, try Data(contentsOf: repository), "the bundle holds the repository's file")
    XCTAssertEqual(CodexToolList.sha256(of: data), CodexToolList.pinned.first?.sha256)
    XCTAssertEqual(CodexToolList.sha256(of: data), try recorded("pinned", "sha256") as? String)
    XCTAssertEqual(data.count, try recorded("pinned", "bytes") as? Int)
  }

  /// ⟲ Every model in the list has `tool_mode` and `multi_agent_version` present and null — the audit
  /// default (`gpt-6-sol`) among them — and the list holds the same 11 models as the source, in order.
  func testEveryModelInTheListIsLocked() throws {
    let models = try models(try shipped().data)
    let before = try XCTUnwrap(try record()["models_before"] as? [[String: Any]])

    XCTAssertEqual(models.map { $0["slug"] as? String }, before.map { $0["slug"] as? String })
    XCTAssertEqual(models.count, 11)
    XCTAssertTrue(models.contains { $0["slug"] as? String == PlaybookTunables.auditDefaultModel(for: .codex) })
    for model in models {
      for field in CodexToolList.lockedFields {
        XCTAssertTrue(model[field] is NSNull, "\(model["slug"] ?? "?") \(field)")
      }
    }
    XCTAssertEqual(CodexToolList.lockedFields, ["tool_mode", "multi_agent_version"])
  }

  /// ⟲ The list is the source with only the two fields changed: put each model's recorded values back
  /// (a value the source left out is taken out again) and the bytes are the source's, by SHA-256.
  func testTheListIsTheSourceWithOnlyTheLockedFieldsChanged() throws {
    let source = try rebuiltSource()

    XCTAssertEqual(source.count, try recorded("source", "bytes") as? Int)
    XCTAssertEqual(CodexToolList.sha256(of: source), try recorded("source", "sha256") as? String)
  }

  /// The source, rebuilt from the shipped list: each model's recorded values put back at the byte
  /// level, and a key the source left out taken out again.
  private func rebuiltSource() throws -> Data {
    var bytes = [UInt8](try shipped().data)
    let before = try XCTUnwrap(try record()["models_before"] as? [[String: Any]])

    for field in CodexToolList.lockedFields {
      let locked = Array(#""\#(field)":null"#.utf8)
      let found = Self.offsets(of: locked, in: bytes)
      XCTAssertEqual(found.count, before.count, "one \(field) per model")
      for (start, model) in zip(found, before).reversed() {
        let value = try XCTUnwrap(model[field] as? String, field)
        let end = start + locked.count
        if value == "(absent)" {
          XCTAssertEqual(bytes[start - 1], UInt8(ascii: ","), "an added key ends its model")
          bytes.removeSubrange((start - 1)..<end)
        } else {
          bytes.replaceSubrange(start..<end, with: Array(#""\#(field)":"\#(value)""#.utf8))
        }
      }
    }
    return Data(bytes)
  }

  // MARK: - The re-derive script (review F5)

  private static let scriptFile = PB0Evidence.repositoryRoot.appendingPathComponent("Scripts/codex-tool-list.sh")

  /// Runs the script with `arguments` under a hard time limit: its exit status (nil when it did not
  /// exit on its own), stdout and stderr. jq comes from Homebrew's or the system's PATH; without it
  /// the script exits 2 and the test fails, never skips.
  private func script(_ arguments: [String]) async -> (status: Int32?, stdout: Data, stderr: String) {
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    let spec = BoundedProcessSpec(
      executableURL: URL(fileURLWithPath: "/bin/bash"), arguments: [Self.scriptFile.path] + arguments,
      environment: environment, workingDirectory: URL(fileURLWithPath: NSTemporaryDirectory()), standardInput: Data(),
      inputEnd: .afterInput, timeout: 60, killGrace: 0.5, stdoutLimit: 4 * 1_024 * 1_024, stderrLimit: 64 * 1_024)
    let result = await BoundedProcess().run(spec)
    let stderr = String(decoding: result.stderr, as: UTF8.self)
    guard case .exited(let status)? = result.termination, result.stop == nil else { return (nil, result.stdout, stderr) }
    return (status, result.stdout, stderr)
  }

  /// ⟲ Review F5: `Scripts/codex-tool-list.sh`, the tool each Codex update re-derives its list with,
  /// on 0.157.1's source (rebuilt from the shipped list and the record; no Codex run). `lock` writes
  /// the shipped list byte for byte, `record` writes the committed record, and `check` passes the
  /// pair, printing both SHA-256s, and refuses a list with one more change or no lock at all.
  func testTheReDeriveScriptRebuildsTheShippedList() async throws {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-rederive-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let source = scratch.appendingPathComponent("source.json")
    try rebuiltSource().write(to: source)
    let shipped = try shipped()

    let locked = await script(["lock", source.path])
    XCTAssertEqual(locked.status, 0, locked.stderr)
    XCTAssertEqual(locked.stdout, shipped.data, "lock writes the shipped list byte for byte")

    let before = await script(["record", source.path])
    XCTAssertEqual(before.status, 0, before.stderr)
    let records = try XCTUnwrap(try JSONSerialization.jsonObject(with: before.stdout) as? [[String: String]])
    XCTAssertEqual(records, try XCTUnwrap(try record()["models_before"] as? [[String: String]]))

    let checked = await script(["check", source.path, shipped.url.path])
    XCTAssertEqual(checked.status, 0, checked.stderr)
    let lines = String(decoding: checked.stdout, as: UTF8.self)
    XCTAssertTrue(lines.contains("source  \(try XCTUnwrap(try recorded("source", "sha256") as? String))  605341 bytes"), lines)
    XCTAssertTrue(lines.contains("locked  \(try XCTUnwrap(CodexToolList.pinned.first).sha256)  605321 bytes"), lines)

    var altered = shipped.data
    let description = try XCTUnwrap(altered.range(of: Data("Frontier".utf8)))
    altered[description.lowerBound] = UInt8(ascii: "f")
    let alteredFile = scratch.appendingPathComponent("altered.json")
    try altered.write(to: alteredFile)
    let changed = await script(["check", source.path, alteredFile.path])
    XCTAssertEqual(changed.status, 1, "one more change is refused")
    XCTAssertTrue(changed.stderr.contains("beyond the two fields"), changed.stderr)
    let unlocked = await script(["check", source.path, source.path])
    XCTAssertEqual(unlocked.status, 1, "a list with no lock is refused")
    XCTAssertTrue(unlocked.stderr.contains("does not have both fields null"), unlocked.stderr)
  }

  /// ⟲ `lock` refuses a source jq does not write back byte for byte — pretty-printed, or with é as a
  /// JSON escape, which jq writes as the letter — and writes no list: a lock made from it would change
  /// more than the two fields. The same model written as jq writes it locks.
  func testLockRefusesASourceJqDoesNotWriteBackByteForByte() async throws {
    let scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("commandos-codex-roundtrip-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    func source(_ name: String, _ text: String) throws -> String {
      let file = scratch.appendingPathComponent(name)
      try Data(text.utf8).write(to: file)
      return file.path
    }
    let compact = try source("compact.json", #"{"models":[{"slug":"m","tool_mode":"code","note":"café"}]}"# + "\n")
    let pretty = try source(
      "pretty.json", "{\n  \"models\": [\n    {\n      \"slug\": \"m\",\n      \"tool_mode\": \"code\"\n    }\n  ]\n}\n")
    // The escape for é, spelled out: backslash, then u00e9.
    let escape = "\\" + "u00e9"
    let escaped = try source(
      "escaped.json", #"{"models":[{"slug":"m","tool_mode":"code","note":"caf"# + escape + #""}]}"# + "\n")

    let locked = await script(["lock", compact])
    XCTAssertEqual(locked.status, 0, locked.stderr)
    XCTAssertEqual(
      String(decoding: locked.stdout, as: UTF8.self),
      #"{"models":[{"slug":"m","tool_mode":null,"note":"café","multi_agent_version":null}]}"# + "\n")
    for refused in [pretty, escaped] {
      let result = await script(["lock", refused])
      XCTAssertEqual(result.status, 1, "\(refused) was locked")
      XCTAssertEqual(result.stdout, Data(), "a list was written for \(refused)")
      XCTAssertTrue(result.stderr.contains("does not write \(refused) back byte for byte"), result.stderr)
    }
  }

  /// Where `needle` starts in `bytes`, in order.
  private static func offsets(of needle: [UInt8], in bytes: [UInt8]) -> [Int] {
    guard bytes.count >= needle.count else { return [] }
    return (0...(bytes.count - needle.count)).filter { start in
      bytes[start] == needle[0] && bytes[start..<(start + needle.count)].elementsEqual(needle)
    }
  }

  /// The record names the CLI's output as the source, and says why the static extract was not used.
  func testTheSourceIsTheCLIsOwnOutput() throws {
    XCTAssertEqual(try recorded("source", "command") as? String, "codex debug models --bundled")
    XCTAssertEqual(try record()["codex_version"] as? String, "codex-cli 0.157.1")
    XCTAssertEqual(try recorded("static_extract_cross_check", "result") as? String, "DIFFERS; the CLI output is pinned")
  }
}
