import SessionAllocation
import XCTest
@testable import UsageCore

/// PP5 — each account's sign-in check command: the pinned argv, the usage probe's environment rules plus
/// the billing strip, and PP0's safety conditions (never a folder the CLI would create or set up).
final class SignInCommandTests: XCTestCase {
  private let workingDirectory = URL(fileURLWithPath: "/private/tmp/usage-probe")
  private let home = "/private/tmp/user-root"
  private let defaultDir = "/private/tmp/user-root/.claude"
  private var baseEnvironment: [String: String] {
    [
      "PATH": "/usr/bin:/bin", "HOME": home,
      "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli", "GIT_DIR": "/private/tmp/repo/.git",
      "CLAUDE_CONFIG_DIR": "/private/tmp/other-claude", "CODEX_HOME": "/private/tmp/other-codex",
      "VSCODE_PID": "42",
    ]
  }

  /// Every billing name PP2a lists (PP0 added `CODEX_ACCESS_TOKEN`), spelled out so a name dropped
  /// from the strip fails here. Each gets a DUMMY value — never a real key.
  private let billingNames = [
    "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
    "OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN",
  ]

  /// `store`: where Codex keeps the account's sign-in (`CodexCredentialStore`), the file by default.
  private func probe(
    _ subscription: Subscription, configHome: String, base: [String: String]? = nil,
    removingPrefixes: [String] = [], folders: Set<String>? = nil, files: Set<String>? = nil,
    store: CodexCredentialStore = .file
  ) -> SignInProbe {
    let base = base ?? baseEnvironment
    let folders = folders ?? [configHome]
    let files = files ?? ["\(home)/.claude.json", "\(configHome)/.claude.json"]
    return SignInProbe.make(
      subscription: subscription, executablePath: "/private/tmp/bin/cli", configHome: configHome,
      claudeDefaultConfigDir: defaultDir, baseEnvironment: base, removingPrefixes: removingPrefixes,
      workingDirectory: workingDirectory, directoryExists: { folders.contains($0) },
      fileExists: { files.contains($0) }, codexCredentialStore: { _ in store })
  }

  private func skip(_ probe: SignInProbe) -> SignInSkip? {
    do {
      _ = try probe.makeCommand()
      return nil
    } catch {
      return error
    }
  }

  // MARK: argv

  /// ⟲ Claude: `claude auth status --json`, exactly.
  func testClaudeArgvIsPinned() throws {
    let command = try probe(.claudeWork, configHome: "/private/tmp/cw").makeCommand()
    XCTAssertEqual(command.executableURL.path, "/private/tmp/bin/cli")
    XCTAssertEqual(command.arguments, ["auth", "status", "--json"])
    XCTAssertEqual(command.workingDirectory, workingDirectory)
    XCTAssertEqual(command.timeout, SignInCommand.defaultTimeout)
  }

