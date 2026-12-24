import CommandOSShell
import Darwin
import Foundation
import OrchestrationCore
import PlaybookCore
import SessionAllocation

/// Everything a run needs to start one audit CLI (plan §3.4): the pinned argv, the stripped
/// environment, the copy's launch folder, the prompt for stdin, the time limit, and what the CLI's
/// stream must attest before its first turn.
public struct AuditCommand: Equatable, Sendable {
  /// Between SIGTERM and SIGKILL when the time limit or Stop ends a run (quit: plan PB3 #6).
  public static let killGrace: TimeInterval = 0.5
  /// Stdout kept in the process result. The line stream carries all of it to the attestation and
  /// the agent log, so this is only a diagnostic head.
  public static let keptStdoutLimit = 64 * 1_024
  public static let keptStderrLimit = 16 * 1_024

  public let provider: Provider
  public let executableURL: URL
  public let arguments: [String]
  public let environment: [String: String]
  /// The copy's launch folder (`CreatedWorktree.launchDirectory`).
  public let workingDirectory: URL
  /// Sent on stdin, then EOF — never in argv, where `ps` would show it.
  public let prompt: Data
  public let timeLimit: TimeInterval
  public let attestation: AuditAttestation

  /// The bounded process for this command: the prompt on stdin, then EOF; SIGTERM, then SIGKILL, to
  /// the whole tree at the time limit.
  public var processSpec: BoundedProcessSpec {
    BoundedProcessSpec(
      executableURL: executableURL, arguments: arguments, environment: environment,
      workingDirectory: workingDirectory, standardInput: prompt, inputEnd: .afterInput, timeout: timeLimit,
      killGrace: Self.killGrace, stdoutLimit: Self.keptStdoutLimit, stderrLimit: Self.keptStderrLimit)
  }
}

/// What a CLI's stream must show while the run goes on: each provider's adapter puts its own here,
/// and `AuditAgentRun` builds the stream watcher from it.
public enum AuditAttestation: Equatable, Sendable {
  /// Claude's first stream event must pass `ClaudeInitAttestation` (A2, O3).
  case claudeInit(ClaudeInitExpectation)
  /// Every Codex event and item must be one an audit may show (PP8 #3), and the report is read
  /// from its file (#4).
  case codexEvents(CodexEventExpectation)
}

/// What the run pipeline knows when it builds the command (plan §3.3 steps 3 and 8).
public struct AuditCommandRequest: Sendable {
  public let account: AgentAccount
  /// Claude's own `~/.claude` (`AgentToolchain.claudeDefaultConfigDir`).
  public let defaultClaudeConfigHome: String?
  /// What the installed CLI printed for `--version`.
  public let reportedVersion: String
  /// The resolved model (`PlaybookDefinition.resolvedModel`), never `default`.
  public let model: String
  public let launchDirectory: URL
  public let prompt: Data
  public let timeLimit: TimeInterval
  /// The login environment (`ProcessLaunchEnvironment.baseEnvironment`).
  public let baseEnvironment: [String: String]
  /// The run's tag (`RunProcessTree.environmentTag`), set as `AuditEnvironment.runTagVariable`.
  public let environmentTag: String
  /// Where Codex writes its last message (`--output-last-message`): `<run folder>/agent-report.txt`.
  /// Claude reports in its stream and ignores it.
  public let reportFile: URL?
  /// The copy's root. Codex refuses to start without it: it checks the links in the copy's skills
  /// folders first (PP9 D3). Claude ignores it.
  public let copyFolder: URL?

  public init(
    account: AgentAccount, defaultClaudeConfigHome: String?, reportedVersion: String, model: String,
    launchDirectory: URL, prompt: Data, timeLimit: TimeInterval, baseEnvironment: [String: String],
    environmentTag: String, reportFile: URL? = nil, copyFolder: URL? = nil
  ) {
    self.account = account
    self.defaultClaudeConfigHome = defaultClaudeConfigHome
    self.reportedVersion = reportedVersion
    self.model = model
    self.launchDirectory = launchDirectory
    self.prompt = prompt
    self.timeLimit = timeLimit
    self.baseEnvironment = baseEnvironment
    self.environmentTag = environmentTag
    self.reportFile = reportFile
    self.copyFolder = copyFolder
  }
}

/// Builds the one command a run may start, or says plainly why none may start. Fails closed: an
/// unpinned version, a model that is not a plain name, or a relative path starts nothing.
public enum AuditCommandBuilder {
  /// `realPath`: the launch folder's canonical spelling (symlinks and letter case resolved), which
  /// the init attestation compares with the folder Claude reports; nil when it does not exist.
  public static func make(
    _ request: AuditCommandRequest, directoryExists: (String) -> Bool = AuditCommandBuilder.directoryExists,
    realPath: (String) -> String? = AuditCommandBuilder.realPath
  ) throws(AuditCommandError) -> AuditCommand {
    try adapter(for: request.account.subscription.provider)
      .command(request, directoryExists: directoryExists, realPath: realPath)
  }

  /// The gate (D12): the only way the run gets an adapter that can check a version or build a
  /// command. Codex audits stay off until Chase says yes (§11 Q1) and the fence is proved live.
  static func adapter(for provider: Provider) throws(AuditCommandError) -> any AuditProviderAdapter {
    switch provider {
    case .claude:
      return ClaudeAuditAdapter()
    case .codex:
      return CodexAuditAdapter(try codexGatePass())
    }
  }

