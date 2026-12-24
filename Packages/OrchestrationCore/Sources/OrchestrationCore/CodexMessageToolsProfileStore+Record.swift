import Darwin
import Foundation

/// The record of each write, in Corc's data folder, never in `CODEX_HOME`. Each Codex folder's word carries the folder's
/// inode, so a folder that was replaced at the same path starts over: nobody "removed" a file from it. Not its device: a
/// device number can change at a restart, and that would write back a file the user removed. A reused inode only keeps the
/// old word, the safe way to be wrong.
///
/// A record Corc can't read can't tell a deleted file from a new one, for ANY folder, so no launch writes while it is so
/// (`CodexMessageToolsProfile.state`). Only the owner's click replaces it: the old bytes stay beside it under another name,
/// and the new record says it forgot, so a folder with no word in it still can't be told from a deleted one
/// (`forgotEarlierWords`, the state `forgotten`). That folder's own click gives it a word. The flag itself never clears, so
/// a folder first seen later needs a click too, and its words say why.
extension CodexMessageToolsProfileStore {
  /// `{"homes": {"<CODEX_HOME>": {"state": "written" | "removed", "inode": n}}, "forgotEarlierWords": true}`.
  private struct RecordFile: Codable {
    var homes: [String: Word]
    var forgotEarlierWords: Bool?
  }

  private struct Word: Codable {
    var state: String
    var inode: UInt64?
  }

  func record(for codexHome: String) -> CodexMessageToolsProfile.Record {
    recordLock.withLock {
      switch Self.readDisk(path: recordPath) {
      case .missing: return .neverWritten
      case .other, .unreadable: return .unreadable
      case .file(let data):
        guard let file = try? JSONDecoder().decode(RecordFile.self, from: data) else { return .unreadable }
        guard let word = file.homes[codexHome] else { return file.forgotEarlierWords == true ? .forgotten : .neverWritten }
        if let inode = word.inode, let folder = Self.folderInode(codexHome), folder != inode { return .neverWritten }
        return CodexMessageToolsProfile.Record(rawValue: word.state) ?? .unreadable
      }
    }
  }

  /// Saves `record` for `codexHome` and keeps the other folders' words. A record that can't be read keeps its old bytes
  /// beside it and comes back saying it forgot. A record that isn't a regular file is never replaced.
  func save(_ record: CodexMessageToolsProfile.Record, for codexHome: String) -> Bool {
    recordLock.withLock {
      var file = RecordFile(homes: [:], forgotEarlierWords: nil)
      switch Self.readDisk(path: recordPath) {
      case .missing: break
      case .unreadable: return false
      case .file(let data):
        if let decoded = try? JSONDecoder().decode(RecordFile.self, from: data) {
          file = decoded
        } else {
          guard keepUnreadableRecord() else { return false }
          file.forgotEarlierWords = true
        }
      case .other:
        guard keepUnreadableRecord() else { return false }
        file.forgotEarlierWords = true
      }
      file.homes[codexHome] = Word(state: record.rawValue, inode: Self.folderInode(codexHome))
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
      guard let data = try? encoder.encode(file) else { return false }
      return operations.writeRecord(data, recordPath)
    }
  }

  /// Why the record can't be read, naming it: something that isn't a file there fails every click until it moves.
  func recordReadProblem() -> String {
    recordInTheWay() ?? "Corc can't read its note about this file at \(recordPath), so it won't write the file by itself."
  }

  /// Why the record can't be saved, naming it.
  func recordSaveProblem() -> String {
    recordInTheWay() ?? "Corc can't save its note about this file at \(recordPath)."
  }

  /// The words for a link or a folder at the record's path; nil for anything else.
  private func recordInTheWay() -> String? {
    var info = stat()
    guard lstat(recordPath, &info) == 0, info.st_mode & S_IFMT != S_IFREG else { return nil }
    return "Corc keeps its note about this file at \(recordPath), and something other than a file is there. Move it away."
  }

  /// A second name for the record's bytes, so replacing it keeps them. A hard link, of a regular file only: nothing about
  /// the record changes until the new one is whole.
  private func keepUnreadableRecord() -> Bool {
    var info = stat()
    guard lstat(recordPath, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
    return link(recordPath, recordPath + ".unreadable-\(UUID().uuidString)") == 0
  }

  private static func folderInode(_ folder: String) -> UInt64? {
    var info = stat()
    guard stat(folder, &info) == 0 else { return nil }
    return UInt64(info.st_ino)
  }

  /// A whole new 0600 file, flushed, then renamed over the record, and the folder flushed so the new name survives a power
  /// loss: a record lost after Remove would read as "never written" and write the file back. Corc's own file, in Corc's own
  /// folder. A record that isn't a regular file (a link, a folder) is never replaced. `flushFolder`: a test checks the order.
  static func replaceRecord(
    _ data: Data, _ path: String, flushFolder: (String) -> Void = CodexMessageToolsProfileStore.flushFolder
  ) -> Bool {
    var info = stat()
    if lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFREG { return false }
    let temporary = path + ".tmp-\(UUID().uuidString)"
    let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return false }
    var isPlaced = false
    defer { if !isPlaced { unlink(temporary) } }
    let isWhole = fchmod(descriptor, 0o600) == 0 && writeAll(data, to: descriptor) && flushToDisk(descriptor)
    close(descriptor)
    guard isWhole, rename(temporary, path) == 0 else { return false }
    isPlaced = true
    flushFolder((path as NSString).deletingLastPathComponent)
    return true
  }
}
