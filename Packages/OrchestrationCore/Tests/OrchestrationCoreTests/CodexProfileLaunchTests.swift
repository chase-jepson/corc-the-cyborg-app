import AgentBridgeCore
import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionPaneCore
import XCTest

@testable import OrchestrationCore

/// A Codex launch and Corc's file, end to end over a fake Codex home: the flag's real route (`SignalSupport.automation` →
/// `writeGate` → `Parts.forLaunch`), the store, and the resolver's argv (CX2, the lane's D1, D4, A8, I5).
final class CodexProfileLaunchTests: XCTestCase {
  private var home = ""
  private var data = ""
  private var made: [String] = []

  override func setUpWithError() throws {
    home = try folder("home")
    data = try folder("data")
  }

  override func tearDown() {
    for path in made.reversed() { try? FileManager.default.removeItem(atPath: path) }
    made = []
    super.tearDown()
  }

  private func folder(_ name: String) throws -> String {
    let path = "/private/tmp/corc-cx2-launch-\(name)-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    made.append(path)
    return path
  }

  private var file: String { CodexMessageToolsProfile.path(codexHome: home) }
  private var store: CodexMessageToolsProfileStore {
    CodexMessageToolsProfileStore(recordFile: URL(fileURLWithPath: data + "/codex-message-tools-file.json"))
  }

  private static let helper = "/private/tmp/fixtures/Corc.app/Contents/Helpers/commandos-agent"
  private static let dataRoot = "/private/tmp/fixtures/data"
  private static let socket = "/private/tmp/fixtures/data/run/agent.sock"
  private static let agent = AgentRef(agentID: AgentID(UUID()), generation: Generation(rawValue: 2)!)
  /// A version the write gate takes once the flag is on (the gate's list is not this lane's: CX6 ends it).
  private static let version = "0.161.0"

  /// The parts one launch gets by the flag's real route, then the store's one gate.
  private func parts(
    codexWritesEnabled: Bool, userMayDefineServer: Bool = false, messages: Bool = true, codexHome: String? = nil
  ) -> AutomationLaunchArguments.Parts {
    let gate = SignalSupport.automation(codexWritesEnabled: codexWritesEnabled)
      .writeGate(provider: .codex, version: Self.version)
    let parts = AutomationLaunchArguments.Parts.forLaunch(
      provider: .codex, usesClaudeStatusLine: false, messagesEnabled: messages, writeGate: gate, cliVersion: Self.version,
      codexNoticesParse: true, lineage: .usable, userMayDefineServer: userMayDefineServer, consumers: .inThisBuild)
    return store.prepareLaunch(parts, codexHome: codexHome ?? home)
  }

