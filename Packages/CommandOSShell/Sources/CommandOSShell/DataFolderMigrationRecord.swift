import Foundation

/// `migration/rename-2026.json` in the renamed data folder (plan §4.2 step 4): what moved, when, by which
/// build. It is for diagnosis and for the one-time switch to the Corc theme (§4.9): the launch that finds
/// `themeSwitched: false` switches the theme, then writes the record back with `themeSwitched: true`.
public struct DataFolderMigrationRecord: Codable, Equatable, Sendable {
  public static let folderName = "migration"
  public static let fileName = "rename-2026.json"

  /// The old folder's path.
  public let from: String
  /// The new folder's path.
  public let to: String
  public let time: Date
  /// The commit of the build that moved the folder.
  public let appCommit: String
  public let themeSwitched: Bool

  public init(from: String, to: String, time: Date, appCommit: String, themeSwitched: Bool) {
    self.from = from
    self.to = to
    self.time = time
    self.appCommit = appCommit
    self.themeSwitched = themeSwitched
  }

  /// A copy with `themeSwitched` set.
  public func with(themeSwitched: Bool) -> DataFolderMigrationRecord {
    DataFolderMigrationRecord(from: from, to: to, time: time, appCommit: appCommit, themeSwitched: themeSwitched)
  }

  /// The record's file inside `dataFolder`.
  public static func url(inDataFolder dataFolder: URL) -> URL {
    dataFolder.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent(fileName)
  }

  /// The record of the move INTO `dataFolder`; nil when there is none (a fresh install, or a move that did
  /// not run), and nil when the record there names another folder as `to`. That is a record still in the
  /// old folder: one a crash left there just before the rename, or an older move's after a go-back. So a
  /// launch on a folder that did not move never sees `themeSwitched: false` and never switches the theme.
  public static func read(
    inDataFolder dataFolder: URL, fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem()
  ) throws -> DataFolderMigrationRecord? {
    guard let data = try fileSystem.readFile(at: url(inDataFolder: dataFolder).path) else { return nil }
    let record = try decoded(data)
    return record.to == dataFolder.path ? record : nil
  }

  /// The record in a file's `data`, wherever it was read.
  static func decoded(_ data: Data) throws -> DataFolderMigrationRecord {
    try decoder.decode(DataFolderMigrationRecord.self, from: data)
  }

  /// Writes the record into `dataFolder` whole, replacing an older one; `migration/` is made 0700, the file 0600.
  public func write(
    inDataFolder dataFolder: URL, fileSystem: any DataFolderFileSystem = LiveDataFolderFileSystem()
  ) throws {
    let folder = dataFolder.appendingPathComponent(Self.folderName, isDirectory: true).path
    try fileSystem.writeFile(try encoded(), named: Self.fileName, inFolder: folder)
  }

  /// The record's file bytes (sorted keys, so one record always gives the same bytes).
  func encoded() throws -> Data {
    try Self.encoder.encode(self)
  }

  private static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }

  private static var decoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}
