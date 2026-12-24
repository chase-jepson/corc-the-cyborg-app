import Foundation

/// Reads git's plain output.
public enum GitOutput {
  /// The one line git printed, without the line break that git added. Only that one goes: a folder's name can end
  /// in a line break of its own, and `trimmingCharacters` would then name another folder.
  public static func line(_ output: Data) -> String {
    String(decoding: output.last == UInt8(ascii: "\n") ? output.dropLast() : output, as: UTF8.self)
  }
}
