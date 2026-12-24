import Foundation

/// `manifest.json`, written next to the PNGs: what each file shows, its size, and what the run could
/// not render faithfully — so whoever reads the pictures knows what they are looking at.
public struct SnapshotManifest: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public let file: String
    public let surface: String
    public let appearance: String
    public let widthPoints: Int
    public let heightPoints: Int
    public let widthPixels: Int
    public let heightPixels: Int

    public init(
      file: String, surface: String, appearance: String, widthPoints: Int, heightPoints: Int, widthPixels: Int,
      heightPixels: Int
    ) {
      self.file = file
      self.surface = surface
      self.appearance = appearance
      self.widthPoints = widthPoints
      self.heightPoints = heightPoints
      self.widthPixels = widthPixels
      self.heightPixels = heightPixels
    }
  }

  public var entries: [Entry]
  /// Known differences from the on-screen app, and anything the run had to give up waiting for.
  public var notes: [String]

  public init(entries: [Entry] = [], notes: [String] = []) {
    self.entries = entries
    self.notes = notes
  }

  public func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }
}
