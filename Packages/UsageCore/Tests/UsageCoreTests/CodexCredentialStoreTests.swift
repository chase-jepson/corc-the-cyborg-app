import Darwin
import XCTest
@testable import UsageCore

/// R16 (Chase 2026-10-02): where Codex keeps an account's sign-in, from its `cli_auth_credentials_store`
/// setting. Live facts (codex-cli 0.157.1, scratch homes, lane probe 2026-10-02): with no setting, or
/// "file", `codex login status` reads the sign-in file; with "ephemeral" it ignores it; an unknown value
/// fails ("unknown variant"). Keyring and "auto" were not run: they read the keyring (A12). Only a store
/// that is certainly "file" is `.file`.
final class CodexCredentialStoreTests: XCTestCase {
  private let home = "/private/tmp/codex-home"

  /// The store with `userConfig` as the account's `config.toml` (nil: no file), the system files given,
  /// and managed preferences on or off.
  private func store(
    userConfig: String?, system: [String: CodexCredentialStore.ConfigFile] = [:], managed: Bool = false
  ) -> CodexCredentialStore {
    CodexCredentialStore.read(
      codexHome: home,
      readFile: { path in
        if path == "\(self.home)/config.toml" { return userConfig.map(CodexCredentialStore.ConfigFile.text) ?? .missing }
        return system[path] ?? .missing
      },
      hasManagedPreferences: { managed })
  }

  // MARK: The account's config

  /// ⟲ No config, or one that never names the setting: Codex's default, the file.
  func testNoSettingIsTheFile() {
    XCTAssertEqual(store(userConfig: nil), .file)
    XCTAssertEqual(store(userConfig: ""), .file)
    let shaped = """
      model = "gpt-6-sol"
      notify = ["/private/tmp/notify.sh"]

      [projects."/private/tmp/project"]
      trust_level = "trusted"

      [mcp_servers.docs]
      command = "/private/tmp/bin/docs"
      """
    XCTAssertEqual(store(userConfig: shaped), .file)
  }

  /// ⟲ A plain top-level "file", in each spelling TOML allows for it.
  func testAPlainFileSettingIsTheFile() {
    for line in [
      #"cli_auth_credentials_store = "file""#, "cli_auth_credentials_store = 'file'",
      #"cli_auth_credentials_store="file""#, "  \tcli_auth_credentials_store = \"file\"  # where Codex keeps it",
    ] {
      XCTAssertEqual(store(userConfig: "model = \"gpt-6-sol\"\n\(line)\n[projects.x]\n"), .file, line)
    }
    XCTAssertEqual(store(userConfig: "model = \"x\"\r\ncli_auth_credentials_store = \"file\"\r\n"), .file, "CRLF")
  }

  /// ⟲ Every other store: the keyring (A12), "auto" (keyring first), memory only, and a value Codex
  /// refuses.
  func testEveryOtherValueIsOther() {
    for value in ["keyring", "auto", "ephemeral", "bogus", "File", "FILE"] {
      XCTAssertEqual(store(userConfig: "cli_auth_credentials_store = \"\(value)\""), .other, value)
    }
  }

  /// ⟲ A mention CommandOS cannot read for sure is `.other` — never a guess of "file".
  func testAnUnclearMentionIsOther() {
    let unclear = [
      "in a table": "[profiles.p]\ncli_auth_credentials_store = \"file\"",
      "a quoted key": "\"cli_auth_credentials_store\" = \"file\"",
      "twice": "cli_auth_credentials_store = \"file\"\ncli_auth_credentials_store = \"file\"",
      "a multi-line string": "cli_auth_credentials_store = \"\"\"file\"\"\"",
      "inside another value": "developer_instructions = \"cli_auth_credentials_store = 'file'\"",
      "a longer key": "cli_auth_credentials_store_extra = \"file\"",
      "no closing quote": "cli_auth_credentials_store = \"file",
      "text after the value": "cli_auth_credentials_store = \"file\" x",
      "no value": "cli_auth_credentials_store =",
    ]
    for (name, config) in unclear {
      XCTAssertEqual(store(userConfig: config), .other, name)
    }
  }

  /// ⟲ A commented-out line is no setting: it never changes the store.
  func testACommentIsNoSetting() {
    XCTAssertEqual(store(userConfig: "# cli_auth_credentials_store = \"keyring\"\nmodel = \"x\""), .file)
    XCTAssertEqual(store(userConfig: "  # cli_auth_credentials_store = 'auto'"), .file)
  }

