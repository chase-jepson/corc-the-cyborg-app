import Foundation

/// One commit, as reported by `GitCommand.log()`.
public struct GitLogEntry: Equatable, Sendable, Identifiable {
  public let hash: String
  public let author: String
  /// `nil` when `%aI`'s ISO 8601 text failed to parse — a real commit always has a valid author
  /// date, but the model degrades gracefully rather than dropping the whole entry over a date the
  /// caller doesn't strictly need to render.
  public let date: Date?
  public let subject: String
  public var id: String { hash }

  public init(hash: String, author: String, date: Date?, subject: String) {
    self.hash = hash
    self.author = author
    self.date = date
    self.subject = subject
  }
}
