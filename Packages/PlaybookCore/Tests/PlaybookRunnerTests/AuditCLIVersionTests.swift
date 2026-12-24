import CommandOSShell
import Foundation
import PlaybookRunner
import XCTest

final class AuditCLIVersionTests: XCTestCase {
  func testReadsTheFirstWordAsMajorMinorPatch() {
    XCTAssertEqual(AuditCLIVersion(reported: "2.1.286 (Claude Code)"), AuditCLIVersion(major: 2, minor: 1, patch: 286))
    XCTAssertEqual(AuditCLIVersion(reported: "  2.1.286\n"), AuditCLIVersion(major: 2, minor: 1, patch: 286))
    XCTAssertEqual(AuditCLIVersion(reported: "2.1.286")?.minorVersion, AuditCLIMinorVersion(major: 2, minor: 1))
  }

  func testAnythingElseReadsAsNoVersion() {
    for text in ["", "codex-cli 0.157.1", "2.1", "2.1.286.1", "2.1.286-beta", "2..286", "v2.1.286", "2.1.x", "1234567890.1.1"] {
      XCTAssertNil(AuditCLIVersion(reported: text), text)
    }
  }
}

/// The bounded `--version` read, with fake CLIs (/bin/sh scripts) only.
final class AuditCLIVersionReaderTests: XCTestCase {
  private var scratch: URL!

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/commandos-test-pb2a-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: scratch)
  }

  private func fakeCLI(_ body: String) throws -> URL {
    let url = scratch.appendingPathComponent("claude")
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    return url
  }

  private func read(_ cli: URL, timeout: TimeInterval = 5) async -> Result<String, AuditCommandError> {
    await AuditCLIVersionReader.read(
      executableURL: cli, environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.path], workingDirectory: scratch,
      timeout: timeout)
  }

  func testTheFirstLineOfACleanExitIsTheVersion() async throws {
    let cli = try fakeCLI(#"[ "$1" = "--version" ] && echo "2.1.286 (Claude Code)" && echo more"#)
    let result = await read(cli)
    XCTAssertEqual(try result.get(), "2.1.286 (Claude Code)")
  }

  func testAFailedOrSilentOrHungCLIHasNoVersion() async throws {
    let failed = await read(try fakeCLI("echo 2.1.286; exit 1"))
    XCTAssertEqual(failed, .failure(.unreadableVersion("no version line")))
    let silent = await read(try fakeCLI("exit 0"))
    XCTAssertEqual(silent, .failure(.unreadableVersion("no version line")))
    let start = Date()
    let hung = await read(try fakeCLI("sleep 30"), timeout: 0.5)
    XCTAssertEqual(hung, .failure(.unreadableVersion("no answer in time")))
    XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    let missing = await AuditCLIVersionReader.read(
      executableURL: scratch.appendingPathComponent("nothing"), environment: [:], workingDirectory: scratch)
    XCTAssertEqual(missing, .failure(.unreadableVersion("it did not start")))
  }
}
