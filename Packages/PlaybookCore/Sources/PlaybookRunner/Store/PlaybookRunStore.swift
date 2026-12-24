import Darwin
import Foundation
import PlaybookCore
import WorktreeCore

/// The files of one run folder (plan §3.1).
public enum PlaybookRunFile: String, CaseIterable, Sendable {
  case run = "run.json"
  case report = "report.md"
  case findings = "findings.json"
  case prompt = "prompt.md"
  case agentLog = "agent.log"
}

/// The run files a run writes as it goes (`PlaybookRunStore.write`, `PlaybookRunSteps.saveFile`).
/// `run.json` is not one, so no caller can write it past `save`, which keeps the held-runs index
/// (review LOW-2): the mistake doesn't compile.
public enum PlaybookRunOutputFile: String, CaseIterable, Sendable {
  case report = "report.md"
  case findings = "findings.json"
  case prompt = "prompt.md"
  case agentLog = "agent.log"
}

/// Run records read from the data folder. A record that cannot be read is listed by folder with
/// the reason, never dropped silently: a kept copy it names must not read as a lost copy. So is a
/// folder of runs that cannot be listed (review MED-1).
public struct PlaybookRunListing: Equatable, Sendable {
  /// Newest first.
  public let records: [PlaybookRunRecord]
  public let unreadable: [UnreadableRun]
  /// Folders the walk could not list (the Playbooks folder, a project's, a playbook's `runs`): the
  /// runs inside may name a kept copy, so they never read as no runs.
  public let unlisted: [UnreadableRun]

  init(records: [PlaybookRunRecord], unreadable: [UnreadableRun], unlisted: [UnreadableRun] = []) {
    self.records = records
    self.unreadable = unreadable
    self.unlisted = unlisted
  }

  public struct UnreadableRun: Equatable, Sendable {
    public let folder: URL
    public let reason: String
  }
}

/// Run folders, `run.json`, the other run files, each playbook's `ledger.json` (plan §3.1) and the
/// held-runs index (`HeldRunIndex`). Every write is atomic and needs the scheduler lock (A7).
public struct PlaybookRunStore: Sendable {
  public let folder: PlaybookDataFolder
  /// The run folder's date and time are local, in this zone.
  public let timeZone: TimeZone
  static let runIDRandomLength = 4
  static let runIDAttempts = 50
  private static let randomCharacters = Array("abcdefghijklmnopqrstuvwxyz0123456789")

  public init(folder: PlaybookDataFolder, timeZone: TimeZone = .current) {
    self.folder = folder
    self.timeZone = timeZone
  }

  // MARK: Run folders

  /// Makes a new, empty run folder and returns its name, which is the run id: `<yyyy-MM-dd-HHmmss>-<4
  /// random characters>`. Two runs in one second still get two folders: the folder is created
  /// exclusively, and a taken name draws new characters.
  public func makeRun(
    for key: PlaybookKey, startedAt: Date, holding lock: SchedulerLockHandle,
    random: () -> String = PlaybookRunStore.randomSuffix
  ) throws -> String {
    try lock.write(in: folder) {
      // Read before the new folder. Never a walk of every run under the write lock (review LOW-1): an
      // index that can't be trusted stays so (the new folder changes its stamps) and is rebuilt in the
      // background, while readers walk every run.
      let index = trustedHeldRunIndex()
      if index == nil { rebuildHeldRunIndexInBackground(holding: lock) }
      let runs = folder.runsFolder(for: key)
      try folder.makeFolders(upTo: runs)
      let stamp = Self.stamp(startedAt, timeZone: timeZone)
      for _ in 0..<Self.runIDAttempts {
        let runID = "\(stamp)-\(random())"
        guard Self.isRunID(runID) else { continue }
        let path = runs.appendingPathComponent(runID).path
        if mkdir(path, PlaybookDataFolder.folderMode) == 0 {
          // Listed from birth (a run in flight may make a copy at any moment), and its `runs` folder
          // stamped as it is now, with the new folder in it.
          if let index {
            try saveHeldRunIndex(
              index.adding(HeldRunIndex.entry(for: key, runID: runID))
                .stamping(Self.runsFolderKey(for: key), FolderStamp.of(runs.path)),
              holding: lock)
          }
          return runID
        }
        guard errno == EEXIST else { throw PlaybookStoreError.writeFailed(path, errno) }
      }
      throw PlaybookStoreError.writeFailed(runs.path, EEXIST)
    }
  }

