import CommandOSShell
import Darwin
import Foundation

/// Where MV2's headless mode prints: standard output for its lines, standard error for a refusal.
public protocol ProjectMoveOutput: Sendable {
  func say(_ line: String)
  func refuse(_ line: String)
}

/// The process's own standard output and error, written at once (no buffer), so the first line is first and
/// the two streams keep their order in one file. A closed reader never stops the run: the mode ignores
/// SIGPIPE, and a write that fails is dropped.
public struct ProjectMoveStandardOutput: ProjectMoveOutput {
  public init() {}

  public func say(_ line: String) { Self.write(line, to: STDOUT_FILENO) }
  public func refuse(_ line: String) { Self.write(line, to: STDERR_FILENO) }

  private static func write(_ line: String, to descriptor: Int32) {
    let bytes = Array((line + "\n").utf8)
    var offset = 0
    while offset < bytes.count {
      let written = bytes.withUnsafeBufferPointer { Darwin.write(descriptor, $0.baseAddress! + offset, bytes.count - offset) }
      if written < 0, errno == EINTR { continue }
      guard written > 0 else { return }
      offset += written
    }
  }
}

/// MV2's headless mode (README, "MV2's contract"): the App's glue gives it the build's kind, the folder the
/// data folder is in, the app's defaults domain and the App's own defaults keys, and runs it on the launch
/// arguments. It prints `ProjectMoveHeadless.firstLine` first, then: the arguments, the data folder
/// (`ProjectMoveDataFolder`), the defaults part from the domain, and the dry run (it saves the plan) or the saved
/// plan's `--go` (it writes the record of the run, and the defaults through the domain). Before the dry run and
/// before a `--go`'s first change, it refuses settings it leaves that would fail `--go`'s last check. A Debug
/// build never touches the real apps' defaults domains. Each refusal before the core's run changes nothing and
/// writes no record.
public struct ProjectMoveHeadlessRun: Sendable {
  public enum ExitCode {
    /// Done, already done, nothing to change, or the dry run saved its plan.
    public static let done: Int32 = 0
    /// Refused, or stopped part way (its record says how far it got): the words say which.
    public static let refused: Int32 = 1
    /// The arguments are not the mode's.
    public static let usage: Int32 = 64
  }

  /// What a Ctrl-C, a closed terminal or a TERM sends: ignored for the whole run, so no step stops midway.
  public static let stopSignals: [Int32] = [SIGINT, SIGHUP, SIGTERM]

  /// Ignores the stop signals, and SIGPIPE (a closed reader). The glue calls it before anything else.
  public static func ignoreStopSignals() {
    for signalNumber in stopSignals + [SIGPIPE] { signal(signalNumber, SIG_IGN) }
  }

  /// The defaults domains of the real apps, Release and Debug (RN2's `DataFolderOtherApp.bundleIdentifiers`): a
  /// Debug build refuses them before it reads anything.
  public static let realAppDomains = DataFolderOtherApp.bundleIdentifiers

  public let isDebugBuild: Bool
  /// The Application Support folder the data folder is in (`CommandOSDataFolder.standardApplicationSupport`).
  public let applicationSupport: URL
  /// The app's own defaults domain, its bundle id; nil when it has none (the mode then refuses).
  public let defaultsDomain: String?
  public let defaultsKeys: [ProjectMoveAppDefault]
  /// The domains a Debug build refuses: `realAppDomains`, or a test's own, compared ignoring case.
  public let fencedDomains: Set<String>
  /// Whether a Debug build also refuses a domain that holds "/" (a plist path, not a bundle id). Only a test turns
  /// it off, to run on its own suite.
  public let refusesPathDomains: Bool
  public let identity: any RepositoryIdentityReading
  public let output: any ProjectMoveOutput

  public init(
    isDebugBuild: Bool, applicationSupport: URL, defaultsDomain: String?, defaultsKeys: [ProjectMoveAppDefault],
    fencedDomains: Set<String> = ProjectMoveHeadlessRun.realAppDomains, refusesPathDomains: Bool = true,
    identity: any RepositoryIdentityReading = GitRepositoryIdentity(),
    output: any ProjectMoveOutput = ProjectMoveStandardOutput()
  ) {
    self.isDebugBuild = isDebugBuild
    self.applicationSupport = applicationSupport
    self.defaultsDomain = defaultsDomain
    self.defaultsKeys = defaultsKeys
    self.fencedDomains = fencedDomains
    self.refusesPathDomains = refusesPathDomains
    self.identity = identity
    self.output = output
  }

  /// Runs the mode for `arguments` (the first is the executable) and returns its exit status.
  public func run(_ arguments: [String]) async -> Int32 {
    output.say(ProjectMoveHeadless.firstLine)
    let request: ProjectMoveRequest
    switch ProjectMoveLaunch.parse(arguments: arguments) {
    case .run(let asked): request = asked
    case .invalid(let reason): return refused(ExitCode.usage, [reason, ProjectMoveLaunch.usage])
    case .notThisMode: return refused(ExitCode.usage, [ProjectMoveLaunch.usage])
    }
    if isDebugBuild, let defaultsDomain, isFenced(defaultsDomain) {
      return refused(ExitCode.refused, ["A Debug build re-keys only a test copy with its own bundle id, never \(defaultsDomain)."])
    }
    let dataFolder: URL
    switch ProjectMoveDataFolder.resolve(
      isDebugBuild: isDebugBuild, override: request.dataFolderOverride, applicationSupport: applicationSupport)
    {
    case .success(let folder): dataFolder = folder
    case .failure(let problem): return refused(ExitCode.refused, [problem.description])
    }
    guard let defaultsDomain, !defaultsDomain.isEmpty else {
      return refused(ExitCode.refused, ["Corc the Cyborg has no bundle identifier, so its settings can't be found."])
    }
    let domain = ProjectMoveDefaultsDomain(name: defaultsDomain, keys: defaultsKeys)
    let sources = ProjectMoveSources(dataFolder: dataFolder)
    switch request.action {
    case .dryRun(let planFile): return await dryRun(request, planFile: planFile, sources: sources, domain: domain)
    case .go(let planFile): return await go(request, planFile: planFile, sources: sources, domain: domain)
    }
  }

