import CommandOSShell
import Foundation

/// `migration/move-<yyyyMMdd-HHmmss>.json` in the data folder (plan §4.12): every step of one run of a plan,
/// written whole after each step, so a run that stops midway says how far it got and where each backup is.
/// The next `--go` of the same plan goes on from it (`ProjectMoveRun`), in the same record.
public struct ProjectMoveRecord: Codable, Equatable, Sendable {
  public static let formatName = "corc-project-move-record"
  /// R1's folder for the data folder's own records (`DataFolderMigrationRecord.folderName`).
  public static var folderName: String { DataFolderMigrationRecord.folderName }
  static let filePrefix = "move-"

  public enum Result: String, Codable, Sendable {
    case running
    case done
    case failed
  }

  public struct Step: Codable, Equatable, Sendable {
    public let action: String
    public let path: String
    public let detail: String
  }

  public let format: String
  public let planSHA256: String
  /// The saved plan this record runs: what to give `--go` to finish it.
  public let planFile: String
  public let oldRoot: String
  public let newRoot: String
  /// The run's backups are named with it, in every run of this record.
  public let stamp: String
  public private(set) var steps: [Step]
  public private(set) var result: Result
  public private(set) var failure: String?

  init(plan: SavedProjectMovePlan, planFile: URL, stamp: String) {
    format = Self.formatName
    planSHA256 = plan.sha256
    self.planFile = planFile.path
    oldRoot = plan.plan.move.oldRoot
    newRoot = plan.plan.move.newRoot
    self.stamp = stamp
    steps = []
    result = .running
    failure = nil
  }

  func adding(_ action: String, _ path: String, _ detail: String = "") -> ProjectMoveRecord {
    var copy = self
    copy.steps.append(Step(action: action, path: path, detail: detail))
    return copy
  }

  func ending(_ result: Result, failure: String? = nil) -> ProjectMoveRecord {
    var copy = self
    copy.result = result
    copy.failure = failure
    return copy
  }

  /// A step this record says was done.
  func has(_ action: String, _ path: String) -> Bool {
    steps.contains { $0.action == action && $0.path == path }
  }

  static func folder(in sources: ProjectMoveSources) -> URL {
    sources.dataFolder.appendingPathComponent(folderName, isDirectory: true)
  }
}

/// The records in `migration/`, oldest first. One that can't be read refuses: it may be a run that
/// stopped part way.
struct ProjectMoveRecords {
  struct Stored {
    let file: URL
    let record: ProjectMoveRecord
  }

  let all: [Stored]

  static func read(_ sources: ProjectMoveSources) throws(ProjectMoveError) -> ProjectMoveRecords {
    let folder = ProjectMoveRecord.folder(in: sources)
    let names: [String]
    do {
      names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch {
      guard !ProjectMoveFiles.exists(folder) else { throw .unlistedFolder(sources.relative(folder)) }
      return ProjectMoveRecords(all: [])
    }
    var all: [Stored] = []
    for name in names.sorted() where name.hasPrefix(ProjectMoveRecord.filePrefix) && name.hasSuffix(".json") {
      let file = folder.appendingPathComponent(name)
      guard let data = try? StoredProjectState.contents(of: file),
        let record = try? JSONDecoder().decode(ProjectMoveRecord.self, from: data),
        record.format == ProjectMoveRecord.formatName
      else { throw .unreadableRecord(file.path) }
      all.append(Stored(file: file, record: record))
    }
    return ProjectMoveRecords(all: all)
  }

  func done(of plan: SavedProjectMovePlan) -> Stored? {
    all.last { $0.record.planSHA256 == plan.sha256 && $0.record.result == .done }
  }

  func unfinished(of plan: SavedProjectMovePlan) -> Stored? {
    all.last { $0.record.planSHA256 == plan.sha256 && $0.record.result != .done }
  }

  /// A record of another plan that did not end: its run must be finished first.
  func unfinished(notOf plan: SavedProjectMovePlan?) -> Stored? {
    all.first { $0.record.planSHA256 != plan?.sha256 && $0.record.result != .done }
  }
}

/// Writes one run's record: a new file first (never another run's), then the whole record again after
/// each step. A run that goes on from a stopped one writes on in that one's file.
final class ProjectMoveRecordWriter {
  let file: URL
  private(set) var record: ProjectMoveRecord

  init(sources: ProjectMoveSources, plan: SavedProjectMovePlan, planFile: URL, stamp: String) throws(ProjectMoveError) {
    let folder = ProjectMoveRecord.folder(in: sources)
    if !ProjectMoveFiles.isFolder(folder) {
      guard mkdir(folder.path, 0o700) == 0 || errno == EEXIST else { throw .writeFailed(folder.path, errno) }
    }
    let first = ProjectMoveRecord(plan: plan, planFile: planFile, stamp: stamp)
    let bytes = try Self.encoded(first)
    var attempt = 1
    var written: URL?
    while written == nil {
      let name = ProjectMoveRecord.filePrefix + stamp + (attempt == 1 ? "" : "-\(attempt)") + ".json"
      let candidate = folder.appendingPathComponent(name)
      do throws(ProjectMoveError) {
        try ProjectMoveFiles.writeNew(bytes, to: candidate, mode: ProjectMoveFiles.fileMode)
        written = candidate
      } catch .writeFailed(_, EEXIST) where attempt < 100 {
        attempt += 1
      }
    }
    file = written!
    record = first
  }

  /// Goes on in a stopped run's record.
  init(resuming stored: ProjectMoveRecords.Stored) {
    file = stored.file
    record = stored.record
  }

  func add(_ action: String, _ path: String, _ detail: String = "") throws(ProjectMoveError) {
    try save(record.adding(action, path, detail))
  }

  func end(_ result: ProjectMoveRecord.Result, failure: String? = nil) throws(ProjectMoveError) {
    try save(record.ending(result, failure: failure))
  }

  private func save(_ next: ProjectMoveRecord) throws(ProjectMoveError) {
    try ProjectMoveFiles.replace(file, with: try Self.encoded(next))
    record = next
  }

  private static func encoded(_ record: ProjectMoveRecord) throws(ProjectMoveError) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    do {
      return try encoder.encode(record)
    } catch {
      throw .storeFailed(ProjectMoveRecord.folderName, String(describing: error))
    }
  }
}