  public static func randomSuffix() -> String {
    String((0..<runIDRandomLength).map { _ in randomCharacters.randomElement()! })
  }

  /// The run folder for `runID`; throws for anything that is not a run id (a `..`, a slash).
  public func runFolder(for key: PlaybookKey, runID: String) throws -> URL {
    guard Self.isRunID(runID) else { throw PlaybookStoreError.invalidRunID(runID) }
    return folder.runsFolder(for: key).appendingPathComponent(runID, isDirectory: true)
  }

  /// `yyyy-MM-dd-HHmmss-` and 4 of `a–z0–9`.
  static func isRunID(_ id: String) -> Bool {
    let scalars = Array(id.unicodeScalars)
    let shape = Array("0000-00-00-000000-xxxx".unicodeScalars)
    guard scalars.count == shape.count else { return false }
    return zip(scalars, shape).allSatisfy { scalar, expected in
      switch expected {
      case "0": ("0"..."9").contains(scalar)
      case "x": ("0"..."9").contains(scalar) || ("a"..."z").contains(scalar)
      default: scalar == expected
      }
    }
  }

  static func stamp(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    return String(
      format: "%04d-%02d-%02d-%02d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
      parts.minute ?? 0, parts.second ?? 0)
  }

  // MARK: Files

  /// Writes `run.json`, keeping the held-runs index a superset of the runs that may hold a copy (and
  /// of the unread ones): what the record is goes in before it is on disk, what it no longer is comes
  /// out only after. Its playbook's newest run is noted before it is written too.
  public func save(_ record: PlaybookRunRecord, holding lock: SchedulerLockHandle) throws {
    let data = try PlaybookJSON.encoder().encode(record)
    let file = try runFolder(for: record.playbook, runID: record.runID).appendingPathComponent(PlaybookRunFile.run.rawValue)
    try lock.write(in: folder) {
      // An index that can't take what the record is now is removed, so no reader trusts it without.
      try updateHeldRunIndex(holding: lock, removingIfUnreadable: true) { $0.adding(record) }
      try AtomicFile.write(data, to: file)
      // A failed unlisting leaves an extra entry: one more record read and found holding nothing, until
      // the next rebuild drops it. The record itself is saved, so the save did not fail.
      try? updateHeldRunIndex(holding: lock, removingIfUnreadable: false) { $0.removing(record) }
      // The newest unread run was read: its note is now stale, so the list walks this playbook (off the
      // main actor) until a background rebuild notes the next one. Never a walk here, under the write
      // lock and maybe on the main actor (review MED-2).
      let key = Self.runsFolderKey(for: record.playbook)
      if !record.isUnread, HeldRunIndex.read(folder.heldRunsFile).index?.unread[key]?.runID == record.runID {
        rebuildHeldRunIndexInBackground(holding: lock, forStaleNote: true)
      }
    }
  }

  /// Writes one file of an existing run folder (`run.json` goes through `save`).
  public func write(
    _ data: Data, as file: PlaybookRunOutputFile, for key: PlaybookKey, runID: String,
    holding lock: SchedulerLockHandle
  ) throws {
    let run = try runFolder(for: key, runID: runID)
    try lock.write(in: folder) {
      try AtomicFile.write(data, to: run.appendingPathComponent(file.rawValue))
    }
  }

  /// nil when the run folder has no `run.json` (yet).
  public func record(for key: PlaybookKey, runID: String) throws -> PlaybookRunRecord? {
    let file = try runFolder(for: key, runID: runID).appendingPathComponent(PlaybookRunFile.run.rawValue)
    switch Self.readRecord(file) {
    case .missing: return nil
    case .record(let record): return record
    case .unreadable(let reason): throw PlaybookStoreError.unreadableRun(reason)
    }
  }

  /// A file of a run folder; nil when it is not there.
  public func contents(of file: PlaybookRunFile, for key: PlaybookKey, runID: String) throws -> Data? {
    let url = try runFolder(for: key, runID: runID).appendingPathComponent(file.rawValue)
    switch AtomicFile.read(url) {
    case .missing: return nil
    case .data(let data): return data
    case .unusable(let reason): throw PlaybookStoreError.unreadableRun("\(file.rawValue): \(reason)")
    }
  }

