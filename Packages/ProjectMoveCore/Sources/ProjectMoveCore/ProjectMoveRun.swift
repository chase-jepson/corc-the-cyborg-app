import AgentStateCore
import Foundation

/// The App's part of a move it does not make itself (MV2's glue): it writes the planned defaults changes
/// and returns the domain's `defaults export` text afterwards, for the residue scan. Writing the same
/// changes again sets the same values: a run that goes on from a stopped one writes them again.
public protocol ProjectMoveDefaultsWriting: Sendable {
  func write(_ changes: [ProjectMoveDefaultsChange]) throws -> String
}

/// What one `--go` did.
public enum ProjectMoveOutcome: Equatable, Sendable {
  /// Every change made and recorded (in this run, or in a stopped one this run went on from); the residue
  /// scan found nothing that fails.
  case done(record: URL, residue: ProjectMoveResidueReport)
  /// The saved plan was empty: nothing old is stored. Nothing was written.
  case nothingToChange
  /// A record says this plan already ran to the end, and nothing old is stored now. Nothing was written.
  case alreadyDone(record: URL)
}

/// The dry run and `--go` (plan §4.12, MV1 #4). The dry run changes nothing but the plan file it saves.
/// `--go` holds the app's locks, then reads the records of earlier runs:
/// - a done record of this plan: nothing to do;
/// - a record of this plan that did not end (a stop, a kill): it goes on from it, against the SAVED plan
///   and that record, never a plan made again from a half-moved store; each step is checked first and
///   skipped when done (`ProjectMoveSteps`);
/// - a record of another plan that did not end: refused, that run first;
/// - none: the first run. It recomputes the plan (carrying the dry run's message keys) and refuses a
///   different hash, checks the folders and the new keys, then backs up, moves, rewrites and records each
///   step, and ends with the residue scan.
public struct ProjectMoveRun: Sendable {
  public let sources: ProjectMoveSources
  public let identity: any RepositoryIdentityReading
  public let now: @Sendable () -> Date
  /// Called after each recorded step (tests only: a stop part way).
  let afterStep: @Sendable (String) throws(ProjectMoveError) -> Void

