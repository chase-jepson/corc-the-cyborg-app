import Darwin
import Foundation
import PlaybookCore

/// `playbooks/held-runs.json` (review L5): the runs whose record may name a copy a run holds or kept,
/// plus, for the Playbooks window's list (review LOW-5), each playbook's newest run and newest unread
/// run. The Git panel and the Worktrees sheet read the held copies every few seconds, and the list is
/// rebuilt every tick, while run folders pile up for good (a scheduled playbook adds one per slot):
/// they read only the runs this index names.
///
/// It only narrows which `run.json` files are read: each listed record still decides, so an extra
/// entry costs one read, never a wrong answer. It is trusted only while it lists every run that may
/// hold a copy:
/// - A run is listed from the moment its folder is made, before it has a record, and leaves only once
///   a save has put it on disk as finished with no copy held. A crash in between leaves an extra entry,
///   never a missing one.
/// - A playbook's newest run, and its newest unread run, are noted before the record is written. When
///   the newest unread one is read, its save finds the next one by walking that playbook's runs. If a
///   noted record can't be read or no longer says so (a crash in between), the list walks that
///   playbook's runs instead. Unread runs pile up when nobody opens their reports: one per playbook
///   keeps the index small.
/// - It keeps each `runs` folder's identity and change times as of its write. A run folder made by
///   anything that doesn't keep the index (an older Corc, a restore, a hand copy) changes them, so
///   readers then read every run, as they do when the index is missing, damaged or another version.
/// - Only the scheduler lock holder writes it. When the holder finds it untrusted (at `makeRun`, or a
///   read of the held copies), it rebuilds it once in the background, from a walk made outside the
///   write lock. The launch sweep rebuilds it every launch: that also catches the one change no folder
///   time shows, a finished record edited in place.
/// - A folder's times also change for a file that is not a run (Finder's `.DS_Store`). Telling those
///   apart safely would need every entry's identity checked; the background rebuild makes such a
///   change cost one walk off the main thread instead.
struct HeldRunIndex: Codable, Equatable, Sendable {
  static let currentVersion = 1

  let version: Int
  /// Every `runs` folder when the index was written, by `<project-key>/<playbook id>`.
  let runsFolders: [String: FolderStamp]
  /// `<project-key>/<playbook id>/<run id>` of each run that may hold a copy (`mayHoldCopy`), sorted.
  let runs: [String]
  /// Each playbook's newest run with a record, by `<project-key>/<playbook id>`.
  let latest: [String: LatestRun]
  /// Each playbook's newest unread run, the same way. The held copies never read these.
  let unread: [String: LatestRun]

  struct LatestRun: Codable, Equatable, Sendable {
    let runID: String
    let startedAt: Date

    init(runID: String, startedAt: Date) {
      self.runID = runID
      self.startedAt = startedAt
    }

    init(_ record: PlaybookRunRecord) {
      self.init(runID: record.runID, startedAt: record.startedAt)
    }

    /// The listing's newest-first order.
    func isNewer(than other: LatestRun) -> Bool { (startedAt, runID) > (other.startedAt, other.runID) }
  }

  init(
    version: Int = HeldRunIndex.currentVersion, runsFolders: [String: FolderStamp], runs: [String],
    latest: [String: LatestRun] = [:], unread: [String: LatestRun] = [:]
  ) {
    self.version = version
    self.runsFolders = runsFolders
    self.runs = runs
    self.unread = unread
    self.latest = latest
  }

  /// From a walk of every run. `runsFolders` must be stamped BEFORE the walk: a folder that changes
  /// during it then no longer matches, and the index is not trusted. nil when the stamps or the walk
  /// couldn't list every folder (review MED-1): a folder that can't be listed is not an empty one.
  init?(runsFolders: [String: FolderStamp]?, walk: PlaybookRunListing) {
    guard let runsFolders, walk.unlisted.isEmpty else { return nil }
    let records = walk.records.filter(Self.mayHoldCopy).map { Self.entry(for: $0.playbook, runID: $0.runID) }
    // A record that can't be read may name a kept copy; a folder with no record names none.
    let unreadable = walk.unreadable.filter { Self.hasRecordFile($0.folder) }.map { Self.entry(forRunFolder: $0.folder) }
    // Newest first: the first record of each playbook is its newest, the first unread one its newest
    // unread.
    var latest: [String: LatestRun] = [:]
    var unread: [String: LatestRun] = [:]
    for record in walk.records {
      let key = PlaybookRunStore.runsFolderKey(for: record.playbook)
      if latest[key] == nil { latest[key] = LatestRun(record) }
      if record.isUnread, unread[key] == nil { unread[key] = LatestRun(record) }
    }
    self.init(
      runsFolders: runsFolders, runs: Array(Set(records + unreadable)).sorted(), latest: latest, unread: unread)
  }

  /// In flight (it may make a copy at any moment) or holding one.
  static func mayHoldCopy(_ record: PlaybookRunRecord) -> Bool {
    record.isRunning || record.copy?.status.isHeld == true
  }

  /// `record` as the index must have it before it is written: listed while it may hold a copy, and its
  /// playbook's newest run (and newest unread run, if unread) when it is newer. Nothing comes out here.
  func adding(_ record: PlaybookRunRecord) -> HeldRunIndex {
    let entry = Self.entry(for: record.playbook, runID: record.runID)
    let key = PlaybookRunStore.runsFolderKey(for: record.playbook)
    let run = LatestRun(record)
    var latest = self.latest
    var unread = self.unread
    if latest[key].map(run.isNewer) ?? true { latest[key] = run }
    if record.isUnread, unread[key].map(run.isNewer) ?? true { unread[key] = run }
    let runs = Self.mayHoldCopy(record) && !self.runs.contains(entry) ? (self.runs + [entry]).sorted() : self.runs
    return HeldRunIndex(version: version, runsFolders: runsFolders, runs: runs, latest: latest, unread: unread)
  }