  // MARK: Listings

  /// One playbook's runs, skipped slots included.
  public func runs(of key: PlaybookKey) -> PlaybookRunListing {
    let runs = folder.runsFolder(for: key)
    let found = Self.subfolders(of: runs)
    return listing(runFolders: found ?? [], matching: key, unlisted: found == nil ? [Self.unlisted(runs)] : [])
  }

  /// Every run record in the data folder, of every project — not only the recent ones: a kept copy
  /// of a project dropped from recents must still read as recorded. Reads every run ever made: for
  /// the held copies, read `runsThatMayHoldCopies`.
  public func allRuns() -> PlaybookRunListing {
    let walk = runsFolders()
    var unlisted = walk.unlisted
    var runFolders: [URL] = []
    for runs in walk.folders {
      guard let found = Self.subfolders(of: runs.url) else {
        unlisted.append(Self.unlisted(runs.url))
        continue
      }
      runFolders += found
    }
    return listing(runFolders: runFolders, matching: nil, unlisted: unlisted)
  }

  /// The runs whose record may name a copy a run holds or kept, of every project — maybe with a few
  /// that no longer do, so the caller checks each record. Only the runs the held-runs index lists when
  /// it can be trusted (the Git panel reads this every few seconds); every run when it can't.
  /// `rebuildingWith`: the scheduler lock this process holds; an index that can't be trusted is then
  /// rebuilt in the background for the next read.
  public func runsThatMayHoldCopies(rebuildingWith lock: SchedulerLockHandle? = nil) -> PlaybookRunListing {
    guard let index = trustedHeldRunIndex() else {
      if let lock { rebuildHeldRunIndexInBackground(holding: lock) }
      return allRuns()
    }
    return listing(runFolders: index.runs.map { HeldRunIndex.runFolder(for: $0, in: folder) }, matching: nil)
  }

  /// What the Playbooks window lists for these playbooks, newest first: each one's newest run, its
  /// newest unread run, and every run in flight or holding a copy — what a row shows (its last run,
  /// running since, the unread dot), not every run ever (review LOW-5; the list is rebuilt every tick).
  /// A playbook's every run when the index can't be trusted, or a run it notes for that playbook has
  /// no readable record that still says so; `rebuildingWith` (the scheduler lock this process holds)
  /// then rebuilds the index in the background, so the walk doesn't last.
  public func libraryRuns(of keys: Set<PlaybookKey>, rebuildingWith lock: SchedulerLockHandle? = nil)
    -> [PlaybookKey: [PlaybookRunRecord]]
  {
    guard let index = trustedHeldRunIndex() else {
      if let lock { rebuildHeldRunIndexInBackground(holding: lock) }
      return Dictionary(uniqueKeysWithValues: keys.map { ($0, runs(of: $0).records) })
    }
    let noted = keys.flatMap { key in
      let runsFolder = Self.runsFolderKey(for: key)
      return [index.latest[runsFolder], index.unread[runsFolder]].compactMap { $0 }.map {
        HeldRunIndex.entry(for: key, runID: $0.runID)
      }
    }
    let read = listing(
      runFolders: Set(index.runs + noted).sorted().map { HeldRunIndex.runFolder(for: $0, in: folder) }, matching: nil)
    // Grouping keeps the listing's newest-first order.
    let grouped = Dictionary(grouping: read.records.filter { keys.contains($0.playbook) }, by: \.playbook)
    var isStale = false
    let listed = Dictionary(
      uniqueKeysWithValues: keys.map { key in
        let runs = grouped[key] ?? []
        let runsFolder = Self.runsFolderKey(for: key)
        let isNewestThere = index.latest[runsFolder].map { latest in runs.contains { $0.runID == latest.runID } } ?? true
        let isUnreadThere =
          index.unread[runsFolder].map { unread in runs.contains { $0.runID == unread.runID && $0.isUnread } } ?? true
        guard isNewestThere, isUnreadThere else {
          isStale = true
          return (key, self.runs(of: key).records)
        }
        return (key, runs)
      })
    if isStale, let lock { rebuildHeldRunIndexInBackground(holding: lock, forStaleNote: true) }
    return listed
  }