  public init(
    sources: ProjectMoveSources, identity: any RepositoryIdentityReading = GitRepositoryIdentity(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.init(sources: sources, identity: identity, now: now, afterStep: { _ in })
  }

  init(
    sources: ProjectMoveSources, identity: any RepositoryIdentityReading, now: @escaping @Sendable () -> Date,
    afterStep: @escaping @Sendable (String) throws(ProjectMoveError) -> Void
  ) {
    self.sources = sources
    self.identity = identity
    self.now = now
    self.afterStep = afterStep
  }

  /// Checks the app is quit, no earlier run stopped part way, and the old folder is there (and the new one
  /// is not), computes the plan and saves it with its SHA-256 to `planFile` (a new file).
  @discardableResult
  public func dryRun(
    _ move: ProjectMove, defaults: ProjectMoveDefaults = .none, savingTo planFile: URL
  ) async throws(ProjectMoveError) -> SavedProjectMovePlan {
    try ProjectMoveLocks.checkFree(sources)
    if let stopped = try ProjectMoveRecords.read(sources).unfinished(notOf: nil) {
      throw .unfinishedRun(stopped.file.path, stopped.record.planFile)
    }
    let old = URL(fileURLWithPath: move.oldRoot, isDirectory: true)
    guard ProjectMoveFiles.isFolder(old) else { throw .oldFolderMissing(move.oldRoot) }
    for (_, new) in move.rootPairs where ProjectMoveFiles.exists(URL(fileURLWithPath: new)) {
      throw .newFolderAlreadyThere(new)
    }
    let commits = try await identity.rootCommits(of: old)
    let plan = try ProjectMovePlanner.plan(move, sources: sources, defaults: defaults)
    try ProjectMoveLocks.checkLedgersFree(sources, messageKeys: plan.messageKeysToMove)
    let saved = SavedProjectMovePlan(plan: plan, repositoryRootCommits: commits)
    try saved.write(to: planFile)
    return saved
  }

  /// Runs a saved plan once the code folder has moved, or goes on with one that stopped part way.
  /// `defaults` must be what the App's glue computed for the dry run; `defaultsWriter` makes its changes.
  public func go(
    savedPlanAt planFile: URL, defaults: ProjectMoveDefaults = .none,
    defaultsWriter: (any ProjectMoveDefaultsWriting)? = nil
  ) async throws(ProjectMoveError) -> ProjectMoveOutcome {
    let saved = try SavedProjectMovePlan.read(from: planFile)
    let move = try ProjectMove(oldRoot: saved.plan.move.oldRoot, newRoot: saved.plan.move.newRoot)
    let hold = try ProjectMoveLocks.take(sources)
    defer { hold.release() }
    let records = try ProjectMoveRecords.read(sources)
    if let done = records.done(of: saved) {
      let now = try ProjectMovePlanner.plan(move, sources: sources, defaults: defaults, carrying: saved.plan.messageKeys)
      guard now.isEmpty else { throw .oldStateBack(done.file.path) }
      return .alreadyDone(record: done.file)
    }
    if let stopped = records.unfinished(of: saved) {
      guard move == saved.plan.move else { throw .planFileUnreadable(planFile.path, "it was made for other folders") }
      try await checkFolders(move, saved: saved)
      try checkWriter(saved.plan, defaultsWriter)
      try ProjectMoveLocks.checkLedgersFree(sources, messageKeys: saved.plan.messageKeysToMove + saved.plan.messageKeysMovedTo)
      let record = ProjectMoveRecordWriter(resuming: stopped)
      try record.add("resume", "", ProjectMoveFiles.stamp(now()))
      return try run(saved.plan, move, stamp: stopped.record.stamp, record: record, hold: hold, isResuming: true, defaultsWriter)
    }
    if let other = records.unfinished(notOf: saved) { throw .unfinishedRun(other.file.path, other.record.planFile) }
    let current = try ProjectMovePlanner.plan(move, sources: sources, defaults: defaults, carrying: saved.plan.messageKeys)
    guard current.sha256 == saved.sha256 else { throw .planChanged }
    guard !current.isEmpty else { return .nothingToChange }
    try checkWriter(current, defaultsWriter)
    try await checkFolders(move, saved: saved)
    try checkNewKeys(current, move)
    try ProjectMoveLocks.checkLedgersFree(sources, messageKeys: current.messageKeysToMove)
    let stamp = ProjectMoveFiles.stamp(now())
    let record = try ProjectMoveRecordWriter(sources: sources, plan: saved, planFile: planFile, stamp: stamp)
    return try run(current, move, stamp: stamp, record: record, hold: hold, isResuming: false, defaultsWriter)
  }

  /// The steps, the defaults and the residue scan, recorded; a stop ends the record as failed (a kill
  /// leaves it running), and the next `--go` goes on from it.
  private func run(
    _ plan: ProjectMovePlan, _ move: ProjectMove, stamp: String, record: ProjectMoveRecordWriter,
    hold: ProjectMoveLocks.Hold, isResuming: Bool, _ defaultsWriter: (any ProjectMoveDefaultsWriting)?
  ) throws(ProjectMoveError) -> ProjectMoveOutcome {
    do throws(ProjectMoveError) {
      try ProjectMoveSteps(
        sources: sources, plan: plan, stamp: stamp, record: record, hold: hold, isResuming: isResuming,
        afterStep: afterStep
      ).run()
      let export = try writeDefaults(plan.defaults, writer: defaultsWriter, record: record)
      let residue = ProjectMoveResidue.scan(sources, move: move, oldKeys: plan.oldKeys, defaultsExport: export)
      guard residue.isClean else { throw .residueFound(residue.problems) }
      try record.end(.done)
      return .done(record: record.file, residue: residue)
    } catch {
      try? record.end(.failed, failure: error.description)
      throw error
    }
  }

  private func checkWriter(_ plan: ProjectMovePlan, _ writer: (any ProjectMoveDefaultsWriting)?) throws(ProjectMoveError) {
    guard plan.defaults.isEmpty || writer != nil else {
      throw .defaultsFailed("no writer for \(plan.defaults.count) planned change(s)")
    }
  }

  /// The execution state (after the hash check): every old folder gone, the new one there, and the same
  /// repository by its root commits.
  private func checkFolders(_ move: ProjectMove, saved: SavedProjectMovePlan) async throws(ProjectMoveError) {
    for (old, _) in move.rootPairs where ProjectMoveFiles.exists(URL(fileURLWithPath: old)) {
      throw .oldFolderStillThere(old)
    }
    let new = URL(fileURLWithPath: move.newRoot, isDirectory: true)
    guard ProjectMoveFiles.isFolder(new) else { throw .newFolderMissing(move.newRoot) }
    guard try await identity.rootCommits(of: new) == saved.repositoryRootCommits else {
      throw .differentRepository(move.newRoot)
    }
  }

  /// Each message folder that moves lands on the key the messaging service will make for its project, now
  /// that the new folder is there (the owner's `ProjectKey`, not the dry run's foresight).
  private func checkNewKeys(_ plan: ProjectMovePlan, _ move: ProjectMove) throws(ProjectMoveError) {
    let moving = Set(plan.messageKeysToMove)
    for key in plan.messageKeys where moving.contains(key.old) {
      guard let path = move.rewrite(key.project) else { continue }
      let actual = ProjectKey(projectRoot: URL(fileURLWithPath: path, isDirectory: true)).rawValue
      guard actual == key.new else { throw .newKeyDiffers(key.project) }
    }
  }

  private func writeDefaults(
    _ changes: [ProjectMoveDefaultsChange], writer: (any ProjectMoveDefaultsWriting)?, record: ProjectMoveRecordWriter
  ) throws(ProjectMoveError) -> String? {
    guard let writer else { return nil }
    do {
      let export = try writer.write(changes)
      try record.add("defaults", "", "\(changes.count) key(s)")
      try afterStep("defaults")
      return export
    } catch let error as ProjectMoveError {
      throw error
    } catch {
      throw .defaultsFailed(String(describing: error))
    }
  }
}

extension ProjectMovePlan {
  /// The message keys whose folders move: their ledger locks must be free.
  var messageKeysToMove: [String] { folderMoves.filter { $0.kind == .messages }.map(\.from) }
  /// Where those folders land: a run that goes on finds some there already.
  var messageKeysMovedTo: [String] { folderMoves.filter { $0.kind == .messages }.map(\.to) }
}