  private func argv(
    _ parts: AutomationLaunchArguments.Parts, conversation: AgentConversationLaunch? = .new(sessionID: UUID()),
    kickoff: String? = nil
  ) throws -> [String] {
    let automation = AutomationLaunchArguments(
      agent: Self.agent, helperPath: Self.helper, dataRoot: Self.dataRoot, socketPath: Self.socket, parts: parts,
      kickoff: kickoff)
    let toolchain = AgentToolchain(
      claudeExecutablePath: "/private/tmp/fixtures/claude", claudeConfigDirByWorkspace: [:],
      codexExecutablePath: "/private/tmp/fixtures/codex", codexHomeByWorkspace: [.personal: home])
    return try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: .codexPersonal, model: "gpt-6-luna", projectDirectory: "/private/tmp/project", conversation: conversation,
      banners: .untouched, automation: automation
    ).arguments
  }

  /// Every entry under `folder`, with its bytes: what "as it was" means.
  private func snapshot(_ folder: String) throws -> [String: Data] {
    var entries: [String: Data] = [:]
    for name in try FileManager.default.subpathsOfDirectory(atPath: folder) {
      let path = folder + "/" + name
      entries[name] = FileManager.default.contents(atPath: path) ?? Data()
    }
    return entries
  }

  private var mcpArguments: [String] {
    HelperInvocation(subcommand: .mcp, dataRoot: Self.dataRoot, socketPath: Self.socket, agent: Self.agent).arguments
  }

  /// Today's `-c` form, exactly as `main` passes it before this file.
  private var plainForm: [String] {
    [
      "-m", "gpt-6-luna", "-c", "check_for_update_on_startup=false",
      "-c", "notice.hide_rate_limit_model_nudge=true", "-c", "notice.hide_full_access_warning=true",
      "-c", "notice.hide_world_writable_warning=true",
      "-c", "mcp_servers.commandos.command=\"\(Self.helper)\"",
      "-c", "mcp_servers.commandos.args=[\(mcpArguments.map { "\"\($0)\"" }.joined(separator: ","))]",
      "-c", #"mcp_servers.commandos.default_tools_approval_mode="approve""#,
    ]
  }

  /// A launch with the file in place: `-p` where Corc's automation keys start, `enabled=true` last.
  private var profileForm: [String] {
    let start = Array(plainForm.prefix(4))
    return start + ["-p", "corc-message-tools"] + plainForm.dropFirst(4)
      + ["-c", "mcp_servers.commandos.enabled=true"]
  }

  /// With Codex automation off, argv's only automation keys are the notice hides.
  private var offForm: [String] {
    [
      "-m", "gpt-6-luna", "-c", "check_for_update_on_startup=false",
      "-c", "notice.hide_rate_limit_model_nudge=true", "-c", "notice.hide_full_access_warning=true",
      "-c", "notice.hide_world_writable_warning=true",
    ]
  }

  // MARK: D1

  /// ⟲ Mutant "the flag-off write" (D1, a binding rule): with Codex automation off, a launch against a fake Codex home
  /// leaves that home's listing and bytes as they were, makes no record, and its argv is unchanged.
  func testWithAutomationOffALaunchLeavesTheHomeAsItWasAndTheArgvUnchanged() throws {
    let otherFile = home + "/config.toml"
    FileManager.default.createFile(atPath: otherFile, contents: Data("model = \"x\"\n".utf8))
    let before = try snapshot(home)
    let parts = parts(codexWritesEnabled: false)
    XCTAssertEqual(try snapshot(home), before, "the Codex home changed")
    XCTAssertEqual(try snapshot(data), [:], "a record was made")
    XCTAssertFalse(parts.codexProfile)
    let arguments = try argv(parts)
    XCTAssertEqual(arguments, offForm)
    XCTAssertFalse(arguments.contains("-p"))
    XCTAssertFalse(arguments.contains { $0.contains("mcp_servers") })
  }

  /// ⟲ With automation off, even Corc's own file left from an earlier run isn't loaded: no `-p`.
  func testWithAutomationOffAFileAlreadyInPlaceIsNotPassed() throws {
    FileManager.default.createFile(atPath: file, contents: Data(CodexMessageToolsProfile.contents.utf8))
    let arguments = try argv(parts(codexWritesEnabled: false))
    XCTAssertEqual(arguments, offForm)
  }

  // MARK: On

  /// ⟲ With automation on: the file is written once, and the argv is `-p` plus today's keys plus `enabled=true`. A new
  /// session's and a resume's forms hold it; the kickoff stays last.
  func testWithAutomationOnTheLaunchLoadsTheFile() throws {
    let parts = parts(codexWritesEnabled: true)
    XCTAssertTrue(parts.passesCodexProfile)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home), [CodexMessageToolsProfile.fileName])
    XCTAssertEqual(try argv(parts), profileForm)
    XCTAssertEqual(try argv(parts, conversation: .resume(sessionID: "the-id")), ["resume", "the-id"] + profileForm)
    let kicked = try argv(parts, kickoff: "Corc handoff: read it.")
    XCTAssertEqual(Array(kicked.suffix(2)), ["--", "Corc handoff: read it."])
    XCTAssertEqual(Array(kicked.dropLast(2)), profileForm)
  }

  /// ⟲ I5, with the toggle on: list the fake `CODEX_HOME` after a launch. One new file. What was there is byte for byte what it was.
  func testI5ALaunchAddsOneFileToTheCodexHomeAndTouchesNothingElse() throws {
    let config = (home as NSString).appendingPathComponent("config.toml")
    let original = Data("model = \"gpt-6-luna\"\n".utf8)
    XCTAssertTrue(FileManager.default.createFile(atPath: config, contents: original))
    let parts = parts(codexWritesEnabled: true)
    _ = try argv(parts)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: home).sorted(), ["config.toml", CodexMessageToolsProfile.fileName].sorted())
    XCTAssertEqual(FileManager.default.contents(atPath: config), original)
    let args = try argv(parts)
    XCTAssertFalse(args.contains { $0.hasPrefix("hooks.") || $0.hasPrefix("notify") }, "never `-c hooks.*`, never `notify`")
  }

  // MARK: Every other state: the old way

  /// ⟲ Mutant "`-p` passed in removedByUser" (D4): a missing profile is a silent plain run, so the launch must drop `-p`
  /// and keep the tools by today's `-c` form, or the pane loses them with no error.
  func testAFileTheUserRemovedLaunchesTheOldWay() throws {
    _ = parts(codexWritesEnabled: true)
    try FileManager.default.removeItem(atPath: file)
    let arguments = try argv(parts(codexWritesEnabled: true))
    XCTAssertEqual(arguments, plainForm)
    XCTAssertFalse(arguments.contains("-p"))
    XCTAssertFalse(FileManager.default.fileExists(atPath: file), "never written again")
  }

  /// ⟲ A file that isn't Corc's: the old way too, and it stays.
  func testAFileThatIsNotOursLaunchesTheOldWay() throws {
    let theirs = Data("model = \"mine\"\n".utf8)
    FileManager.default.createFile(atPath: file, contents: theirs)
    XCTAssertEqual(try argv(parts(codexWritesEnabled: true)), plainForm)
    XCTAssertEqual(FileManager.default.contents(atPath: file), theirs)
  }

  /// ⟲ A folder that can't be written: the old way.
  func testAnUnwritableFolderLaunchesTheOldWay() throws {
    chmod(home, 0o500)
    defer { chmod(home, 0o700) }
    XCTAssertEqual(try argv(parts(codexWritesEnabled: true)), plainForm)
  }

  /// ⟲ Mutant "`-p` passed when B11 finds a user server" (A8): the launch gets no server, no `-p` and no file, even with
  /// Corc's file in place.
  func testAUserServerMeansNoFileAndNoProfile() throws {
    let found = parts(codexWritesEnabled: true, userMayDefineServer: true)
    XCTAssertFalse(found.passesCodexProfile)
    XCTAssertEqual(try snapshot(home), [:], "no file for a launch with no tools")
    FileManager.default.createFile(atPath: file, contents: Data(CodexMessageToolsProfile.contents.utf8))
    let arguments = try argv(parts(codexWritesEnabled: true, userMayDefineServer: true))
    XCTAssertFalse(arguments.contains("-p"))
    XCTAssertFalse(arguments.contains { $0.contains("mcp_servers") })
  }

  /// ⟲ Even parts that say so can't pass `-p` without the server: `passesCodexProfile` needs both (A8).
  func testNoServerMeansNoProfileWhateverThePartsSay() throws {
    var parts = AutomationLaunchArguments.Parts(
      hooks: false, statusLine: false, messages: false, writes: true, codexNotices: true, codexProfile: true)
    XCTAssertFalse(parts.passesCodexProfile)
    XCTAssertFalse(try argv(parts).contains("-p"))
    parts.messages = true
    parts.writes = false
    XCTAssertFalse(parts.passesCodexProfile)
    XCTAssertFalse(try argv(parts).contains("-p"))
  }

  /// ⟲ Through Codex's background server: reads only, so no `-p` (C0b delta 11).
  func testTheDaemonRouteGetsNoProfile() throws {
    let routed = CodexDaemonRoute.parts(
      AutomationLaunchArguments.Parts(hooks: false, statusLine: false, messages: true, writes: true, codexNotices: true),
      withoutDaemon: false)
    let prepared = store.prepareLaunch(routed.parts, codexHome: home)
    XCTAssertFalse(prepared.passesCodexProfile)
    XCTAssertEqual(try snapshot(home), [:])
  }

  /// ⟲ The kickoff's rule stands: a rotation whose launch would differ is caught by the tools, not by the file.
  func testTheFileDoesNotChangeWhetherTheToolsRun() throws {
    FileManager.default.createFile(atPath: file, contents: Data(CodexMessageToolsProfile.contents.utf8))
    let with = parts(codexWritesEnabled: true)
    XCTAssertTrue(with.mcpServer)
    try FileManager.default.removeItem(atPath: file)
    let without = parts(codexWritesEnabled: true)
    XCTAssertTrue(without.mcpServer)
    XCTAssertFalse(without.passesCodexProfile)
  }
}
