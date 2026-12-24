import CoreFoundation
import Foundation

/// One defaults domain, read and written through CFPreferences for the current user on any host, where an
/// app's `UserDefaults.standard` keeps its values. The domain is given, never derived here: the app's own
/// bundle id in the installed app, a re-id'd copy's own id in a synthetic run, a test suite's absolute path in
/// a test. It is MV2's `ProjectMoveDefaultsWriting`: it writes the planned values and returns the text the residue
/// scan reads (`scanText`).
public struct ProjectMoveDefaultsDomain: ProjectMoveDefaultsWriting {
  public let name: String
  public let keys: [ProjectMoveAppDefault]

  /// The keys the mode itself rewrites: never one to delete by hand.
  public var ownedKeys: Set<String> { Set(keys.map(\.key)) }

  public init(name: String, keys: [ProjectMoveAppDefault]) {
    self.name = name
    self.keys = keys
  }

  /// The value stored for `key` in this domain only (no other domain of the search list).
  public func value(forKey key: String) -> Any? {
    CFPreferencesCopyValue(key as CFString, name as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
  }

  /// The defaults part of the plan from what the domain stores now.
  public func plan(_ move: ProjectMove) -> ProjectMoveDefaults {
    ProjectMoveAppDefaults.plan(move, keys: keys, stored: value(forKey:))
  }

  /// Sets each change's `after` value, once every key holds its `before` or its `after` value (a run that goes
  /// on writes the same values again), then reads each one back. Returns `scanText()`.
  public func write(_ changes: [ProjectMoveDefaultsChange]) throws -> String {
    var planned: [(key: String, value: Any, after: String, form: ProjectMoveAppDefault.Form)] = []
    for change in changes {
      guard let form = keys.first(where: { $0.key == change.key })?.form else {
        throw ProjectMoveDefaultsProblem.unknownKey(change.key)
      }
      let now = ProjectMoveAppDefaults.text(of: value(forKey: change.key), form: form)
      guard now == change.before || now == change.after else { throw ProjectMoveDefaultsProblem.changed(change.key) }
      guard let value = ProjectMoveAppDefaults.value(of: change.after, form: form) else {
        throw ProjectMoveDefaultsProblem.unusableValue(change.key)
      }
      planned.append((change.key, value, change.after, form))
    }
    for item in planned {
      CFPreferencesSetValue(
        item.key as CFString, item.value as AnyObject, name as CFString, kCFPreferencesCurrentUser,
        kCFPreferencesAnyHost)
    }
    guard planned.isEmpty || CFPreferencesSynchronize(name as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    else { throw ProjectMoveDefaultsProblem.notSaved(name) }
    for item in planned where ProjectMoveAppDefaults.text(of: value(forKey: item.key), form: item.form) != item.after {
      throw ProjectMoveDefaultsProblem.notWritten(item.key)
    }
    return try scanText()
  }

  /// The domain as `defaults export <domain> -` prints it: an XML property list of every key it stores.
  public func export() throws -> String {
    try Self.xml(storedValues(), domain: name)
  }

  /// What the residue scan reads: the export, with each tab list (the one Data value the mode owns) as its JSON
  /// text instead of base64. Other Data values stay base64: they are not scanned.
  public func scanText() throws -> String {
    try Self.xml(scanForm(storedValues()), domain: name)
  }

  /// The keys whose scan text would still name an old folder (or one of `oldKeys`) once `changes` are written:
  /// the residue scan of `--go` fails on them (sorted). The mode refuses on any before its first change, and
  /// names them when that scan stops a run.
  public func keysNamingOldFolders(
    _ move: ProjectMove, after changes: [ProjectMoveDefaultsChange], oldKeys: [ProjectMoveOldKey] = []
  ) throws -> [String] {
    var values = storedValues()
    for change in changes {
      guard let form = keys.first(where: { $0.key == change.key })?.form,
        let value = ProjectMoveAppDefaults.value(of: change.after, form: form)
      else { throw ProjectMoveDefaultsProblem.unusableValue(change.key) }
      values[change.key] = value
    }
    let scanned = scanForm(values)
    let finder = ResidueText(move: move, oldKeys: oldKeys)
    return try scanned.keys.sorted().filter { key in
      finder.hits(in: Data(try Self.xml([key: scanned[key]!], domain: name).utf8)) > 0
    }
  }

  /// `values` with each tab list's data as its text.
  private func scanForm(_ values: [String: Any]) -> [String: Any] {
    var result = values
    for key in keys where key.form == .tabLists {
      if let data = values[key.key] as? Data { result[key.key] = String(decoding: data, as: UTF8.self) }
    }
    return result
  }

  private func storedValues() -> [String: Any] {
    let keys = CFPreferencesCopyKeyList(name as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    return keys.map {
      (CFPreferencesCopyMultiple($0, name as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as NSDictionary)
        as? [String: Any] ?? [:]
    } ?? [:]
  }

  private static func xml(_ values: [String: Any], domain: String) throws -> String {
    do {
      let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
      return String(decoding: data, as: UTF8.self)
    } catch {
      throw ProjectMoveDefaultsProblem.notExported(domain)
    }
  }
}

/// Why the App's settings were not changed. The run stops there (`defaultsFailed`), with its record.
public enum ProjectMoveDefaultsProblem: Error, Equatable, Sendable, CustomStringConvertible {
  case unknownKey(String)
  case changed(String)
  case unusableValue(String)
  case notSaved(String)
  case notWritten(String)
  case notExported(String)

  public var description: String {
    switch self {
    case .unknownKey(let key): "the plan names \(key), which is not one of the settings it re-keys."
    case .changed(let key): "\(key) changed after the plan was made."
    case .unusableValue(let key): "the planned value of \(key) can't be stored."
    case .notSaved(let domain): "the settings of \(domain) could not be saved."
    case .notWritten(let key): "\(key) does not hold the planned value after the write."
    case .notExported(let domain): "the settings of \(domain) could not be read back."
    }
  }
}
