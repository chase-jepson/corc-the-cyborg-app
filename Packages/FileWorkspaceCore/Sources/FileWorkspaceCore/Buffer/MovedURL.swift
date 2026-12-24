import Foundation

/// Where a URL is after a rename or move of `old` to `new`: `old` itself, or anything inside it when it
/// is a folder.
enum MovedURL {
  /// `url`'s new place, or nil when the move did not touch it.
  static func url(_ url: URL, movedFrom old: URL, to new: URL) -> URL? {
    let oldPath = old.standardizedFileURL.path
    let path = url.standardizedFileURL.path
    if path == oldPath { return new }
    guard path.hasPrefix(oldPath + "/") else { return nil }
    return new.appendingPathComponent(String(path.dropFirst(oldPath.count + 1)))
  }
}
