import Foundation
import XCTest
@testable import OrchestrationCore

/// review-cx4 on cx6 (trust-layers): Codex 0.161.0 reads project trust and its project root markers from
/// the merge of `/etc/codex/config.toml`, the account's `config.toml` and `/etc/codex/managed_config.toml`
/// over both (rust-v0.161.0 `codex-rs/config/src/loader/mod.rs:271-381`, `merge.rs:56-60`). CommandOS reads
/// the same three, merged the same way; a layer that is there but can't be read for sure, or a forced
/// managed-preferences config, leaves every folder untrusted (fail closed). git is not run here: the
/// repository lookup is given.
final class CodexProjectTrustLayerTests: XCTestCase {
  private let home = "/private/tmp/codex-layer-home"
  private var paths: [String] = []

  override func tearDown() {
    for path in paths.reversed() { try? FileManager.default.removeItem(atPath: path) }
    paths = []
    super.tearDown()
  }

  /// A new folder under /private/tmp (its real path).
  private func folder() throws -> String {
    let path = "/private/tmp/codex-layer-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
    paths.append(path)
    return path
  }

  private func entry(_ path: String, _ level: String = "trusted") -> String {
    "[projects.\"\(path)\"]\ntrust_level = \"\(level)\"\n"
  }

  /// The layer files this test's reads answer for; none of them is on disk.
  private let system = "/private/tmp/codex-layer-system/config.toml"
  private let managed = "/private/tmp/codex-layer-system/managed_config.toml"
  private var user: String { home + "/config.toml" }

  /// `folder`, in a repository whose main root and checkout top are `root`, under these layers' texts (nil:
  /// no such file).
  private func trusted(
    _ folder: String, root: String, system: String? = nil, user: String? = nil, managed: String? = nil,
    isForced: Bool = false
  ) -> Bool {
    let texts = [self.system: system, self.user: user, self.managed: managed]
    return CodexProjectTrust.isTrusted(
      folder: folder, codexHome: home, layers: .init(system: self.system, managed: self.managed),
      read: { path in texts[path].flatMap { $0 }.map { Data($0.utf8) } }, lookup: { _ in .root(root, top: root) },
      isForcedConfig: { isForced })
  }

  /// ⟲ A system or managed layer's entry trusts the folder with no entry in the account's config, as
  /// Codex's merge does; with none anywhere it stays untrusted.
  func testASystemOrManagedEntryTrustsTheFolder() throws {
    let repo = try folder()
    XCTAssertFalse(trusted(repo, root: repo), "no entry in any layer")
    XCTAssertTrue(trusted(repo, root: repo, system: entry(repo)))
    XCTAssertTrue(trusted(repo, root: repo, managed: entry(repo)))
    XCTAssertTrue(trusted(repo, root: repo, user: entry(repo)))
  }

  /// ⟲ A later layer's level wins (system, then the account's, then managed over both): the account's
  /// "untrusted" over the system's "trusted" refuses; managed's either way decides.
  func testALaterLayersLevelWins() throws {
    let repo = try folder()
    XCTAssertFalse(trusted(repo, root: repo, system: entry(repo), user: entry(repo, "untrusted")))
    XCTAssertTrue(trusted(repo, root: repo, system: entry(repo, "untrusted"), user: entry(repo)))
    XCTAssertFalse(trusted(repo, root: repo, user: entry(repo), managed: entry(repo, "untrusted")))
    XCTAssertTrue(trusted(repo, root: repo, user: entry(repo, "untrusted"), managed: entry(repo)))
  }