  /// ⟲ Codex: `codex login status`, exactly — told the store is the file, so a keyring setting the store
  /// reader cannot see (an escaped key, a trusted project's config) never makes it read the keyring (A12).
  func testCodexArgvIsPinned() throws {
    let command = try probe(.codexPersonal, configHome: "/private/tmp/xp").makeCommand()
    XCTAssertEqual(command.arguments, ["login", "status", "-c", #"cli_auth_credentials_store="file""#])
    XCTAssertEqual(command.workingDirectory, workingDirectory)
  }

  // MARK: Claude's folder and HOME

  /// ⟲ The default `~/.claude` account gets NO `CLAUDE_CONFIG_DIR` (it would read another Keychain entry
  /// and look signed out), and keeps the real HOME.
  func testDefaultClaudeAccountGetsNoConfigDirAndKeepsHome() throws {
    let environment = try probe(.claudePersonal, configHome: defaultDir).makeCommand().environment
    XCTAssertNil(environment["CLAUDE_CONFIG_DIR"])
    XCTAssertEqual(environment["HOME"], home)
  }

  /// ⟲ Any other Claude account is isolated by `CLAUDE_CONFIG_DIR` only: HOME stays the real one.
  func testOtherClaudeAccountGetsItsConfigDirAndKeepsHome() throws {
    let environment = try probe(.claudeWork, configHome: "/private/tmp/cw").makeCommand().environment
    XCTAssertEqual(environment["CLAUDE_CONFIG_DIR"], "/private/tmp/cw")
    XCTAssertEqual(environment["HOME"], home)
    XCTAssertNil(environment["CODEX_HOME"])
  }

  /// ⟲ PP0: Claude creates `.claude.json`, a lock and backups in a folder it has never used — so a
  /// folder without its global config is never checked.
  func testClaudeFolderWithoutGlobalConfigIsNeverChecked() {
    XCTAssertEqual(skip(probe(.claudeWork, configHome: "/private/tmp/cw", files: [])), .folderNotSetUp)
  }

  /// ⟲ The default account's global config is `$HOME/.claude.json`, not one inside `~/.claude`.
  func testDefaultClaudeAccountNeedsTheGlobalConfigInHome() {
    let inHomeOnly = probe(.claudePersonal, configHome: defaultDir, files: ["\(home)/.claude.json"])
    XCTAssertNil(skip(inHomeOnly))
    let inFolderOnly = probe(.claudePersonal, configHome: defaultDir, files: ["\(defaultDir)/.claude.json"])
    XCTAssertEqual(skip(inFolderOnly), .folderNotSetUp)
  }

  /// ⟲ Claude with no HOME is never checked: its sign-in read depends on HOME.
  func testClaudeWithoutHomeIsNeverChecked() {
    var base = baseEnvironment
    base["HOME"] = nil
    XCTAssertEqual(skip(probe(.claudeWork, configHome: "/private/tmp/cw", base: base)), .homeMissing)
  }

  // MARK: Codex's home

  /// ⟲ R16: with the file store, a home without Codex's sign-in file (after `codex logout`) is checked —
  /// `codex login status` then answers "Not logged in". No file is asked about at all.
  func testCodexFileStoreHomeWithoutItsSignInFileIsChecked() throws {
    let command = try probe(.codexPersonal, configHome: "/private/tmp/xp", files: [], store: .file).makeCommand()
    XCTAssertEqual(command.arguments, ["login", "status", "-c", #"cli_auth_credentials_store="file""#])
  }

  /// ⟲ R16 / A12: a sign-in kept anywhere but the file (keyring, auto, memory, or a setting CommandOS
  /// cannot read for sure) is never checked: the check could read the keyring and show a Keychain dialog.
  /// It reads unknown, whatever files the home holds.
  func testCodexStoreOtherThanTheFileIsNeverChecked() {
    XCTAssertEqual(skip(probe(.codexPersonal, configHome: "/private/tmp/xp", store: .other)), .credentialsNotInFile)
  }

  /// ⟲ R16: the store is read for this account's own home, each time the command is built — a setting
  /// changed after launch counts at the next check.
  func testCodexStoreIsReadForItsHomeEachTimeTheCommandIsBuilt() {
    let isFile = LockedFlag(true)
    let homes = LockedStrings()
    let probe = SignInProbe.make(
      subscription: .codexWork, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xw",
      claudeDefaultConfigDir: defaultDir, baseEnvironment: [:], removingPrefixes: [],
      workingDirectory: workingDirectory, directoryExists: { _ in true }, fileExists: { _ in false },
      codexCredentialStore: { home in
        homes.append(home)
        return isFile.value ? .file : .other
      })
    XCTAssertNil(skip(probe))
    isFile.value = false
    XCTAssertEqual(skip(probe), .credentialsNotInFile)
    XCTAssertEqual(homes.values, ["/private/tmp/xw", "/private/tmp/xw"])
  }

  /// ⟲ A missing home is never checked, and its store is never read.
  func testMissingCodexHomeIsNeverReadForItsStore() {
    let homes = LockedStrings()
    let probe = SignInProbe.make(
      subscription: .codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xp",
      claudeDefaultConfigDir: defaultDir, baseEnvironment: [:], removingPrefixes: [],
      workingDirectory: workingDirectory, directoryExists: { _ in false }, fileExists: { _ in true },
      codexCredentialStore: { home in
        homes.append(home)
        return .file
      })
    XCTAssertEqual(skip(probe), .configFolderMissing)
    XCTAssertEqual(homes.values, [])
  }

  /// ⟲ A Codex account is checked over its own `CODEX_HOME`, always set.
  func testCodexAccountGetsItsHome() throws {
    let environment = try probe(.codexWork, configHome: "/private/tmp/xw").makeCommand().environment
    XCTAssertEqual(environment["CODEX_HOME"], "/private/tmp/xw")
    XCTAssertNil(environment["CLAUDE_CONFIG_DIR"])
    XCTAssertEqual(environment["HOME"], home)
  }

  // MARK: Missing folders

  /// ⟲ A missing config folder is never checked, for either provider: the CLI would create it.
  func testMissingConfigFolderIsNeverChecked() {
    XCTAssertEqual(skip(probe(.claudeWork, configHome: "/private/tmp/cw", folders: [])), .configFolderMissing)
    XCTAssertEqual(skip(probe(.claudePersonal, configHome: defaultDir, folders: [])), .configFolderMissing)
    XCTAssertEqual(skip(probe(.codexPersonal, configHome: "/private/tmp/xp", folders: [])), .configFolderMissing)
  }

  /// ⟲ The folder is looked at when the command is built, not when the probe is made: one deleted after
  /// launch is never checked.
  func testFolderIsLookedAtEachTimeTheCommandIsBuilt() {
    let isThere = LockedFlag(true)
    let probe = SignInProbe.make(
      subscription: .codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xp",
      claudeDefaultConfigDir: defaultDir, baseEnvironment: [:], removingPrefixes: [],
      workingDirectory: workingDirectory, directoryExists: { _ in isThere.value }, fileExists: { _ in true },
      codexCredentialStore: { _ in .file })
    XCTAssertNil(skip(probe))
    isThere.value = false
    XCTAssertEqual(skip(probe), .configFolderMissing)
  }

  // MARK: Environment

  /// ⟲ PP2a: no billing name reaches either check (dummy values only); host-session and git variables,
  /// other accounts' folders and the caller's prefixes go too.
  func testBillingNamesAndHostVariablesAreStripped() throws {
    let base = baseEnvironment.merging(billingNames.map { ($0, "dummy-not-a-real-key") }) { _, dummy in dummy }
    for (subscription, home) in [(Subscription.claudeWork, "/private/tmp/cw"), (.codexPersonal, "/private/tmp/xp")] {
      let environment = try probe(subscription, configHome: home, base: base, removingPrefixes: ["VSCODE_"])
        .makeCommand().environment
      for name in billingNames {
        XCTAssertNil(environment[name], "\(subscription.label) kept \(name)")
      }
      let accountVariable = subscription.provider == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"
      XCTAssertEqual(Set(environment.keys), ["PATH", "HOME", accountVariable], subscription.label)
    }
  }

  /// The base environment is read when the command is built, never when the probe is made: at launch
  /// the login environment may still be resolving.
  func testBaseEnvironmentIsReadOnlyWhenTheCommandIsBuilt() throws {
    let reads = LockedCounter()
    let base = baseEnvironment
    let probe = SignInProbe.make(
      subscription: .codexPersonal, executablePath: "/private/tmp/bin/codex", configHome: "/private/tmp/xp",
      claudeDefaultConfigDir: defaultDir, baseEnvironment: { reads.increment(); return base }(),
      removingPrefixes: [], workingDirectory: workingDirectory, directoryExists: { _ in true },
      fileExists: { _ in true }, codexCredentialStore: { _ in .file })
    XCTAssertEqual(reads.value, 0)
    _ = try probe.makeCommand()
    XCTAssertEqual(reads.value, 1)
  }
}

final class LockedStrings: @unchecked Sendable {
  private let lock = NSLock()
  private var strings: [String] = []

  func append(_ string: String) { lock.withLock { strings.append(string) } }
  var values: [String] { lock.withLock { strings } }
}

final class LockedFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var flag: Bool

  init(_ flag: Bool) { self.flag = flag }

  var value: Bool {
    get { lock.withLock { flag } }
    set { lock.withLock { flag = newValue } }
  }
}

final class LockedCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}
