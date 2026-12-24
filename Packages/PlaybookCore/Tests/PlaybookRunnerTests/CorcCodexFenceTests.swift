import CommandOSShell
import Foundation
import PlaybookCore
import XCTest

@_spi(CorcAnswer) @testable import PlaybookRunner

/// Step 6 K1 items 3 and 4 (plan §4.5 "Codex leg"): Corc's Codex command is the audit's fence, built
/// by the audit's own code paths, plus P0's three additions and Corc's own tool list; and it cannot be
/// built while the audit gate is closed. Real folders under /private/tmp: the skills-link check and
/// `realpath` run on the disk, as `make` runs them.
final class CorcCodexFenceTests: XCTestCase {
  private var scratch: URL!
  private var work: URL!
  private var reportFile: URL!
  private var codexHome: URL!

  override func setUpWithError() throws {
    scratch = URL(fileURLWithPath: "/private/tmp/corc-fence-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
    work = scratch.appendingPathComponent("data/corc/work", isDirectory: true)
    reportFile = scratch.appendingPathComponent("data/corc/reply/agent-report.txt")
    codexHome = scratch.appendingPathComponent("codex-home", isDirectory: true)
    for folder in [work!, reportFile.deletingLastPathComponent(), codexHome!] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: scratch)
  }

  private func request(
    version: String = "codex-cli 0.164.0", catalog: CorcCodexCatalog? = nil, prompt: String = "Corc question",
    base: [String: String] = ["HOME": "/private/tmp/corc-fence-home", "PATH": "/usr/bin:/bin"],
    workFolder: URL? = nil
  ) throws -> CorcCodexRequest {
    CorcCodexRequest(
      executablePath: "/private/tmp/corc-fence-bin/codex", codexHome: codexHome.path, reportedVersion: version,
      catalog: try catalog ?? CorcP0Evidence.catalog(), workFolder: workFolder ?? work, reportFile: reportFile,
      prompt: Data(prompt.utf8), timeLimit: 45, killGrace: 1, outputLimit: 1 << 20, baseEnvironment: base)
  }

  private func refusal(_ request: CorcCodexRequest) -> AuditCommandError? {
    do {
      _ = try CorcCodexFence.parts(request)
      return nil
    } catch {
      return error
    }
  }

  // MARK: - Item 3: the argv

  /// ⟲ Corc's argv is P0's live row X19 (`x-live-6-noanalytics`) exactly, with this test's work
  /// folder, report file and the 0.164.0 Corc list in place of P0's scratch paths.
  func testTheArgvIsP0sLiveRowWithAnalyticsOff() throws {
    let parts = try CorcCodexFence.parts(try request())

    let catalog = try CorcP0Evidence.catalog().file.path
    let expected = try CorcP0Evidence.liveArgv().dropFirst().map { argument in
      argument.replacingOccurrences(of: CorcP0Evidence.workFolder, with: work.path)
        .replacingOccurrences(of: CorcP0Evidence.reportFile, with: reportFile.path)
        .replacingOccurrences(of: CorcP0Evidence.catalogFile, with: catalog)
    }
    XCTAssertEqual(parts.arguments, Array(expected))
    XCTAssertEqual(parts.arguments.last, "-", "the prompt must come from stdin")
    XCTAssertEqual(parts.executableURL.path, "/private/tmp/corc-fence-bin/codex")
  }

