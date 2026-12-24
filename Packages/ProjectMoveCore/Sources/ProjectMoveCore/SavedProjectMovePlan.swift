import CryptoKit
import Foundation

/// The dry run's saved plan (B4): the plan, the SHA-256 of its canonical bytes, and the repository's root
/// commits read from the old folder. `--go` reads it back, recomputes the plan from the same stored data and
/// refuses if the hash differs; the root commits then tell whether the new folder is the same repository.
public struct SavedProjectMovePlan: Codable, Equatable, Sendable {
  public static let formatName = "corc-project-move-plan"

  public let format: String
  /// The SHA-256 of `ProjectMovePlan.canonicalBytes(plan)`, lowercase hex.
  public let sha256: String
  /// `git rev-list --max-parents=0 HEAD` in the old folder, sorted. Not in the hash: `--go` reads it from
  /// the new folder and compares.
  public let repositoryRootCommits: [String]
  public let plan: ProjectMovePlan

  public init(plan: ProjectMovePlan, repositoryRootCommits: [String]) {
    format = Self.formatName
    sha256 = plan.sha256
    self.repositoryRootCommits = repositoryRootCommits.sorted()
    self.plan = plan
  }

  /// Writes a new file (never replacing one), mode 0600, flushed.
  public func write(to url: URL) throws(ProjectMoveError) {
    guard !ProjectMoveFiles.exists(url) else { throw .planFileExists(url.path) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data: Data
    do {
      data = try encoder.encode(self)
    } catch {
      throw .planFileUnreadable(url.path, String(describing: error))
    }
    try ProjectMoveFiles.writeNew(data, to: url, mode: ProjectMoveFiles.fileMode)
  }

  /// A saved plan whose hash still matches its plan.
  public static func read(from url: URL) throws(ProjectMoveError) -> SavedProjectMovePlan {
    let contents: Data?
    do {
      contents = try StoredProjectState.contents(of: url)
    } catch {
      throw .planFileUnreadable(url.path, "it is not a file")
    }
    guard let data = contents else { throw .planFileUnreadable(url.path, "it is not there") }
    let saved: SavedProjectMovePlan
    do {
      saved = try JSONDecoder().decode(SavedProjectMovePlan.self, from: data)
    } catch {
      throw .planFileUnreadable(url.path, "it is not a saved plan")
    }
    guard saved.format == formatName, saved.plan.format == ProjectMovePlan.currentFormat else {
      throw .planFileUnreadable(url.path, "it is another format")
    }
    guard saved.plan.sha256 == saved.sha256 else { throw .planFileUnreadable(url.path, "its hash does not match its plan") }
    return saved
  }
}

extension ProjectMovePlan {
  /// The plan's bytes for its hash: sorted keys, no spaces, slashes as they are.
  public static func canonicalBytes(_ plan: ProjectMovePlan) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    // Strings, integers and booleans only: it cannot fail.
    return (try? encoder.encode(plan)) ?? Data()
  }

  public var sha256: String { StoredProjectState.hex(SHA256.hash(data: Self.canonicalBytes(self))) }
}
