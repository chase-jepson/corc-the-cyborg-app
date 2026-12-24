import CommandOSShell
import Foundation

/// Corc's typed-question Codex command (step 6 K1; plan §4.5 "Codex leg", MUST-1), the one public seam
/// from Corc's answer core (`CorcAnswerCore`) into the audit fence. It builds Corc's command ONLY, and
/// through the audit's own code paths, never copies of them:
///
/// - the argv is `CodexAuditCommand.fencedArguments` (the fixed `-c` keys, the 28 `--disable` flags,
///   the deny-most file profile, `--ephemeral`, `--ignore-user-config`, `--ignore-rules`,
///   `project_doc_max_bytes=0`), plus Corc's additions in P0's order (`--skip-git-repo-check`, low
///   effort, `analytics.enabled=false`; `docs/evidence/corc-headless-probe-2026-10-26.md`);
/// - the launch folder, its skills-link check (`CodexSkillLinks`), the report file, the stripped
///   environment, the `$` transform (`mentionBreak`) and the process rules are
///   `CodexAuditCommand.fencedLaunch`, with the work folder as both the launch folder and the copy;
/// - the tool list is Corc's own (`CorcAnswerCore`'s `CorcCodexToolList`), checked here by the same
///   lock check as an audit list (`CodexToolList.checkedCatalog`) and for the exact running version.
///   This file never reads an audit list; it only refuses an audit pin's SHA-256.
///
/// It cannot be built while Codex is off: `make` takes its pass from the audit's own gate
/// (`AuditCommandBuilder.codexGatePass`, the Playbooks Codex switch), and a `CorcCodexCommand` cannot
/// exist without that pass. Nothing here returns an audit command, an audit adapter or an audit tool
/// list, and a Corc catalog with an audit pin's SHA-256 is refused. The public surface is SPI
/// (`CorcAnswer`): only CorcAnswerCore imports it, never the App.
@_spi(CorcAnswer)
public enum CorcCodexFence {
  /// Codex's cheapest listed slug (plan §4.5; bare `luna` is refused). Corc asks no other model.
  public static let model = "gpt-6-luna"
  /// After `--ignore-rules`, as P0 ran it: Corc's work folder is no git repository.
  static let addedFlags = ["--skip-git-repo-check"]
  /// After the tool list, as P0 ran them: low effort, and no analytics connection (P0 X10, X19).
  static let addedSettings = [#"model_reasoning_effort="low""#, "analytics.enabled=false"]
  /// Git looks for no repository above the work folder's own parent (`<data folder>/corc`; review
  /// MUST-1): Codex's project root and git context stay Corc's.
  static let gitCeilingVariable = "GIT_CEILING_DIRECTORIES"
  /// The report Corc keeps: an answer is a few lines, so a longer one is no report (the watcher's rule).
  static let reportLimit = 64 * 1_024
  static let keptStdoutLimit = 64 * 1_024
  static let keptStderrLimit = 16 * 1_024

  /// Whether the gate lets Corc's Codex command be built now.
  public static var isOpen: Bool { (try? AuditCommandBuilder.codexGatePass()) != nil }

  /// Corc's command, or why none may start. The gate comes first, so a closed gate reads nothing.
  public static func make(_ request: CorcCodexRequest) throws(AuditCommandError) -> CorcCodexCommand {
    let pass = try AuditCommandBuilder.codexGatePass()
    return CorcCodexCommand(parts: try parts(request), pass: pass)
  }

  /// Everything but the pass, in the audit's order: the CLI path, the list, then the shared fence,
  /// checked on the disk (`realpath`, the work folder's skills links).
  static func parts(_ request: CorcCodexRequest) throws(AuditCommandError) -> CorcCodexParts {
    let executable = try CodexAuditCommand.absoluteExecutable(request.executablePath)
    let catalog = try catalogPath(request)
    guard request.killGrace > 0, request.killGrace.isFinite, request.outputLimit > 0 else { throw .invalidTimeLimit }
    let launch = try CodexAuditCommand.fencedLaunch(
      CodexAuditCommand.FenceRequest(
        launchDirectory: request.workFolder, copyFolder: request.workFolder, reportFile: request.reportFile,
        timeLimit: request.timeLimit, prompt: request.prompt, codexHome: request.codexHome,
        baseEnvironment: request.baseEnvironment, runTag: nil),
      directoryExists: AuditCommandBuilder.directoryExists, realPath: AuditCommandBuilder.realPath,
      skillLinks: { CodexSkillLinks.problem(copy: $0) })
    let arguments = CodexAuditCommand.fencedArguments(
      model: model, launchDirectory: launch.workingDirectory, reportFile: launch.reportFile.path, toolList: catalog,
      addedFlags: addedFlags, addedSettings: addedSettings)
    let ceiling = (launch.workingDirectory as NSString).deletingLastPathComponent
    return CorcCodexParts(
      executableURL: executable, arguments: arguments,
      environment: launch.environment.merging([gitCeilingVariable: ceiling]) { _, set in set }, launch: launch,
      timeLimit: request.timeLimit, killGrace: request.killGrace, outputLimit: request.outputLimit)
  }

  /// The Corc list's path: for the exact version the CLI printed, never an audit pin's file, locked for
  /// `model`, the file the caller pinned byte for byte.
  private static func catalogPath(_ request: CorcCodexRequest) throws(AuditCommandError) -> String {
    let running = try CodexAuditCommand.reportedVersion(request.reportedVersion)
    guard running == request.catalog.version else { throw .toolListNotLocked(running.description) }
    // An audit pin never enables Corc (plan §4.5): its SHA-256 is no Corc list's, whatever the caller says.
    guard !CodexToolList.isAuditPin(sha256: request.catalog.sha256) else {
      throw .toolListNotLocked(running.description)
    }
    if let problem = AuditModelName.problem(model) { throw problem }
    let file = try CodexToolList.checkedCatalog(
      request.catalog.file, sha256: request.catalog.sha256, model: model, version: running)
    guard file.isFileURL, file.path.hasPrefix("/"), !CodexAuditCommand.hasControlCharacter(file.path) else {
      throw .unusablePath(file.path)
    }
    return file.path
  }

  /// Runs the command once: the prompt on stdin, then EOF; SIGTERM, the grace, then the SIGKILL sweep
  /// at the time limit or on `control.stop()`. Watched by the audit's event rules
  /// (`CodexStreamWatcher`), Corc's stricter rules (`CorcCodexViolation`) and the audit's process
  /// rules (`AuditProcessWatch`: the working folder at spawn, banned executables in the tree).
  public static func run(
    _ command: CorcCodexCommand, control: BoundedProcessControl, process: BoundedProcess = BoundedProcess()
  ) async -> CorcCodexOutcome {
    await run(command.parts, control: control, process: process, inspector: .live)
  }

  static func run(
    _ parts: CorcCodexParts, control: BoundedProcessControl, process: BoundedProcess, inspector: ProcessInspector
  ) async -> CorcCodexOutcome {
    let watch = CorcCodexStreamWatch(
      codex: CodexStreamWatcher(
        expectation: CodexEventExpectation(reportFile: parts.launch.reportFile, processRules: parts.launch.processRules),
        reportLimit: reportLimit),
      outputLimit: parts.outputLimit)
    let processes = AuditProcessWatch(
      rules: parts.launch.processRules, kill: { control.kill() }, inspector: inspector,
      recheckInterval: AuditProcessWatch.recheckInterval)
    let hooks = BoundedProcessHooks(
      didStart: { processes.started($0) }, didReadLine: { watch.receive($0) },
      didRecordDescendants: { processes.recorded($0) })
    let result = await process.run(parts.processSpec, control: control, hooks: hooks)
    processes.finish()
    // A process-rule kill comes first: the stream may then show the cut-off output.
    return CorcCodexOutcome(
      identity: result.identity, termination: result.termination, stop: result.stop,
      violation: processes.violation ?? watch.violation, reply: watch.finalResult())
  }
}

/// A Corc list the caller has pinned (`CorcAnswerCore`'s `CorcCodexToolList`): its exact Codex
/// version, the file, and the file's SHA-256.
@_spi(CorcAnswer)
public struct CorcCodexCatalog: Equatable, Sendable {
  public let version: AuditCLIVersion
  public let file: URL
  public let sha256: String

