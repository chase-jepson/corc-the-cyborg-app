import CommandOSShell
import Foundation
import OrchestrationCore
import SessionAllocation
import SessionPaneCore
import SettingsCore

/// This machine's real agent binaries and per-subscription config-home overrides (WS-E live-launch,
/// command-orc spec 2026-09-08). `OrchestrationCore.AgentLaunchResolver` stays pure/portable — only this
/// app-layer file knows the actual paths. Built from `NSHomeDirectory()` rather than a literal home-dir
/// string so the tracked source never embeds a real username-scoped path (the repo's publication gate
/// rejects those) while still resolving to the exact real paths at runtime.
///
/// Discovered, not hardcoded (2026-09-24, after the Mac move): the binary is the first install found
/// (native installer, Homebrew, then newest nvm), and only accounts whose config home exists are
/// offered — so a personal-only Mac never launches (and never creates) a Work account home. Checked
/// once, at launch: Settings ▸ Agents shows what was found then (A10). A candidate must be a program,
/// not a folder (`SessionLauncher.isExecutableProgram`, which follows nvm's symlinked `claude`).
enum AgentToolchainConfiguration {
  private static let home = NSHomeDirectory()
  private static var fileManager: FileManager { .default }

  /// Every account's config home Corc looks for, found or not.
  private static let claudeHomes: [Workspace: String] = [
    .personal: "\(home)/.claude",
    .work: "\(home)/.claude-work",
  ]
  /// The owner's real Codex homes: what Corc looks for, and what a Debug test home must never be.
  private static let realCodexHomes: [Workspace: String] = [
    .personal: "\(home)/.codex",
    .work: "\(home)/.codex-work",
  ]
  /// The Codex homes Corc looks for: the real ones, or a Debug run's test home alone (CX0, A9). Every account,
  /// Settings ▸ Agents' rows and their model lists read this, so a run with a test home never looks at the
  /// owner's homes.
  private static let codexHomes: [Workspace: String] = codexTestHome.map { [.personal: $0] } ?? realCodexHomes

  #if DEBUG
    /// Every real Codex home, also under the account database's home: what the test home must never be.
    private static let everyRealCodexHome = CodexTestHomeFlag.withAccountHome(Array(realCodexHomes.values))
    /// `--corc-codex-home <folder>` (Codex automation plan CX0, A9; `CodexTestHomeFlag`), read once from the launch
    /// arguments, the first time anything reads a Codex home (`AppModel.init`). A flag that can't be used stops the
    /// launch: never the owner's Codex home instead. Its value is the folder's RESOLVED path.
    static let codexTestHome: String? = {
      switch CodexTestHomeFlag.home(in: ProcessInfo.processInfo.arguments, realHomes: everyRealCodexHome) {
      case .success(let testHome): return testHome
      case .failure(let problem): AppModel.stopLaunch(problem.description)
      }
    }()

    /// The test home reaches this process's own environment, so everything that inherits it does too: the login shell
    /// and an rc file's `codex`, and any child the census might miss. From here on, each child's start re-checks the
    /// home (`ChildStartCheck`), a home swapped during the run stopping the run, and a Codex child in a folder whose
    /// project walk reaches a real Codex home is refused, with these words. Nothing without a test home.
    static func installCodexTestHomeCheck() {
      guard let codexTestHome else { return }
      guard let identity = CodexTestHomeFlag.identity(of: codexTestHome) else {
        AppModel.stopLaunch(CodexTestHomeProblem.noFolder(codexTestHome).description)
      }
      setenv("CODEX_HOME", codexTestHome, 1)
      let realHomes = everyRealCodexHome
      let codexExecutablePath = current.codexExecutablePath
      ChildStartCheck.install { executable, workingFolder in
        if let problem = CodexTestHomeFlag.recheck(home: codexTestHome, identity: identity, realHomes: realHomes) {
          AppModel.stopLaunch(problem.description)
        }
        guard CodexTestHomeFlag.isCodex(executable: executable, codexExecutablePath: codexExecutablePath) else { return }
        if let problem = CodexTestHomeFlag.launchRefusal(
          folder: workingFolder, codexHome: codexTestHome, realHomes: realHomes)
        {
          throw ChildStartCheck.Refusal(problem.description)
        }
      }
    }
  #else
    private static let everyRealCodexHome: [String] = []
    static let codexTestHome: String? = nil
  #endif

