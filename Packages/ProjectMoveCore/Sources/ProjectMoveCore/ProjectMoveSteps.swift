import Foundation
import PlaybookCore
import PlaybookRunner
import SessionPaneCore

/// The changes of one `--go`, in order, each recorded as it is made: the backups (every rewritten file,
/// beside itself, before anything changes); the held-runs index moved aside, which deletes it (B2); the
/// key-named folders renamed; then each run record, the Playbooks state and the saved sessions rewritten
/// atomically by their owners' stores. Before each rewrite the file must still have the bytes the plan was
/// computed from.
///
/// Each step first looks at what is there: still to do (what the plan was made from), done (what the step
/// makes), or neither. A first run finds every step to do. A run that goes on from a stopped one (the same
/// record and stamp) skips each step that is done, recorded or not, and makes the rest; a step that is
/// neither, or recorded but not done, refuses with the record and the step's name.
struct ProjectMoveSteps {
  let sources: ProjectMoveSources
  let plan: ProjectMovePlan
  let stamp: String
  let record: ProjectMoveRecordWriter
  let hold: ProjectMoveLocks.Hold
  /// A run that goes on from a stopped one.
  let isResuming: Bool
  /// Called after each recorded step (tests only: a stop part way).
  let afterStep: @Sendable (String) throws(ProjectMoveError) -> Void

  enum State: Equatable {
    case toDo
    case done
    case unknown(String)
  }

  func run() throws(ProjectMoveError) {
    for change in plan.fileChanges { try step("back up \(change.path)", "backup", change.path, backUpState(change)) { () throws(ProjectMoveError) in try backUp(change) } }
    if let sha = plan.heldRunsIndexSHA256 {
      let index = sources.relative(sources.playbooks.heldRunsFile)
      try step("move aside \(index)", "delete", index, heldRunsState(sha)) { () throws(ProjectMoveError) in try deleteHeldRunsIndex(sha) }
    }
    for move in plan.folderMoves {
      try step("rename \(move.relativeFrom)", "move", move.relativeFrom, folderState(move)) { () throws(ProjectMoveError) in try moveFolder(move) }
    }
    for change in plan.fileChanges where change.kind == .runRecord {
      try step("re-key \(change.pathAfter)", "rewrite", change.pathAfter, runRecordState(change)) { () throws(ProjectMoveError) in try rewriteRunRecord(change) }
    }
    for change in plan.fileChanges where change.kind == .playbookState {
      try step("re-key \(change.path)", "rewrite", change.path, stateFileState(change)) { () throws(ProjectMoveError) in try rewriteState(change) }
    }
    for change in plan.fileChanges where change.kind == .savedSessions {
      try step("re-key \(change.path)", "rewrite", change.path, sessionsState(change)) { () throws(ProjectMoveError) in try rewriteSessions(change) }
    }
  }

  /// One step: made when it is to do, skipped when done, refused otherwise.
  private func step(
    _ name: String, _ action: String, _ path: String, _ state: State, apply: () throws(ProjectMoveError) -> Void
  ) throws(ProjectMoveError) {
    let isRecorded = record.record.has(action, path)
    switch state {
    case .toDo where !isRecorded:
      try apply()
    case .done where isRecorded:
      return
    case .done:
      guard isResuming else { throw .fileChanged(path) }
      try record.add(action, path, "found done")
      try afterStep(action)
    case .toDo:
      throw refusal(name, path, "the record says it was done, but it is not")
    case .unknown(let reason):
      throw refusal(name, path, reason)
    }
  }

  private func refusal(_ name: String, _ path: String, _ reason: String) -> ProjectMoveError {
    isResuming ? .cannotResume(record.file.path, name, reason) : .fileChanged(path)
  }

  // MARK: The states

  /// A backup beside the file, made before any folder moved; a run record's moves with its folder.
  private func backups(_ change: ProjectMoveFileChange) -> [URL] {
    let places = change.kind == .runRecord ? [change.path, change.pathAfter] : [change.path]
    return places.map { sources.url($0 + ProjectMoveFiles.backupInfix + stamp) }
  }

  private func backUpState(_ change: ProjectMoveFileChange) -> State {
    let current = [change.path, change.pathAfter].map(sources.url).first(where: ProjectMoveFiles.exists)
    let isIntact = current.map { sha($0) == change.sha256 } ?? false
    if let backup = backups(change).first(where: ProjectMoveFiles.exists) {
      if sha(backup) == change.sha256 { return .done }
      // A backup cut short (the run was killed while it wrote it): the file itself is still as planned.
      return isIntact && isResuming ? .toDo : .unknown("its backup \(sources.relative(backup)) holds other bytes")
    }
    return isIntact ? .toDo : .unknown("\(change.path) holds other bytes than the plan was made from, and has no backup")
  }