  public init(version: AuditCLIVersion, file: URL, sha256: String) {
    self.version = version
    self.file = file
    self.sha256 = sha256
  }
}

/// What Corc's answer core knows when it asks for the command.
@_spi(CorcAnswer)
public struct CorcCodexRequest: Sendable {
  /// The account's `codex` binary (absolute).
  public let executablePath: String
  /// The account's `CODEX_HOME` (always set, as for a Codex pane).
  public let codexHome: String
  /// What `codex --version` printed: `codex-cli x.y.z`.
  public let reportedVersion: String
  public let catalog: CorcCodexCatalog
  /// Corc's empty work folder: Codex's working folder and the read fence's one folder.
  public let workFolder: URL
  /// `--output-last-message`'s file, outside the work folder; its folder must exist.
  public let reportFile: URL
  /// Corc's rules, grounding and question; the `$` transform is applied here.
  public let prompt: Data
  public let timeLimit: TimeInterval
  /// Between SIGTERM and SIGKILL when the call is stopped.
  public let killGrace: TimeInterval
  /// All the stdout a call may print; more is a kill.
  public let outputLimit: Int
  /// The login environment (`ProcessLaunchEnvironment.baseEnvironment`), stripped as an audit's is.
  public let baseEnvironment: [String: String]

  public init(
    executablePath: String, codexHome: String, reportedVersion: String, catalog: CorcCodexCatalog, workFolder: URL,
    reportFile: URL, prompt: Data, timeLimit: TimeInterval, killGrace: TimeInterval, outputLimit: Int,
    baseEnvironment: [String: String]
  ) {
    self.executablePath = executablePath
    self.codexHome = codexHome
    self.reportedVersion = reportedVersion
    self.catalog = catalog
    self.workFolder = workFolder
    self.reportFile = reportFile
    self.prompt = prompt
    self.timeLimit = timeLimit
    self.killGrace = killGrace
    self.outputLimit = outputLimit
    self.baseEnvironment = baseEnvironment
  }
}

/// Corc's Codex command, built only by `CorcCodexFence.make`. It holds the gate's pass, so no code
/// can make one while Codex is off; it holds no audit command and opens nothing but `run`.
@_spi(CorcAnswer)
public struct CorcCodexCommand: Sendable {
  let parts: CorcCodexParts
  private let pass: AuditGatePass