  /// Every `<project-key>/<playbook id>/runs` folder the walk of every run reads, keyed
  /// `<project-key>/<playbook id>`, and the folders above them that could not be listed.
  private func runsFolders() -> (folders: [(key: String, url: URL)], unlisted: [PlaybookRunListing.UnreadableRun]) {
    guard let projects = Self.subfolders(of: folder.url) else { return ([], [Self.unlisted(folder.url)]) }
    var folders: [(key: String, url: URL)] = []
    var unlisted: [PlaybookRunListing.UnreadableRun] = []
    for project in projects {
      guard let playbooks = Self.subfolders(of: project) else {
        unlisted.append(Self.unlisted(project))
        continue
      }
      folders += playbooks.map { playbook in
        (
          project.lastPathComponent + "/" + playbook.lastPathComponent,
          playbook.appendingPathComponent(PlaybookDataFolder.runsFolderName, isDirectory: true)
        )
      }
    }
    return (folders, unlisted)
  }

  private static func unlisted(_ folder: URL) -> PlaybookRunListing.UnreadableRun {
    PlaybookRunListing.UnreadableRun(folder: folder, reason: "its folder can't be listed")
  }

  private func listing(
    runFolders: [URL], matching key: PlaybookKey?, unlisted: [PlaybookRunListing.UnreadableRun] = []
  ) -> PlaybookRunListing {
    var records: [PlaybookRunRecord] = []
    var unreadable: [PlaybookRunListing.UnreadableRun] = []
    for run in runFolders where Self.isRunID(run.lastPathComponent) {
      switch Self.readRecord(run.appendingPathComponent(PlaybookRunFile.run.rawValue)) {
      case .missing:
        // A folder made a moment before its first run.json: a crash between the two.
        unreadable.append(.init(folder: run, reason: "it has no run.json"))
      case .unreadable(let reason):
        unreadable.append(.init(folder: run, reason: reason))
      case .record(let record):
        guard record.runID == run.lastPathComponent, key.map({ $0 == record.playbook }) ?? true,
          folder.runsFolder(for: record.playbook).path == run.deletingLastPathComponent().path
        else {
          unreadable.append(.init(folder: run, reason: "its run.json names another run"))
          continue
        }
        records.append(record)
      }
    }
    let newestFirst = records.sorted { ($0.startedAt, $0.runID) > ($1.startedAt, $1.runID) }
    return PlaybookRunListing(records: newestFirst, unreadable: unreadable, unlisted: unlisted)
  }

  enum RecordReading {
    case missing
    case record(PlaybookRunRecord)
    case unreadable(String)
  }

  /// Counts the run records read, for tests (task-local: nothing else pays for it).
  @TaskLocal static var recordReads: RecordReadCounter?

  static func readRecord(_ file: URL) -> RecordReading {
    recordReads?.add()
    switch AtomicFile.read(file) {
    case .missing: return .missing
    case .unusable(let reason): return .unreadable(reason)
    case .data(let data):
      struct Version: Decodable { let schemaVersion: Int }
      let decoder = PlaybookJSON.decoder()
      guard let version = try? decoder.decode(Version.self, from: data) else { return .unreadable("it is damaged") }
      guard version.schemaVersion == PlaybookRunRecord.currentSchemaVersion else {
        return .unreadable("it was written by a newer version of Corc (format \(version.schemaVersion))")
      }
      guard let record = try? decoder.decode(PlaybookRunRecord.self, from: data) else {
        return .unreadable("it is damaged")
      }
      return .record(record)
    }
  }