  private func heldRunsState(_ planned: String) -> State {
    let index = sources.playbooks.heldRunsFile
    let aside = heldRunsAside
    if !ProjectMoveFiles.exists(index), sha(aside) == planned { return .done }
    if sha(index) == planned, !ProjectMoveFiles.exists(aside) { return .toDo }
    return .unknown("\(sources.relative(index)) is not as planned, and not moved aside as planned")
  }

  private var heldRunsAside: URL { URL(fileURLWithPath: sources.playbooks.heldRunsFile.path + ProjectMoveFiles.backupInfix + stamp) }

  private func folderState(_ move: ProjectMoveFolder) -> State {
    let from = sources.url(move.relativeFrom)
    let to = sources.url(move.relativeTo)
    if !ProjectMoveFiles.exists(from), StoredProjectState.fileID(of: to) == move.fileID { return .done }
    if StoredProjectState.fileID(of: from) == move.fileID, !ProjectMoveFiles.exists(to) { return .toDo }
    return .unknown("neither \(move.relativeFrom) nor \(move.relativeTo) is the planned folder alone")
  }

  /// To do: the planned bytes, at the record's new place. Done: what the re-key of its backup makes.
  private func runRecordState(_ change: ProjectMoveFileChange) -> State {
    let file = sources.url(change.pathAfter)
    if sha(file) == change.sha256 { return .toDo }
    let backup = sources.url(change.pathAfter + ProjectMoveFiles.backupInfix + stamp)
    guard let old = decoded(PlaybookRunRecord.self, backup), let current = decoded(PlaybookRunRecord.self, file),
      let expected = try? RunRecordRekey.rewritten(old, change.fields, file: change.pathAfter), current == expected
    else { return .unknown("\(change.pathAfter) is neither as planned nor re-keyed") }
    return .done
  }

  private func stateFileState(_ change: ProjectMoveFileChange) -> State {
    let file = sources.url(change.path)
    if sha(file) == change.sha256 { return .toDo }
    let backup = sources.url(change.path + ProjectMoveFiles.backupInfix + stamp)
    guard let old = decoded(PlaybookStates.self, backup), let expected = try? PlaybookRekey.rekeyed(old, plan.move),
      PlaybookStateStore(folder: sources.playbooks).read().states == expected
    else { return .unknown("\(change.path) is neither as planned nor re-keyed") }
    return .done
  }

  private func sessionsState(_ change: ProjectMoveFileChange) -> State {
    let file = sources.url(change.path)
    if sha(file) == change.sha256 { return .toDo }
    let backup = sources.url(change.path + ProjectMoveFiles.backupInfix + stamp)
    guard let old = try? AgentSessionDescriptorStore(fileURL: backup).load(), !old.isEmpty,
      let current = try? AgentSessionDescriptorStore(fileURL: file).load(),
      current == old.map({ SessionRekey.rekeyed($0, plan.move).descriptor })
    else { return .unknown("\(change.path) is neither as planned nor re-keyed") }
    return .done
  }

  private func sha(_ url: URL) -> String? { (try? StoredProjectState.sha256(of: url)) ?? nil }

