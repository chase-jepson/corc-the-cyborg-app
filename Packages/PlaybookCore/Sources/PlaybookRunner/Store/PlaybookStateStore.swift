import Darwin
import Foundation
import PlaybookCore

/// What `state.json` holds right now.
public enum PlaybookStateReading: Equatable, Sendable {
  /// Every playbook's state. No file yet reads as `.empty`: every playbook Off.
  case readable(PlaybookStates)
  /// The file is there but Corc cannot use it (damaged, written by a newer Corc, a link).
  /// Nothing runs and the file is never overwritten until Move Aside and Start Fresh (A15).
  case unreadable(String)

  public var states: PlaybookStates? {
    if case .readable(let states) = self { return states }
    return nil
  }
}

/// `playbooks/state.json` (plan §3.1): atomic whole-file writes, a schema version, and Move Aside for a
/// file Corc cannot read. Reads need no lock (a write is a rename, so a reader never sees half
/// a file); every write needs the scheduler lock (A7).
public struct PlaybookStateStore: Sendable {
  public let folder: PlaybookDataFolder
  /// Called after a new state is on disk, before it replaces the old one (tests only).
  let beforeReplacing: @Sendable () throws -> Void

  public init(folder: PlaybookDataFolder) {
    self.init(folder: folder, beforeReplacing: {})
  }

  init(folder: PlaybookDataFolder, beforeReplacing: @escaping @Sendable () throws -> Void) {
    self.folder = folder
    self.beforeReplacing = beforeReplacing
  }

  public func read() -> PlaybookStateReading {
    switch AtomicFile.read(folder.stateFile) {
    case .missing: return .readable(.empty)
    case .unusable(let reason): return .unreadable(reason)
    case .data(let data): return Self.decode(data)
    }
  }

  /// Reads the state, applies `change` and writes the result, as one step under the lock. An
  /// unreadable file is never overwritten: `change` does not run and this throws.
  @discardableResult
  public func update(
    holding lock: SchedulerLockHandle, _ change: (PlaybookStates) throws -> PlaybookStates
  ) throws -> PlaybookStates {
    try lock.write(in: folder) {
      let states: PlaybookStates
      switch read() {
      case .unreadable(let reason): throw PlaybookStoreError.unreadableState(reason)
      case .readable(let current): states = current
      }
      let changed = try change(states)
      guard changed != states else { return states }
      try folder.makeFolders(upTo: folder.url)
      try AtomicFile.write(try PlaybookJSON.encoder().encode(changed), to: folder.stateFile, beforeReplacing: beforeReplacing)
      return changed
    }
  }

  /// Move Aside and Start Fresh (A15): renames an unreadable `state.json` to
  /// `state.json.unreadable-<yyyyMMdd-HHmmss>` (a number added if that name is taken). It never
  /// deletes and never replaces another file; every playbook then reads as Off. Refused when the
  /// file reads fine, so a stray call can never wipe working state.
  @discardableResult
  public func moveAside(holding lock: SchedulerLockHandle, now: Date, timeZone: TimeZone = .current) throws -> URL {
    try lock.write(in: folder) {
      guard case .unreadable = read(), AtomicFile.read(folder.stateFile) != .missing else {
        throw PlaybookStoreError.stateIsReadable
      }
      let base = folder.stateFile.path + ".unreadable-" + Self.stamp(now, timeZone: timeZone)
      for attempt in 1...Self.moveAsideAttempts {
        let target = attempt == 1 ? base : "\(base)-\(attempt)"
        if renamex_np(folder.stateFile.path, target, UInt32(RENAME_EXCL)) == 0 { return URL(fileURLWithPath: target) }
        guard errno == EEXIST else { throw PlaybookStoreError.writeFailed(folder.stateFile.path, errno) }
      }
      throw PlaybookStoreError.writeFailed(folder.stateFile.path, EEXIST)
    }
  }

  static let moveAsideAttempts = 100

  static func decode(_ data: Data) -> PlaybookStateReading {
    struct Version: Decodable { let schemaVersion: Int }
    let decoder = PlaybookJSON.decoder()
    guard let version = try? decoder.decode(Version.self, from: data) else {
      return .unreadable("it is not a Playbooks state file")
    }
    guard version.schemaVersion == PlaybookStates.currentSchemaVersion else {
      return .unreadable("it was written by a newer version of Corc (format \(version.schemaVersion))")
    }
    guard let states = try? decoder.decode(PlaybookStates.self, from: data) else {
      return .unreadable("it is damaged")
    }
    guard Set(states.entries.map(\.key)).count == states.entries.count else {
      return .unreadable("it lists a playbook twice")
    }
    return .readable(states)
  }

  static func stamp(_ date: Date, timeZone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    return String(
      format: "%04d%02d%02d-%02d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
      parts.minute ?? 0, parts.second ?? 0)
  }
}