  /// What every child's environment gets over the login shell's: a Debug test-home run's `CODEX_HOME`, so a `codex`
  /// started inside a Claude pane or typed in a shell pane uses the test home too. Empty in every other run.
  static var pinnedLaunchEnvironment: [String: String] {
    codexTestHome.map { ["CODEX_HOME": $0] } ?? [:]
  }

  static let current = AgentToolchain(
    claudeExecutablePath: AgentToolchainDiscovery.firstExecutable(
      in: candidates("claude", installed: [
        "\(home)/.local/bin/claude",
        "/opt/homebrew/bin/claude",
        "/usr/local/bin/claude",
      ] + nvmCandidates(binaryName: "claude")),
      isExecutable: SessionLauncher.isExecutableProgram),
    claudeConfigDirByWorkspace: AgentToolchainDiscovery.existingHomes(claudeHomes, exists: isDirectory),
    claudeDefaultConfigDir: "\(home)/.claude",
    codexExecutablePath: AgentToolchainDiscovery.firstExecutable(
      in: candidates(
        "codex", installed: ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"] + nvmCandidates(binaryName: "codex")),
      isExecutable: SessionLauncher.isExecutableProgram),
    codexHomeByWorkspace: AgentToolchainDiscovery.existingHomes(codexHomes, exists: isDirectory),
    codexTestHome: codexTestHome, realCodexHomes: everyRealCodexHome)

  // Launch defaults: Settings ▸ Agents (SettingsCore). A launch picker reads them only as its initial
  // state, so changing one never changes a picker that is already open; they are read without
  // observation, so the view that builds a picker never redraws over a default. Never
  // `--dangerously-skip-permissions`: the launched agent prompts for permission in-pane like any other
  // session.

  /// The provider the New Session popover and the Agents… sheet start on.
  @MainActor
  static var defaultProvider: Provider { SettingsStore.shared.launchDefaults.provider }

  /// The model a launch picker takes when it opens on, or switches to, `provider`.
  @MainActor
  static func defaultModel(for provider: Provider) -> String {
    SettingsStore.shared.launchDefaults.model(for: provider)
  }

  /// A launch picker's starting account pick: the seeded account for `defaultProvider`.
  @MainActor
  static var defaultLaunchSelection: LaunchSelectionState {
    LaunchSelectionState(
      provider: defaultProvider, workspace: current.workspaceSelection(for: defaultProvider, keeping: nil))
  }

  // What was found at launch, for Settings ▸ Agents.

  /// One account Corc looks for, and whether its config folder was there at launch.
  struct AccountCheck: Identifiable {
    let subscription: Subscription
    let configHome: String
    let isFound: Bool

    var id: String { subscription.label }
  }

  /// Every account Corc looks for, provider by provider.
  static let accountChecks: [AccountCheck] = Provider.allCases.flatMap { provider in
    let (candidates, found) =
      provider == .claude
      ? (claudeHomes, current.claudeConfigDirByWorkspace) : (codexHomes, current.codexHomeByWorkspace)
    return Workspace.allCases.compactMap { workspace in
      candidates[workspace].map { home in
        AccountCheck(
          subscription: Subscription(provider: provider, workspace: workspace), configHome: home,
          isFound: found[workspace] != nil)
      }
    }
  }

  /// The CLI binary found for `provider` at launch; nil when none was.
  static func executablePath(for provider: Provider) -> String? {
    let path = provider == .claude ? current.claudeExecutablePath : current.codexExecutablePath
    return path.isEmpty ? nil : path
  }

  /// Where a CLI is looked for. A snapshot run (`Snapshot/`) looks only in its own home, where it keeps
  /// stand-ins, so it never finds a real claude or codex.
  private static func candidates(_ binaryName: String, installed: [String]) -> [String] {
    SnapshotMode.isActive ? ["\(home)/.local/bin/\(binaryName)"] : installed
  }

  private static func isDirectory(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  private static func nvmCandidates(binaryName: String) -> [String] {
    let nodeRoot = "\(home)/.nvm/versions/node"
    let versions = (try? fileManager.contentsOfDirectory(atPath: nodeRoot)) ?? []
    return AgentToolchainDiscovery.nvmCandidates(
      nodeVersionDirectories: versions, nvmNodeRoot: nodeRoot, binaryName: binaryName)
  }
}