  /// A Debug build's fence: a real app's domain in any case (a defaults domain ignores case: one plist serves
  /// both spellings), or a plist path.
  func isFenced(_ domain: String) -> Bool {
    (refusesPathDomains && domain.contains("/"))
      || fencedDomains.contains { $0.caseInsensitiveCompare(domain) == .orderedSame }
  }

  /// The dry run, then its look ahead at `--go`'s last check with the plan's old keys (as `--go` has them). A
  /// refusal takes back the plan file this run just saved, so nothing is changed.
  private func dryRun(
    _ request: ProjectMoveRequest, planFile: URL, sources: ProjectMoveSources, domain: ProjectMoveDefaultsDomain
  ) async -> Int32 {
    do throws(ProjectMoveError) {
      let move = try ProjectMove(oldRoot: request.oldRoot, newRoot: request.newRoot)
      let run = ProjectMoveRun(sources: sources, identity: identity)
      let saved = try await run.dryRun(move, defaults: domain.plan(move), savingTo: planFile)
      if !saved.plan.isEmpty,
        let lines = settingsRefusal(move, domain: domain, oldKeys: saved.plan.oldKeys, then: ProjectMoveWords.dryRunAgain)
      {
        guard unlink(planFile.path) == 0 else {
          return refused(ExitCode.refused, lines + ["The saved plan \(planFile.path) could not be removed: delete it."])
        }
        return refused(ExitCode.refused, lines)
      }
      ProjectMoveWords.dryRun(saved, dataFolder: sources.dataFolder, planFile: planFile).forEach(output.say)
      return ExitCode.done
    } catch {
      output.refuse(error.description)
      return ExitCode.refused
    }
  }

  /// The saved plan's run. Its first run (no record of the plan, none of another plan stopped part way, and
  /// something to change) refuses settings that would fail its last check, before any change. When that check
  /// stops a run, the words name the settings.
  private func go(
    _ request: ProjectMoveRequest, planFile: URL, sources: ProjectMoveSources, domain: ProjectMoveDefaultsDomain
  ) async -> Int32 {
    var stopped: (move: ProjectMove, saved: SavedProjectMovePlan)?
    do throws(ProjectMoveError) {
      let move = try ProjectMove(oldRoot: request.oldRoot, newRoot: request.newRoot)
      let saved = try SavedProjectMovePlan.read(from: planFile)
      guard saved.plan.move == move else { throw .planFileUnreadable(planFile.path, "it was made for other folders") }
      let records = try ProjectMoveRecords.read(sources)
      let isFirstRun = records.done(of: saved) == nil && records.unfinished(of: saved) == nil
        && records.unfinished(notOf: saved) == nil
      if isFirstRun, !saved.plan.isEmpty,
        let lines = settingsRefusal(move, domain: domain, oldKeys: saved.plan.oldKeys, then: ProjectMoveWords.goAgain)
      {
        return refused(ExitCode.refused, lines)
      }
      stopped = (move, saved)
      let run = ProjectMoveRun(sources: sources, identity: identity)
      let outcome = try await run.go(savedPlanAt: planFile, defaults: domain.plan(move), defaultsWriter: domain)
      ProjectMoveWords.outcome(outcome, plan: saved.plan).forEach(output.say)
      return ExitCode.done
    } catch {
      output.refuse(error.description)
      if case .residueFound = error, let stopped,
        let keys = try? domain.keysNamingOldFolders(stopped.move, after: [], oldKeys: stopped.saved.plan.oldKeys),
        !keys.isEmpty
      {
        ProjectMoveWords.settingsNamingOldFolders(
          domain: domain.name, keys: keys, owned: domain.ownedKeys, then: ProjectMoveWords.goAgain)
          .forEach(output.refuse)
      }
      return ExitCode.refused
    }
  }

  /// The look ahead at `--go`'s last check: a setting the re-key does not change that names an old folder would
  /// fail the residue scan once the folders moved. Nil when there is none.
  private func settingsRefusal(
    _ move: ProjectMove, domain: ProjectMoveDefaultsDomain, oldKeys: [ProjectMoveOldKey], then: String
  ) -> [String]? {
    do {
      let keys = try domain.keysNamingOldFolders(move, after: domain.plan(move).changes, oldKeys: oldKeys)
      guard !keys.isEmpty else { return nil }
      return ProjectMoveWords.settingsNamingOldFolders(domain: domain.name, keys: keys, owned: domain.ownedKeys, then: then)
    } catch {
      return ["The settings of Corc the Cyborg can't be checked: \(error)"]
    }
  }

  private func refused(_ code: Int32, _ lines: [String]) -> Int32 {
    for line in lines + [ProjectMoveWords.nothingChanged] { output.refuse(line) }
    return code
  }
}