  init(parts: CorcCodexParts, pass: AuditGatePass) {
    self.parts = parts
    self.pass = pass
  }
}

/// The checked parts of Corc's command.
struct CorcCodexParts: Equatable, Sendable {
  let executableURL: URL
  let arguments: [String]
  /// The shared launch's environment plus the git ceiling.
  let environment: [String: String]
  let launch: CodexAuditCommand.FencedLaunch
  let timeLimit: TimeInterval
  let killGrace: TimeInterval
  let outputLimit: Int

  var processSpec: BoundedProcessSpec {
    BoundedProcessSpec(
      executableURL: executableURL, arguments: arguments, environment: environment,
      workingDirectory: launch.workingFolder, standardInput: launch.prompt, inputEnd: .afterInput, timeout: timeLimit,
      killGrace: killGrace, stdoutLimit: CorcCodexFence.keptStdoutLimit, stderrLimit: CorcCodexFence.keptStderrLimit)
  }
}

/// How one call ended.
@_spi(CorcAnswer)
public struct CorcCodexOutcome: Sendable {
  public let identity: ProcessStartIdentity?
  /// nil when the CLI never started.
  public let termination: BoundedProcessTermination?
  /// Why the runner signalled a CLI that still ran; nil when it ended on its own.
  public let stop: BoundedProcessStop?
  /// What stopped it: an audit rule (`CodexStreamViolation`, `AuditProcessViolation`) or Corc's own
  /// (`CorcCodexViolation`); nil when nothing broke a rule.
  public let violation: (any AuditViolation)?
  /// What Codex reported (`--output-last-message`, else its last `agent_message`); nil when no turn ended.
  public let reply: AuditRunResult?
}

/// Corc's rules on top of the audit's.
@_spi(CorcAnswer)
public enum CorcCodexViolation: Equatable, Sendable, AuditViolation {
  /// A shell item (`command_execution`): an answer needs no tool (plan §4.5). P0 X6/X15: the line comes
  /// after the sandboxed command started, so the empty work folder and the read fence are the real guard;
  /// this kill stops the next command and the answer.
  case shellItem
  /// More stdout than a call may print.
  case outputTooLong

  public var isFenceBreach: Bool { self == .shellItem }

  public var message: String {
    switch self {
    case .shellItem: "Codex ran a shell command, which an answer never needs"
    case .outputTooLong: "Codex printed more than an answer can be"
    }
  }
}

/// The audit's Codex watcher, with Corc's rules after it on every line: a stdout budget, then any
/// shell item kills. The first violation of either is kept.
final class CorcCodexStreamWatch: @unchecked Sendable {
  private let codex: CodexStreamWatcher
  private let outputLimit: Int
  private let lock = NSLock()
  private var seenBytes = 0
  private var first: (any AuditViolation)?

  init(codex: CodexStreamWatcher, outputLimit: Int) {
    self.codex = codex
    self.outputLimit = outputLimit
  }

  var violation: (any AuditViolation)? { lock.withLock { first } }

  func receive(_ line: Data) -> BoundedProcessDecision {
    let isOver = lock.withLock { () -> Bool in
      seenBytes += line.count + 1
      return seenBytes > outputLimit
    }
    if isOver { return stop(CorcCodexViolation.outputTooLong) }
    if codex.receive(line) == .kill { return stop(codex.violation) }
    if Self.isShellItem(line) { return stop(CorcCodexViolation.shellItem) }
    return lock.withLock { first == nil } ? .proceed : .kill
  }

  /// What Codex reported, read once after the CLI ended.
  func finalResult() -> AuditRunResult? { codex.finalResult() }

  private func stop(_ violation: (any AuditViolation)?) -> BoundedProcessDecision {
    lock.withLock {
      if first == nil { first = violation }
    }
    return .kill
  }

  /// An item event whose item is a `command_execution`. The audit watcher has already passed the
  /// line, so it is a JSON object of a known event type.
  static func isShellItem(_ line: Data) -> Bool {
    guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
      let type = event["type"] as? String, CodexStreamWatcher.itemEvents.contains(type),
      let item = event["item"] as? [String: Any]
    else { return false }
    return item["type"] as? String == shellItemType
  }

  static let shellItemType = "command_execution"
}