  private func decoded<T: Decodable>(_ type: T.Type, _ url: URL) -> T? {
    guard let data = (try? StoredProjectState.contents(of: url)) ?? nil else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  // MARK: The changes

  private func backUp(_ change: ProjectMoveFileChange) throws(ProjectMoveError) {
    let file = [change.path, change.pathAfter].map(sources.url).first(where: ProjectMoveFiles.exists) ?? sources.url(change.path)
    try requireUnchanged(file, change)
    for partial in backups(change) where ProjectMoveFiles.exists(partial) { unlink(partial.path) }
    let backup = try ProjectMoveFiles.backUp(file, stamp: stamp)
    try record.add("backup", change.path, sources.relative(backup))
    try afterStep("backup")
  }

  /// `held-runs.json` is never rewritten: it goes aside as a backup, and the launch sweep rebuilds it.
  private func deleteHeldRunsIndex(_ sha: String) throws(ProjectMoveError) {
    let index = sources.playbooks.heldRunsFile
    guard try StoredProjectState.sha256(of: index) == sha else { throw .fileChanged(sources.relative(index)) }
    try ProjectMoveFiles.rename(index, to: heldRunsAside)
    try record.add("delete", sources.relative(index), sources.relative(heldRunsAside))
    try afterStep("delete")
  }

  private func moveFolder(_ move: ProjectMoveFolder) throws(ProjectMoveError) {
    let from = sources.url(move.relativeFrom)
    guard StoredProjectState.fileID(of: from) == move.fileID else { throw .fileChanged(move.relativeFrom) }
    try ProjectMoveFiles.rename(from, to: sources.url(move.relativeTo))
    try record.add("move", move.relativeFrom, move.relativeTo)
    try afterStep("move")
  }

  /// The record as its owner reads it at its new place, with the planned fields set, saved by the run store
  /// (which writes it whole, atomically) and read back.
  private func rewriteRunRecord(_ change: ProjectMoveFileChange) throws(ProjectMoveError) {
    let file = sources.url(change.pathAfter)
    try requireUnchanged(file, change)
    let runStore = PlaybookRunStore(folder: sources.playbooks)
    let runID = file.deletingLastPathComponent().lastPathComponent
    guard let data = try StoredProjectState.contents(of: file) else { throw .fileChanged(change.pathAfter) }
    let old: PlaybookRunRecord
    do {
      old = try JSONDecoder().decode(PlaybookRunRecord.self, from: data)
    } catch {
      throw .unreadableRun(change.pathAfter, String(describing: error))
    }
    guard old.runID == runID else { throw .unreadableRun(change.pathAfter, "it names another run") }
    let new = try RunRecordRekey.rewritten(old, change.fields, file: change.pathAfter)
    do {
      try runStore.save(new, holding: try scheduler(change))
    } catch let error as ProjectMoveError {
      throw error
    } catch {
      throw .storeFailed(change.pathAfter, String(describing: error))
    }
    guard (try? runStore.record(for: new.playbook, runID: runID)) == new else { throw .fileChanged(change.pathAfter) }
    try record.add("rewrite", change.pathAfter, "\(change.fields.count) field(s)")
    try afterStep("rewrite")
  }

  /// `state.json` through its store's own update, under the scheduler lock.
  private func rewriteState(_ change: ProjectMoveFileChange) throws(ProjectMoveError) {
    let file = sources.url(change.path)
    try requireUnchanged(file, change)
    let store = PlaybookStateStore(folder: sources.playbooks)
    let move = plan.move
    do {
      let written = try store.update(holding: try scheduler(change)) { states in try PlaybookRekey.rekeyed(states, move) }
      guard store.read().states == written else { throw ProjectMoveError.fileChanged(change.path) }
    } catch let error as ProjectMoveError {
      throw error
    } catch {
      throw .storeFailed(change.path, String(describing: error))
    }
    try record.add("rewrite", change.path, "\(change.fields.count) field(s)")
    try afterStep("rewrite")
  }

  /// `agent-sessions.json` saved by its own store into a new file beside it, flushed, renamed over it and
  /// read back.
  private func rewriteSessions(_ change: ProjectMoveFileChange) throws(ProjectMoveError) {
    let file = sources.url(change.path)
    try requireUnchanged(file, change)
    let store = AgentSessionDescriptorStore(fileURL: file)
    let temporary = file.deletingLastPathComponent().appendingPathComponent(
      ".move-" + file.lastPathComponent + "-" + UUID().uuidString.prefix(8))
    do {
      let descriptors = try store.load().map { SessionRekey.rekeyed($0, plan.move).descriptor }
      try AgentSessionDescriptorStore(fileURL: temporary).save(descriptors)
      if let mode = ProjectMoveFiles.mode(of: file) { chmod(temporary.path, mode) }
      try ProjectMoveFiles.flushFile(temporary)
      guard rename(temporary.path, file.path) == 0 else { throw ProjectMoveError.writeFailed(change.path, errno) }
      ProjectMoveFiles.flushFolder(file.deletingLastPathComponent())
      guard try store.load() == descriptors else { throw ProjectMoveError.fileChanged(change.path) }
    } catch let error as ProjectMoveError {
      unlink(temporary.path)
      throw error
    } catch {
      unlink(temporary.path)
      throw .storeFailed(change.path, String(describing: error))
    }
    try record.add("rewrite", change.path, "\(change.fields.count) field(s)")
    try afterStep("rewrite")
  }

  /// The scheduler lock the run holds: a Playbooks file can't change without it.
  private func scheduler(_ change: ProjectMoveFileChange) throws(ProjectMoveError) -> SchedulerLockHandle {
    guard let scheduler = hold.scheduler else { throw .fileChanged(change.path) }
    return scheduler
  }

  private func requireUnchanged(_ file: URL, _ change: ProjectMoveFileChange) throws(ProjectMoveError) {
    guard try StoredProjectState.sha256(of: file) == change.sha256 else { throw .fileChanged(sources.relative(file)) }
  }
}