  /// ⟲ An account config that is there but cannot be read is `.other`.
  func testAnUnreadableAccountConfigIsOther() {
    let store = CodexCredentialStore.read(
      codexHome: home, readFile: { $0 == "\(self.home)/config.toml" ? .unreadable : .missing },
      hasManagedPreferences: { false })
    XCTAssertEqual(store, .other)
  }

  // MARK: The layers above the account's

  /// ⟲ A system file that names the setting, or that cannot be read, decides `.other` — even over an
  /// account config that says "file". One that is there without the setting changes nothing.
  func testSystemFilesThatNameTheSettingMakeItOther() {
    for path in CodexCredentialStore.systemConfigPaths {
      XCTAssertEqual(
        store(userConfig: "cli_auth_credentials_store = \"file\"", system: [path: .text("cli_auth_credentials_store = \"file\"")]),
        .other, path)
      XCTAssertEqual(store(userConfig: nil, system: [path: .unreadable]), .other, path)
      XCTAssertEqual(store(userConfig: nil, system: [path: .text("model = \"gpt-6-sol\"")]), .file, path)
    }
  }

  /// ⟲ Codex's managed preferences (MDM) are not decoded: either key there makes the store `.other`.
  func testManagedPreferencesMakeItOther() {
    XCTAssertEqual(store(userConfig: nil, managed: true), .other)
  }

  /// ⟲ The three system files are the ones codex-cli 0.157.1 names, and the account's file is its
  /// `config.toml`.
  func testTheFilesRead() {
    XCTAssertEqual(
      CodexCredentialStore.systemConfigPaths,
      ["/etc/codex/config.toml", "/etc/codex/managed_config.toml", "/etc/codex/requirements.toml"])
    let paths = LockedStrings()
    _ = CodexCredentialStore.read(
      codexHome: home, readFile: { paths.append($0); return .missing }, hasManagedPreferences: { false })
    XCTAssertEqual(paths.values, CodexCredentialStore.systemConfigPaths + ["\(home)/config.toml"])
  }

  // MARK: Reading a file

  private var folder: URL!

  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("CodexCredentialStoreTests.\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  /// ⟲ A missing file (or a missing folder on the way) is `.missing`; a regular file is its text; a link
  /// is followed, as Codex follows it.
  func testReadingARealFile() throws {
    let file = folder.appendingPathComponent("config.toml")
    XCTAssertEqual(CodexCredentialStore.readConfig(atPath: file.path), .missing)
    XCTAssertEqual(CodexCredentialStore.readConfig(atPath: file.path + "/inside"), .missing)
    try Data("model = \"x\"\n".utf8).write(to: file)
    XCTAssertEqual(CodexCredentialStore.readConfig(atPath: file.path), .text("model = \"x\"\n"))
    let link = folder.appendingPathComponent("linked.toml")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertEqual(CodexCredentialStore.readConfig(atPath: link.path), .text("model = \"x\"\n"))
  }

  /// ⟲ A folder, a file too large, or bytes that are not UTF-8 are `.unreadable`.
  func testFilesThatCannotBeReadAreUnreadable() throws {
    XCTAssertEqual(CodexCredentialStore.readConfig(atPath: folder.path), .unreadable)
    let large = folder.appendingPathComponent("large.toml")
    try Data(count: CodexCredentialStore.configByteLimit + 1).write(to: large)
    XCTAssertEqual(CodexCredentialStore.readConfig(atPath: large.path), .unreadable)
    let binary = folder.appendingPathComponent("binary.toml")
    try Data([0xFF, 0xFE, 0x00, 0xC3]).write(to: binary)
    XCTAssertEqual(CodexCredentialStore.readConfig(atPath: binary.path), .unreadable)
  }

  /// ⟲ A FIFO in the file's place never stalls the check. The read runs on a thread of its own; if it
  /// stalls, a writer is opened after 2 s to free it, and the test fails instead of hanging.
  func testAFIFOIsUnreadableAtOnce() throws {
    let fifo = folder.appendingPathComponent("fifo.toml")
    XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
    let done = DispatchSemaphore(value: 0)
    let result = LockedStrings()
    Thread.detachNewThread {
      result.append(String(describing: CodexCredentialStore.readConfig(atPath: fifo.path)))
      done.signal()
    }
    if done.wait(timeout: .now() + 2) == .timedOut {
      let writer = open(fifo.path, O_WRONLY | O_NONBLOCK)
      if writer >= 0 { close(writer) }
      _ = done.wait(timeout: .now() + 2)
      XCTFail("reading a FIFO stalled")
    }
    XCTAssertEqual(result.values, [String(describing: CodexCredentialStore.ConfigFile.unreadable)])
  }
}
