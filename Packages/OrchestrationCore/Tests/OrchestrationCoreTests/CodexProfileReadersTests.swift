import Foundation
import SessionAllocation
import XCTest

@testable import OrchestrationCore

/// The readers of Codex's layers learn Corc's file (CX2, A7, A8, the lane's D3, D8). Under `-p` Codex reads it, over the
/// account's `config.toml` and under the managed one (0.164.0 `config/src/loader/mod.rs:292-338`), and Codex's writes land
/// in it. Fake homes under /private/tmp only.
final class CodexProfileReadersTests: XCTestCase {
  private var home = ""
  private var made: [String] = []
  private let stub = CodexMessageToolsProfile.contents

  override func setUpWithError() throws {
    home = try folder()
  }

  override func tearDown() {
    for path in made.reversed() { try? FileManager.default.removeItem(atPath: path) }
    made = []
    super.tearDown()
  }

  private func folder() throws -> String {
    let path = "/private/tmp/corc-cx2-readers-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    made.append(path)
    return path
  }

  private var profile: String { CodexMessageToolsProfile.path(codexHome: home) }

  private func writeProfile(_ text: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: profile))
  }

  // MARK: B11

  /// B11 over the fake home's real files; everything outside it is missing.
  private func b11(managed: Bool = false) -> ClaudeMCPServerCheck.Finding {
    let home = home
    return CodexMCPServerCheck.check(
      serverName: "commandos", codexHome: home, launchDirectory: "/private/tmp/no-such-launch-folder",
      realPath: { _ in nil },
      read: { path in path.hasPrefix(home + "/") ? CodexMCPServerCheck.readFile(path) : .missing },
      hasManagedPreferences: { managed }, isPresent: { _ in false }, listFolders: { _ in .missing })
  }

  /// ⟲ Mutant "B11 counting Corc's stub" (A8, A13): in state `ours` the stub isn't the user's server, or Corc's own file
  /// would take the tools away from every launch.
  func testB11SkipsCorcsFileWhileItIsOurs() throws {
    try writeProfile(stub)
    XCTAssertEqual(b11(), .none)
    try writeProfile("model = \"gpt-6.1-sol\"\n" + stub + "\n[mcp_servers.github]\ncommand = \"npx\"\n")
    XCTAssertEqual(b11(), .none, "a user's other lines keep it `ours`")
  }

  /// ⟲ A8: in every other state it counts as the user's. Mutant "B11 skips the file in any state".
  func testB11CountsTheFileInEveryOtherState() throws {
    XCTAssertEqual(b11(), .none, "nothing there")
    try writeProfile("[mcp_servers.commandos]\ncommand = \"theirs\"\n")
    XCTAssertEqual(b11(), .defined(path: profile))
    try writeProfile(stub + "\n[mcp_servers.commandos.env]\nA = \"1\"\n")
    XCTAssertEqual(b11(), .defined(path: profile), "Corc's stub with the user's key on it")
    try writeProfile("[broken\n")
    XCTAssertEqual(b11(), .unknown(path: profile), "a file that can't be read for sure")
    try writeProfile("model = \"x\"\n")
    XCTAssertEqual(b11(), .none, "not Corc's, and it names no such server")
  }

  /// ⟲ A link to Corc's very bytes reads as the user's: B11's question reads with no link followed, as the state does.
  func testB11CountsALinkToCorcsBytes() throws {
    let target = try folder() + "/looks-like-ours"
    try Data(stub.utf8).write(to: URL(fileURLWithPath: target))
    try FileManager.default.createSymbolicLink(atPath: profile, withDestinationPath: target)
    XCTAssertEqual(b11(), .defined(path: profile))
  }

  /// ⟲ Corc's file doesn't hide a server in another layer.
  func testB11StillReadsTheAccountsConfig() throws {
    try writeProfile(stub)
    let user = home + "/config.toml"
    try Data("[mcp_servers.commandos]\ncommand = \"theirs\"\n".utf8).write(to: URL(fileURLWithPath: user))
    XCTAssertEqual(b11(), .defined(path: user))
  }

  // MARK: Trust

  private func entry(_ path: String, _ level: String = "trusted") -> String {
    "\n[projects.\"\(path)\"]\ntrust_level = \"\(level)\"\n"
  }

  private let system = "/private/tmp/cx2-system/config.toml"
  private let managed = "/private/tmp/cx2-system/managed_config.toml"

  /// `folder`, its own repository's root, by these layers' texts; the file's layer only when `usesProfile`.
  private func trusted(
    _ folder: String, usesProfile: Bool, user: String? = nil, profile: String? = nil, managed: String? = nil,
    unreadableProfile: Bool = false, root: String? = nil
  ) -> Bool {
    let texts = [home + "/config.toml": user, self.profile: profile, self.managed: managed]
    let path = self.profile
    return CodexProjectTrust.isTrusted(
      folder: folder, codexHome: home,
      layers: .init(system: system, managed: self.managed, usesProfile: usesProfile),
      read: { file in
        if unreadableProfile, file == path { return nil }
        return texts[file].flatMap { $0 }.map { Data($0.utf8) }
      },
      lookup: { _ in .root(root ?? folder, top: root ?? folder) }, isForcedConfig: { false })
  }

  /// ⟲ Mutant "the trust reader not reading the profile" (D3): a trust answer Codex saved in Corc's file under `-p`
  /// counts for a launch that passes `-p`, and the fresh session starts.
  func testATrustAnswerInCorcsFileCountsUnderP() throws {
    let repo = try folder()
    XCTAssertFalse(trusted(repo, usesProfile: true))
    XCTAssertTrue(trusted(repo, usesProfile: true, profile: stub + entry(repo)))
    XCTAssertEqual(
      CodexProjectTrust.ConfigLayers(system: system, managed: managed, usesProfile: true).files(codexHome: home),
      [system, home + "/config.toml", profile, managed], "the profile sits over the account's, under the managed one")
  }

  /// ⟲ A launch with no `-p` doesn't load the file, so an entry there trusts nothing: its dialog would wait unseen.
  func testAnEntryInCorcsFileTrustsNothingWithoutP() throws {
    let repo = try folder()
    XCTAssertFalse(trusted(repo, usesProfile: false, profile: stub + entry(repo)))
    XCTAssertEqual(
      CodexProjectTrust.ConfigLayers(system: system, managed: managed).files(codexHome: home),
      [system, home + "/config.toml", managed])
  }

  /// ⟲ Layer order, as Codex merges: the file over the account's, the managed one over the file. A worktree's trust comes
  /// from its root's entry there too.
  func testCorcsFileMergesInCodexsOrder() throws {
    let repo = try folder()
    XCTAssertFalse(trusted(repo, usesProfile: true, user: entry(repo), profile: stub + entry(repo, "untrusted")))
    XCTAssertTrue(trusted(repo, usesProfile: true, user: entry(repo, "untrusted"), profile: stub + entry(repo)))
    XCTAssertTrue(trusted(repo, usesProfile: true, user: entry(repo), profile: stub), "config.toml still counts under -p")
    XCTAssertFalse(trusted(repo, usesProfile: true, profile: stub + entry(repo), managed: entry(repo, "untrusted")))
    let worktree = try folder()
    XCTAssertTrue(trusted(worktree, usesProfile: true, profile: stub + entry(repo), root: repo))
  }

  /// ⟲ The file's `project_root_markers` count: the walk goes further, and a nearer untrusted entry refuses (fail closed).
  func testCorcsFilesRootMarkersCount() throws {
    let repo = try folder()
    let sub = repo + "/sub"
    try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: false)
    XCTAssertTrue(trusted(sub, usesProfile: true, profile: stub + entry(repo), root: repo))
    let marked = "project_root_markers = [\".hg\"]\n" + stub + entry("/private/tmp", "untrusted") + entry(repo)
    XCTAssertFalse(trusted(sub, usesProfile: true, profile: marked, root: repo))
  }

  /// ⟲ A file that can't be read for sure leaves the folder untrusted under `-p`; with no `-p` it isn't read at all.
  func testAnUnreadableFileIsFailClosedUnderP() throws {
    let repo = try folder()
    try writeProfile(stub)
    XCTAssertFalse(trusted(repo, usesProfile: true, user: entry(repo), unreadableProfile: true))
    XCTAssertTrue(trusted(repo, usesProfile: false, user: entry(repo), unreadableProfile: true))
  }

  /// ⟲ The refusal the launcher calls takes the same layer, with git on its thread (a real repository).
  func testTheLaunchersRefusalReadsTheLayer() async throws {
    let repo = try folder()
    let git = Process()
    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    git.arguments = ["-c", "init.defaultBranch=main", "init", "-q", repo]
    git.environment = ["PATH": "/usr/bin:/bin", "HOME": repo]
    try git.run()
    git.waitUntilExit()
    XCTAssertEqual(git.terminationStatus, 0)
    try writeProfile(stub + entry(repo))
    let withP = await CodexProjectTrust.refusal(folder: repo, codexHome: home, usesProfile: true)
    XCTAssertNil(withP)
    let withoutP = await CodexProjectTrust.refusal(folder: repo, codexHome: home, usesProfile: false)
    XCTAssertEqual(withoutP, CodexProjectTrust.notTrustedReason)
  }

  // MARK: The unload delay and the markers

  private func delay(folder: String) -> UInt64? {
    let none = home + "/no-such-config.toml"
    let read = CodexRolloutFinder.unloadDelaySeconds(
      codexHomes: [.personal: home], systemConfig: none, managedConfig: none, isForcedConfig: { false },
      workingFolder: { _ in folder })
    return read(.codexPersonal, 4242)
  }

  /// ⟲ The file's `thread_unload_delay_secs` counts (the lane's D8): a user's line there can close a log unseen. A file
  /// that isn't there changes nothing; one that can't be read is unknown.
  func testTheUnloadDelayReadsCorcsFile() throws {
    let work = try folder()
    XCTAssertEqual(delay(folder: work), CodexThreadUnloadDelay.defaultSeconds, "no file: Codex's own value")
    try writeProfile(stub)
    XCTAssertEqual(delay(folder: work), CodexThreadUnloadDelay.defaultSeconds, "Corc's own lines set none")
    try writeProfile("thread_unload_delay_secs = 3\n" + stub)
    XCTAssertEqual(delay(folder: work), 3)
    try Data([0xFF, 0xFE]).write(to: URL(fileURLWithPath: profile))
    XCTAssertNil(delay(folder: work))
  }

  /// ⟲ The markers list knows the file (CX1's item): `project_root_markers` there sends the walk up, so a layer above the
  /// folder counts.
  func testTheMarkersListReadsCorcsFile() throws {
    let top = try folder()
    let work = top + "/a/b"
    try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: top + "/a/.codex", withIntermediateDirectories: false)
    try Data("thread_unload_delay_secs = 7\n".utf8).write(to: URL(fileURLWithPath: top + "/a/.codex/config.toml"))
    XCTAssertEqual(delay(folder: work), CodexThreadUnloadDelay.defaultSeconds, "the folder alone")
    try writeProfile("project_root_markers = [\".hg\"]\n" + stub)
    XCTAssertEqual(delay(folder: work), 7)
    XCTAssertEqual(
      CodexThreadUnloadDelay.accountConfigs(codexHome: home), [home + "/config.toml", profile])
  }
}