  /// The Codex gate itself (D12), the only maker of an `AuditGatePass`: none while
  /// `PlaybookTunables.isCodexAllowed` is false. The audit adapter above and Corc's Codex command
  /// (`CorcCodexFence`, step 6 K1) both get their pass here, so one switch keeps both off.
  static func codexGatePass() throws(AuditCommandError) -> AuditGatePass {
    guard PlaybookTunables.isCodexAllowed else { throw .providerOff(.codex) }
    return AuditGatePass()
  }

  public static func directoryExists(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
  }

  /// `realpath(3)`: on macOS it resolves symlinks (`/tmp` → `/private/tmp`) and the on-disk letter
  /// case, as Claude's own working folder does.
  public static func realPath(_ path: String) -> String? {
    guard let resolved = Darwin.realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }
}

/// Proof that a caller came through the Codex gate (`AuditCommandBuilder.codexGatePass`): only this
/// file can make one, so no other code in the module can make a `CodexAuditAdapter` (review LOW-4) or
/// Corc's Codex command (`CorcCodexCommand`, step 6 K1). Its private
/// stored property is the seal: an initializer in an extension elsewhere must set every stored
/// property itself, and of a type with none it could make a pass (review R1).
struct AuditGatePass: Sendable {
  private let isFromTheGate: Bool

  fileprivate init() {
    isFromTheGate = true
  }
}

/// Why no audit command could be built. `message` is what the run record and the row show.
public enum AuditCommandError: Error, Equatable, Sendable {
  case providerOff(Provider)
  case unreadableVersion(String)
  case versionNotPinned(Provider, String)
  case invalidModel(String)
  case executableNotAbsolute(String)
  case launchDirectoryNotAbsolute(String)
  case launchDirectoryMissing(String)
  case configHomeMissing(String)
  case homeMissing
  case emptyPrompt
  case invalidTimeLimit
  /// A path with a character the CLI's settings cannot carry (a control character).
  case unusablePath(String)
  /// Codex's report file: none, not absolute, or its run folder is missing.
  case reportFileNotUsable(String)
  /// The copy's folder has a character Codex's read fence may read as a pattern.
  case patternCharacterInPath(String)
  /// A Codex request that does not name its copy (PP9 D3: the skills check needs it).
  case copyFolderMissing
  /// The launch folder resolves outside the copy.
  case launchDirectoryOutsideCopy(String)
  /// A link under a `.codex` or `.agents` folder of the copy points outside it, or nowhere (PP9 D3).
  case skillLinkLeavesCopy(String)
  /// A folder the skills check could not read (fail closed).
  case skillLinksUnchecked(String)
  /// A Codex version with no locked tool list (R29): it may not run an audit.
  case toolListNotLocked(String)
  /// The version's locked tool list is missing from the app, or is not the file that was pinned.
  case toolListUnreadable(String)
  /// The model is not in the version's locked tool list, or is there without the lock.
  case modelNotInToolList(String, String)

  public var message: String {
    switch self {
    case .providerOff(let provider): "\(provider.rawValue) audits are off"
    case .unreadableVersion(let text): "could not read the CLI's version (\(text.prefix(80)))"
    case .versionNotPinned(let provider, let version):
      "Corc has not verified \(provider.rawValue) \(version) for audits"
    case .invalidModel(let model): "`\(model.prefix(80))` is not a model name an audit can use"
    case .executableNotAbsolute(let path): "the CLI path is not absolute (\(path.prefix(200)))"
    case .launchDirectoryNotAbsolute(let path): "the copy's folder is not absolute (\(path.prefix(200)))"
    case .launchDirectoryMissing(let path): "the copy's folder does not exist (\(path.prefix(200)))"
    case .configHomeMissing(let path): "the account's config folder does not exist (\(path.prefix(200)))"
    case .homeMissing: "HOME is not set, so the CLI cannot find its sign-in"
    case .emptyPrompt: "the audit prompt is empty"
    case .invalidTimeLimit: "the time limit is not a positive number of seconds"
    case .unusablePath(let path): "a folder's name has a character Corc cannot pass to the CLI (\(path.prefix(200)))"
    case .reportFileNotUsable(let path): "the run folder for the agent's report is not usable (\(path.prefix(200)))"
    case .patternCharacterInPath(let path):
      "the copy's folder has a character ([ ] * ? { }) Codex may read as a pattern, so its read fence can't be trusted (\(path.prefix(200)))"
    case .copyFolderMissing: "the audit was not told which copy it runs in, so Codex could not check it"
    case .launchDirectoryOutsideCopy(let path): "the copy's start folder resolves outside the copy (\(path.prefix(200)))"
    case .skillLinkLeavesCopy(let path):
      "the copy has a link in a .codex or .agents folder that points outside the copy (\(path.prefix(200))), so Codex could read a skill from outside it"
    case .skillLinksUnchecked(let path):
      "Corc could not check the copy's .codex and .agents folders for links (\(path.prefix(200)))"
    case .toolListNotLocked(let version): "Codex \(version) has no locked tool list yet"
    case .toolListUnreadable(let version):
      "Corc could not read its locked tool list for Codex \(version), so the audit did not start"
    case .modelNotInToolList(let model, let version):
      "`\(model.prefix(80))` is not in the locked tool list for Codex \(version), so the audit did not start"
    }
  }
}