  /// ⟲ The merge is table by table: a table with no level in a later layer keeps an earlier layer's level,
  /// and the folder's own table — from any layer — decides alone.
  func testTheMergeIsTableByTable() throws {
    let repo = try folder()
    let sub = repo + "/sub"
    try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: false)
    let levelless = "[projects.\"\(repo)\"]\nmodel = \"gpt-6-luna\"\n"
    XCTAssertTrue(trusted(repo, root: repo, system: entry(repo), user: levelless))
    XCTAssertFalse(trusted(sub, root: repo, system: entry(sub, "untrusted"), user: entry(repo)), "its own, from the system")
    XCTAssertTrue(trusted(sub, root: repo, user: entry(repo, "untrusted"), managed: entry(sub)), "its own, from managed")
  }

  /// ⟲ `project_root_markers` named in the system or the managed layer widens the check to every folder
  /// above, as the account's own does: an entry above that is not "trusted" refuses.
  func testRootMarkersInAnyLayerWidenTheCheck() throws {
    let repo = try folder()
    let sub = repo + "/sub"
    try FileManager.default.createDirectory(atPath: sub, withIntermediateDirectories: false)
    let above = (repo as NSString).deletingLastPathComponent
    let config = entry(repo) + entry(above, "untrusted")
    let markers = "project_root_markers = [\".git\", \"package.json\"]\n"
    XCTAssertTrue(trusted(sub, root: repo, user: config), "the baseline")
    XCTAssertFalse(trusted(sub, root: repo, system: markers, user: config))
    XCTAssertFalse(trusted(sub, root: repo, user: config, managed: markers))
  }

  /// ⟲ Fails closed: a system or managed layer that is there but can't be read, isn't UTF-8, or holds a
  /// `projects` entry in a layout this reader does not read leaves every folder untrusted.
  func testALayerThatCannotBeReadLeavesEveryFolderUntrusted() throws {
    let repo = try folder()
    XCTAssertTrue(trusted(repo, root: repo, user: entry(repo)), "the baseline")
    // There, but the read fails: a folder where the system config goes.
    let blocked = try folder()
    let read = { (path: String) -> Data? in path == self.user ? Data(self.entry(repo).utf8) : nil }
    XCTAssertFalse(
      CodexProjectTrust.isTrusted(
        folder: repo, codexHome: home, layers: .init(system: blocked, managed: managed), read: read,
        lookup: { _ in .root(repo, top: repo) }, isForcedConfig: { false }))
    XCTAssertFalse(
      CodexProjectTrust.isTrusted(
        folder: repo, codexHome: home, layers: .init(system: system, managed: blocked), read: read,
        lookup: { _ in .root(repo, top: repo) }, isForcedConfig: { false }))
    let notText = { (path: String) -> Data? in path == self.user ? Data(self.entry(repo).utf8) : Data([0xFF, 0xFE, 0x00]) }
    XCTAssertFalse(
      CodexProjectTrust.isTrusted(
        folder: repo, codexHome: home, layers: .init(system: system, managed: managed), read: notText,
        lookup: { _ in .root(repo, top: repo) }, isForcedConfig: { false }))
    XCTAssertFalse(trusted(repo, root: repo, system: entry(repo) + entry(repo), user: entry(repo)), "a table written twice")
    XCTAssertFalse(trusted(repo, root: repo, user: entry(repo), managed: "projects.\"\(repo)\".trust_level = \"trusted\"\n"))
  }

  /// ⟲ A forced managed-preferences config (`config_toml_base64` of `com.openai.codex`) merges over every
  /// layer this reader reads, unseen: every folder is untrusted while one is forced.
  func testAForcedManagedConfigLeavesEveryFolderUntrusted() throws {
    let repo = try folder()
    XCTAssertTrue(trusted(repo, root: repo, user: entry(repo)))
    XCTAssertFalse(trusted(repo, root: repo, user: entry(repo), isForced: true))
  }

  /// ⟲ The layers Codex 0.161.0 reads on macOS, in its order.
  func testTheLayerFilesAreCodexsOwn() {
    XCTAssertEqual(
      CodexProjectTrust.ConfigLayers().files(codexHome: "/private/tmp/h"),
      ["/etc/codex/config.toml", "/private/tmp/h/config.toml", "/etc/codex/managed_config.toml"])
  }
}