  /// `record` as the index may have it once it is on disk: out of `runs` when it holds no copy.
  func removing(_ record: PlaybookRunRecord) -> HeldRunIndex {
    guard !Self.mayHoldCopy(record) else { return self }
    let entry = Self.entry(for: record.playbook, runID: record.runID)
    return HeldRunIndex(
      version: version, runsFolders: runsFolders, runs: runs.filter { $0 != entry }, latest: latest, unread: unread)
  }

  /// The noted newest unread run of `runsFolder` replaced (nil: it has none).
  func settingUnread(_ runsFolder: String, _ run: LatestRun?) -> HeldRunIndex {
    var unread = self.unread
    unread[runsFolder] = run
    return HeldRunIndex(version: version, runsFolders: runsFolders, runs: runs, latest: latest, unread: unread)
  }

  static func entry(for key: PlaybookKey, runID: String) -> String {
    PlaybookDataFolder.projectKey(for: key) + "/" + key.id + "/" + runID
  }

  /// `<project-key>/<playbook id>/runs/<run id>` → `<project-key>/<playbook id>/<run id>`.
  static func entry(forRunFolder run: URL) -> String {
    let playbook = run.deletingLastPathComponent().deletingLastPathComponent()
    return [playbook.deletingLastPathComponent().lastPathComponent, playbook.lastPathComponent, run.lastPathComponent]
      .joined(separator: "/")
  }

  /// `run.json` is there, readable or not (`lstat`).
  static func hasRecordFile(_ run: URL) -> Bool {
    var info = stat()
    return lstat(run.appendingPathComponent(PlaybookRunFile.run.rawValue).path, &info) == 0 || errno != ENOENT
  }

  /// `<name>/<name>/<run id>` with plain names (no `..`, no hidden name): an edited index can't send a
  /// read anywhere else.
  static func isEntry(_ entry: String) -> Bool {
    let parts = entry.split(separator: "/", omittingEmptySubsequences: false)
    return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
      && PlaybookRunStore.isRunID(String(parts[2]))
  }

  /// The run folder of an entry `read` accepted.
  static func runFolder(for entry: String, in folder: PlaybookDataFolder) -> URL {
    let parts = entry.split(separator: "/").map(String.init)
    return folder.url.appendingPathComponent(parts[0], isDirectory: true)
      .appendingPathComponent(parts[1], isDirectory: true)
      .appendingPathComponent(PlaybookDataFolder.runsFolderName, isDirectory: true)
      .appendingPathComponent(parts[2], isDirectory: true)
  }

  /// A run made a moment ago: in flight from birth.
  func adding(_ entry: String) -> HeldRunIndex {
    guard !runs.contains(entry) else { return self }
    return HeldRunIndex(
      version: version, runsFolders: runsFolders, runs: (runs + [entry]).sorted(), latest: latest, unread: unread)
  }

  /// `runsFolder`'s stamp set to `stamp` (nil: no such folder).
  func stamping(_ runsFolder: String, _ stamp: FolderStamp?) -> HeldRunIndex {
    var folders = runsFolders
    folders[runsFolder] = stamp
    return HeldRunIndex(version: version, runsFolders: folders, runs: runs, latest: latest, unread: unread)
  }

  // MARK: File

  enum Reading: Equatable {
    case missing
    case index(HeldRunIndex)
    /// There, but damaged, another version, naming something that is not a run, or not readable now.
    case unusable

    var index: HeldRunIndex? {
      if case .index(let index) = self { return index }
      return nil
    }
  }

  /// The index as written. Whether it is still current is the run store's check
  /// (`trustedHeldRunIndex`).
  static func read(_ file: URL) -> Reading {
    let data: Data
    switch AtomicFile.read(file) {
    case .missing: return .missing
    case .unusable: return .unusable
    case .data(let bytes): data = bytes
    }
    struct Version: Decodable { let version: Int }
    let decoder = PlaybookJSON.decoder()
    guard (try? decoder.decode(Version.self, from: data))?.version == currentVersion,
      let index = try? decoder.decode(HeldRunIndex.self, from: data), index.runs.allSatisfy(isEntry),
      [index.latest, index.unread].allSatisfy({ noted in noted.allSatisfy { isEntry($0.key + "/" + $0.value.runID) } })
    else { return .unusable }
    return .index(index)
  }
}

/// What changes whenever a folder's entries change: which folder it is, and when it was last modified
/// and last changed. The change time can't be set back (`touch` and restores set only the
/// modification time), so an index stamped before a change never matches after it.
struct FolderStamp: Codable, Equatable, Sendable {
  let inode: UInt64
  /// Nanoseconds since 1970.
  let modified: Int64
  let changed: Int64

  /// nil unless `path` is a folder. `stat` follows a link, as the walk of every run does.
  static func of(_ path: String) -> FolderStamp? {
    var info = stat()
    guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
    return FolderStamp(
      inode: UInt64(info.st_ino), modified: nanoseconds(info.st_mtimespec), changed: nanoseconds(info.st_ctimespec))
  }

  private static func nanoseconds(_ time: timespec) -> Int64 {
    Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
  }
}