  /// ⟲ One code path: Corc's argv is the audit's argv for the same folder, report and list with
  /// exactly P0's three additions, and the audit's own argv is the shared builder with none.
  func testCorcsArgvIsTheAuditArgvPlusThreeAdditionsOnly() throws {
    let parts = try CorcCodexFence.parts(try request())
    let catalog = try CorcP0Evidence.catalog().file.path
    let audit = CodexAuditCommand.arguments(
      model: CorcCodexFence.model, launchDirectory: work.path, reportFile: reportFile.path, toolList: catalog)

    var withoutAdditions = parts.arguments
    for addition in [["-c", "analytics.enabled=false"], ["-c", #"model_reasoning_effort="low""#], ["--skip-git-repo-check"]] {
      let index = try XCTUnwrap(
        withoutAdditions.indices.first { Array(withoutAdditions[$0..<min($0 + addition.count, withoutAdditions.count)]) == addition },
        "\(addition)")
      withoutAdditions.removeSubrange(index..<index + addition.count)
    }
    XCTAssertEqual(withoutAdditions, audit)
    XCTAssertNotEqual(parts.arguments, audit, "the seam builds Corc's command, never an audit's")
    XCTAssertEqual(
      audit,
      CodexAuditCommand.fencedArguments(
        model: CorcCodexFence.model, launchDirectory: work.path, reportFile: reportFile.path, toolList: catalog,
        addedFlags: [], addedSettings: []))
  }

  /// Every audit `--disable` flag and fixed key is there, and the read fence names only the work folder.
  func testTheFullFenceIsThere() throws {
    let arguments = try CorcCodexFence.parts(try request()).arguments
    let disabled = zip(arguments, arguments.dropFirst()).filter { $0.0 == "--disable" }.map(\.1)
    XCTAssertEqual(disabled, CodexAuditCommand.disabledFeatures)
    XCTAssertEqual(disabled.count, 28)
    for key in CodexAuditCommand.fixedSettings {
      XCTAssertTrue(arguments.contains(key), key)
    }
    for flag in ["--ignore-user-config", "--ignore-rules", "--ephemeral", "--skip-git-repo-check", "--json"] {
      XCTAssertTrue(arguments.contains(flag), flag)
    }
    XCTAssertTrue(arguments.contains(
      #"permissions.audit.filesystem={":minimal"="read","\#(work.path)"="read",":tmpdir"="deny",":slash_tmp"="deny","/private/var/tmp"="deny"}"#))
    XCTAssertTrue(arguments.contains("project_doc_max_bytes=0"))
    XCTAssertEqual(arguments[arguments.firstIndex(of: "-m")! + 1], "gpt-6-luna")
  }

  /// The environment is the audit's Codex strip with the account's home; no run tag (no launch
  /// sweep claims Corc's call), and the work folder as PWD.
  func testTheEnvironmentIsTheAuditsCodexStrip() throws {
    let base = [
      "HOME": "/private/tmp/corc-fence-home", "PATH": "/usr/bin:/bin", "OPENAI_API_KEY": "dummy",
      "ANTHROPIC_BASE_URL": "http://127.0.0.1:1", "CODEX_API_KEY": "dummy", "CODEX_HOME": "/private/tmp/other",
      "GIT_DIR": "/private/tmp/repo/.git", AuditEnvironment.runTagVariable: "stale",
    ]
    let environment = try CorcCodexFence.parts(try request(base: base)).environment
    XCTAssertEqual(environment["CODEX_HOME"], codexHome.path)
    XCTAssertEqual(environment["COMMANDOS_AGENT_SESSION"], "1")
    XCTAssertEqual(environment["PWD"], work.path)
    XCTAssertEqual(environment["HOME"], "/private/tmp/corc-fence-home")
    XCTAssertEqual(environment["GIT_CEILING_DIRECTORIES"], work.deletingLastPathComponent().path, "review MUST-1")
    XCTAssertEqual(try CorcCodexFence.parts(try request(base: base)).processSpec.environment, environment)
    for name in ["OPENAI_API_KEY", "ANTHROPIC_BASE_URL", "CODEX_API_KEY", "GIT_DIR", AuditEnvironment.runTagVariable] {
      XCTAssertNil(environment[name], name)
    }
  }

  /// ⟲ The `$` transform: every `$` is followed by the word joiner, after the note.
  func testTheDollarTransformReachesThePrompt() throws {
    let parts = try CorcCodexFence.parts(try request(prompt: "Use $security-review here"))
    let expected = CodexAuditCommand.mentionBreakNote + "Use $\(CodexAuditCommand.mentionBreak)security-review here"
    XCTAssertEqual(String(decoding: parts.launch.prompt, as: UTF8.self), expected)
    XCTAssertEqual(parts.processSpec.standardInput, parts.launch.prompt)
  }

  /// ⟲ The skills-link check runs on the work folder, on the disk: a link out of it refuses.
  func testASkillLinkOutOfTheWorkFolderRefuses() throws {
    let outside = scratch.appendingPathComponent("outside/skill", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let skills = work.appendingPathComponent(".codex/skills", isDirectory: true)
    try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: skills.appendingPathComponent("leak"), withDestinationURL: outside)

    XCTAssertEqual(refusal(try request()), .skillLinkLeavesCopy(".codex/skills/leak"))
  }

  /// The process rules are the audit's: the work folder at spawn, the banned executables and the
  /// account's plugins folder, the banned subcommands.
  func testTheProcessRulesAreTheAudits() throws {
    let rules = try CorcCodexFence.parts(try request()).launch.processRules
    XCTAssertEqual(rules.workingDirectory, work.path)
    XCTAssertEqual(
      rules.bannedExecutableParts, CodexAuditCommand.bannedExecutableParts + [codexHome.path + "/plugins/"])
    XCTAssertEqual(rules.bannedSubcommands, CodexAuditCommand.bannedSubcommands)
  }

  // MARK: - Item 5 at the seam: the exact version and Corc's own list

  /// ⟲ The list must be for the exact version the CLI printed.
  func testAListForAnotherVersionRefuses() throws {
    XCTAssertEqual(refusal(try request(version: "codex-cli 0.164.1")), .toolListNotLocked("0.164.1"))
    XCTAssertEqual(refusal(try request(version: "codex-cli 0.157.1")), .toolListNotLocked("0.157.1"))
    XCTAssertEqual(refusal(try request(version: "0.164.0")), .unreadableVersion("0.164.0"))
  }

  /// A file that is not the pinned one, or one that does not lock `gpt-6-luna`, refuses.
  func testAnAlteredOrUnlockedListRefuses() throws {
    let pinned = try CorcP0Evidence.catalog()
    let altered = CorcCodexCatalog(version: pinned.version, file: pinned.file, sha256: String(repeating: "0", count: 64))
    XCTAssertEqual(refusal(try request(catalog: altered)), .toolListUnreadable("0.164.0"))

    let unlocked = scratch.appendingPathComponent("unlocked.json")
    try Data(#"{"models":[{"slug":"gpt-6-luna","tool_mode":"code_mode_only","multi_agent_version":null}]}"#.utf8)
      .write(to: unlocked)
    let sha = CodexToolList.sha256(of: try Data(contentsOf: unlocked))
    let catalog = CorcCodexCatalog(version: pinned.version, file: unlocked, sha256: sha)
    XCTAssertEqual(refusal(try request(catalog: catalog)), .modelNotInToolList("gpt-6-luna", "0.164.0"))
  }

  /// ⟲ An audit pin's file is never a Corc list, even for its own version and with its own SHA-256
  /// (review L3): the seam refuses it.
  func testAnAuditPinsCatalogIsRefused() throws {
    let audit = try XCTUnwrap(CodexToolList.pinned.first)
    let file = try audit.catalogFile(for: CorcCodexFence.model, searching: CodexToolList.defaultSearchFolders)
    let catalog = CorcCodexCatalog(version: audit.version, file: file, sha256: audit.sha256)
    XCTAssertEqual(
      refusal(try request(version: "codex-cli \(audit.version)", catalog: catalog)), .toolListNotLocked(audit.version.description))
  }

  /// A work folder with a pattern character cannot be the read fence's folder.
  func testAWorkFolderWithAPatternCharacterRefuses() throws {
    let odd = scratch.appendingPathComponent("data/co*rc/work", isDirectory: true)
    try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
    XCTAssertEqual(refusal(try request(workFolder: odd)), .patternCharacterInPath(odd.path))
  }

  // MARK: - Item 4: the gate

  /// ⟲ The seam asks the audit's own gate, first: while Codex is off it refuses before it reads the
  /// disk (a request whose folders do not exist still gets `providerOff`), and `isOpen` says so.
  func testTheSeamRefusesWhileTheGateIsClosed() throws {
    XCTAssertFalse(PlaybookTunables.isCodexAllowed, "Codex is off today; if this changes, test the open gate here")
    XCTAssertFalse(CorcCodexFence.isOpen)
    let missing = try request(workFolder: URL(fileURLWithPath: "/private/tmp/corc-fence-missing/work"))
    for candidate in [try request(), missing] {
      XCTAssertThrowsError(try CorcCodexFence.make(candidate)) { error in
        XCTAssertEqual(error as? AuditCommandError, .providerOff(.codex))
      }
    }
  }

  /// The gate's pass is the audit adapter's: the audit gate refuses the same way.
  func testTheAuditGateAndCorcsGateAreOne() {
    XCTAssertThrowsError(try AuditCommandBuilder.codexGatePass()) { error in
      XCTAssertEqual(error as? AuditCommandError, .providerOff(.codex))
    }
    XCTAssertThrowsError(try AuditCommandBuilder.adapter(for: .codex)) { error in
      XCTAssertEqual(error as? AuditCommandError, .providerOff(.codex))
    }
  }
}

/// P0's evidence for Corc (`docs/evidence/corc-headless-probe-2026-10-26.md`).
enum CorcP0Evidence {
  static let folder = "docs/evidence/corc-headless-probe"
  /// P0's scratch paths in row X19's argv.
  static let workFolder = "/private/tmp/corc-p0/work/x-live-6-noanalytics"
  static let reportFile = "/private/tmp/corc-p0/runs/x-live-6-noanalytics/agent-report.txt"
  static let catalogFile = "/private/tmp/corc-p0/catalog/codex-cli-0.164.0.json"
  /// The locked 0.164.0 list's SHA-256 (P0 X1).
  static let catalogSHA256 = "c6bc0f7a5a8a20d58d0048c5e219bc6307a274090102d6b8a41f7d2b9862d57c"

  static func url(_ relative: String) -> URL {
    PB0Evidence.repositoryRoot.appendingPathComponent(folder).appendingPathComponent(relative)
  }

  /// Row X19's argv, executable first.
  static func liveArgv() throws -> [String] {
    let data = try Data(contentsOf: url("codex/x-live-6-noanalytics.run.json"))
    let run = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return try XCTUnwrap(run["argv"] as? [String])
  }

  /// The locked 0.164.0 list P0 derived, as Corc pins it.
  static func catalog() throws -> CorcCodexCatalog {
    CorcCodexCatalog(
      version: AuditCLIVersion(major: 0, minor: 164, patch: 0),
      file: url("codex-tool-list-0.164.0/codex-cli-0.164.0.json"), sha256: catalogSHA256)
  }
}