  /// Real folders only (`lstat`): a link is never followed into. nil when `url` is there but can't be
  /// listed (`entries`).
  static func subfolders(of url: URL) -> [URL]? {
    guard let names = entries(of: url) else { return nil }
    return names.filter { !$0.hasPrefix(".") }.sorted().compactMap { name in
      var info = stat()
      let child = url.appendingPathComponent(name, isDirectory: true)
      guard lstat(child.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
      return child
    }
  }

  /// The names in a folder, without `.` and `..`. nil when it is there but can't be listed (no
  /// permission, too many open files): a walk must never read that as empty (review MED-1). A path
  /// that isn't there, or isn't a folder, has none.
  static func entries(of url: URL) -> [String]? {
    guard let listing = opendir(url.path) else { return errno == ENOENT || errno == ENOTDIR ? [] : nil }
    defer { closedir(listing) }
    var names: [String] = []
    while true {
      errno = 0
      guard let entry = readdir(listing) else { return errno == 0 ? names : nil }
      let length = Int(entry.pointee.d_namlen)
      let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
      if name != ".", name != ".." { names.append(name) }
    }
  }

  // MARK: Changes from the window

  /// The run's report was shown: it no longer counts as unread. Returns false when the run has no
  /// record.
  @discardableResult
  public func markRead(_ key: PlaybookKey, runID: String, holding lock: SchedulerLockHandle) throws -> Bool {
    try lock.write(in: folder) {
      guard var record = try record(for: key, runID: runID) else { return false }
      guard record.isUnread else { return true }
      record.isUnread = false
      try save(record, holding: lock)
      return true
    }
  }

  /// The Worktrees sheet removed the kept copy at `path`: every finished run that kept it now says
  /// so. A running run's copy is never marked. Returns how many records changed.
  @discardableResult
  public func markCopyRemoved(at path: String, holding lock: SchedulerLockHandle) throws -> Int {
    try lock.write(in: folder) {
      var changed = 0
      for record in runsThatMayHoldCopies().records where !record.isRunning {
        guard let copy = record.copy, case .kept = copy.status, PathIdentity.same(copy.worktree.path, path) else {
          continue
        }
        try save(record.withCopyStatus(.removedLater), holding: lock)
        changed += 1
      }
      return changed
    }
  }

  // MARK: Held-runs index (review L5)

  /// The index when it lists every run that may hold a copy: as written (this version, plain entries)
  /// and every `runs` folder exactly as it was then. Read BEFORE the folders are stamped: a run folder
  /// made after the read then shows as a changed stamp.
  func trustedHeldRunIndex() -> HeldRunIndex? {
    guard case .index(let index) = HeldRunIndex.read(folder.heldRunsFile), let stamps = runsFolderStamps(),
      index.runsFolders == stamps
    else { return nil }
    return index
  }

  /// Each `runs` folder's stamp now, keyed `<project-key>/<playbook id>`. nil when a folder above them
  /// can't be listed: the stamps can't vouch for runs folders the walk can't see.
  func runsFolderStamps() -> [String: FolderStamp]? {
    let walk = runsFolders()
    guard walk.unlisted.isEmpty else { return nil }
    var stamps: [String: FolderStamp] = [:]
    for (key, url) in walk.folders { stamps[key] = FolderStamp.of(url.path) }
    return stamps
  }

  static func runsFolderKey(for key: PlaybookKey) -> String {
    PlaybookDataFolder.projectKey(for: key) + "/" + key.id
  }

  /// Rebuilds the held-runs index from a walk of every run made OUTSIDE the write lock, so no writer
  /// waits on it (review LOW-1). The lock is taken only to check that no store write finished during
  /// the walk — the walk may have missed it — and to write. Returns false when one did, or when the
  /// walk couldn't list every folder: the index then stays as it was, and readers keep walking every
  /// run. `afterWalk` is for tests.
  @discardableResult
  func rebuildHeldRunIndex(holding lock: SchedulerLockHandle, afterWalk: () -> Void = {}) throws -> Bool {
    let writesBefore = lock.writeCount
    let stamps = runsFolderStamps()
    let walk = allRuns()
    afterWalk()
    guard let index = HeldRunIndex(runsFolders: stamps, walk: walk) else { return false }
    return try lock.write(in: folder) {
      guard lock.writeCount == writesBefore else { return false }
      try AtomicFile.write(try PlaybookJSON.encoder().encode(index), to: folder.heldRunsFile)
      return true
    }
  }

  /// One rebuild at a time, off the caller's thread, by the scheduler lock holder only. Any failure
  /// leaves the index as it was, which costs only speed: the next read by the holder tries again.
  /// `forStaleNote`: the index is trusted but a note in it is stale (review MED-2), so it is rebuilt
  /// anyway; otherwise a rebuild that already landed makes this one nothing to do.
  func rebuildHeldRunIndexInBackground(holding lock: SchedulerLockHandle, forStaleNote: Bool = false) {
    guard lock.isHeld, lock.claimIndexRebuild() else { return }
    let store = self
    Task.detached(priority: .utility) {
      defer { lock.endIndexRebuild() }
      guard forStaleNote || store.trustedHeldRunIndex() == nil else { return }
      _ = try? store.rebuildHeldRunIndex(holding: lock)
    }
  }

  /// No index: readers walk every run until a rebuild can list every folder. The removal is flushed to
  /// disk before anything that relied on it is written, so a power loss can't bring the old one back.
  func removeHeldRunIndex(holding lock: SchedulerLockHandle) throws {
    try lock.write(in: folder) {
      let path = folder.heldRunsFile.path
      guard unlink(path) == 0 else {
        let failure = errno
        // Not there, or not a file (a folder in its place, review LOW): no reader ever trusts it, so it
        // is as good as removed, and the save it guards goes on.
        var info = stat()
        guard failure != ENOENT, lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return }
        throw PlaybookStoreError.writeFailed(path, failure)
      }
      AtomicFile.flushFolder(of: folder.heldRunsFile)
    }
  }

  func saveHeldRunIndex(_ index: HeldRunIndex, holding lock: SchedulerLockHandle) throws {
    try lock.write(in: folder) {
      try AtomicFile.write(try PlaybookJSON.encoder().encode(index), to: folder.heldRunsFile)
    }
  }

  /// Changes the index on disk as written, its stamps untouched, so an untrusted index stays untrusted.
  /// None on disk: nothing to keep current (readers walk every run until a rebuild). One that is there
  /// but can't be read now (damaged, another version, too many open files) can't take an entry it must
  /// have: with `removingIfUnreadable` it is removed, so no reader ever trusts it without that entry.
  private func updateHeldRunIndex(
    holding lock: SchedulerLockHandle, removingIfUnreadable: Bool, _ change: (HeldRunIndex) -> HeldRunIndex
  ) throws {
    switch HeldRunIndex.read(folder.heldRunsFile) {
    case .missing:
      return
    case .unusable:
      if removingIfUnreadable { try removeHeldRunIndex(holding: lock) }
    case .index(let index):
      let changed = change(index)
      if changed != index { try saveHeldRunIndex(changed, holding: lock) }
    }
  }

  // MARK: Ledger

  /// A playbook's findings across runs; `.empty` before its first completed run. Throws for a
  /// ledger Corc cannot extend (damaged, newer version): the run then fails before it spends.
  public func ledger(for key: PlaybookKey) throws -> FindingsLedger {
    switch AtomicFile.read(folder.ledgerFile(for: key)) {
    case .missing: return .empty
    case .unusable(let reason): throw PlaybookStoreError.unreadableLedger(reason)
    case .data(let data):
      struct Version: Decodable { let version: Int }
      let decoder = PlaybookJSON.decoder()
      guard let version = try? decoder.decode(Version.self, from: data) else {
        throw PlaybookStoreError.unreadableLedger("it is damaged")
      }
      guard version.version == FindingsLedger.currentVersion else {
        throw PlaybookStoreError.unreadableLedger("it was written by a newer version of Corc (format \(version.version))")
      }
      guard let ledger = try? decoder.decode(FindingsLedger.self, from: data) else {
        throw PlaybookStoreError.unreadableLedger("it is damaged")
      }
      return ledger
    }
  }

  public func saveLedger(_ ledger: FindingsLedger, for key: PlaybookKey, holding lock: SchedulerLockHandle) throws {
    try lock.write(in: folder) {
      try folder.makeFolders(upTo: folder.playbookFolder(for: key))
      try AtomicFile.write(try Self.ledgerData(ledger), to: folder.ledgerFile(for: key))
    }
  }

  /// The exact bytes `saveLedger` writes for `ledger` (sorted keys, so one value has one encoding).
  public static func ledgerData(_ ledger: FindingsLedger) throws -> Data {
    try PlaybookJSON.encoder().encode(ledger)
  }

  /// SHA-256 of `ledgerData(ledger)`: what a run records before it saves the ledger.
  public static func ledgerDigest(_ ledger: FindingsLedger) throws -> String {
    CopySnapshot.digest(try ledgerData(ledger))
  }

  /// SHA-256 of the ledger file as it is on disk; nil when there is none or it can't be read.
  public func ledgerDigestOnDisk(for key: PlaybookKey) -> String? {
    guard case .data(let data) = AtomicFile.read(folder.ledgerFile(for: key)) else { return nil }
    return CopySnapshot.digest(data)
  }
}
