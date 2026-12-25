import Foundation

/// The filters, hooks and aliases that a folder and its submodules name in their own Git settings, and the settings that
/// turn them off. Names are compared by their bytes, as git does: Swift calls two spellings of "é" equal.
struct GitFolderSettings {
  struct Override: Equatable {
    let key: String
    let value: String
  }

  /// Everything, not `--get-regexp`: a pattern can miss a name that is not UTF-8.
  static let query = ["config", "--list", "--show-scope", "--null"]

  /// The owner's own settings. Any other scope, a new one too, counts as the folder's.
  private static let ownScopes: Set<Data> = Set(["system", "global", "command"].map { Data($0.utf8) })
  /// What `git lfs install --local` writes: Git LFS itself, not a program from the folder.
  private static let gitLFS = Set(
    ["git-lfs clean -- %f", "git-lfs smudge -- %f", "git-lfs filter-process"].map { Data($0.utf8) })

  private var ownFilters: [Data: Data] = [:]
  private var folderFilters: Set<Data> = []
  private var gitLFSFilters: Set<Data> = []
  private var folderHooks: Set<Data> = []
  private var ownAliases: [Data: Data] = [:]
  private var folderAliases: Set<Data> = []
  /// Git LFS starts the programs that `lfs.extension.<name>.clean` names, so it must not start at all.
  private var folderHasLFSExtension = false

  /// Adds one repository's settings: the output of `query`, a scope and an entry in turn, each with a zero byte at
  /// its end. Throws on anything else: a list that is cut short could leave out the one that matters. Git lists the
  /// settings of the command line last, and Corc always gives one (`fileMonitorOff`): without it the list has no end.
  mutating func add(_ output: Data) throws {
    let fields = output.split(separator: 0, omittingEmptySubsequences: false).map { Data($0) }
    guard fields.last?.isEmpty == true, fields.count % 2 == 1, fields.dropLast(2).last == Data("command".utf8) else { throw GitFolderNotReadable.incompleteAnswer }
    for index in stride(from: 0, to: fields.count - 1, by: 2) {
      let entry = fields[index + 1].split(separator: UInt8(ascii: "\n"), maxSplits: 1, omittingEmptySubsequences: false)
      guard !fields[index].isEmpty, let key = entry.first.map({ Data($0) }), !key.isEmpty else {
        throw GitFolderNotReadable.incompleteAnswer
      }
      add(key: key, value: entry.count > 1 ? Data(entry[1]) : Data(), isOwn: Self.ownScopes.contains(fields[index]))
    }
  }

  private mutating func add(key: Data, value: Data, isOwn: Bool) {
    if !isOwn, String(decoding: key, as: UTF8.self).lowercased().hasPrefix("lfs.extension.") { folderHasLFSExtension = true }
    if key.starts(with: Data("alias.".utf8)) {
      // Corc calls only git's own commands, which no alias can replace. But the owner's filter or hook can call
      // `git lfs` where Git LFS is missing, and git then runs the folder's `alias.lfs`. A name outside ASCII is
      // left alone: no reason to stop a read.
      if isOwn { ownAliases[key] = value } else if key.allSatisfy({ $0 < 0x80 }) { folderAliases.insert(key) }
      return
    }
    // `<section>.<name>.<variable>`: git writes the section and the variable in lowercase, and the name can hold dots.
    guard let first = key.firstIndex(of: UInt8(ascii: ".")), let last = key.lastIndex(of: UInt8(ascii: ".")), first < last
    else { return }
    let named = Data(key[..<last])
    switch (String(decoding: key[..<first], as: UTF8.self), String(decoding: key[key.index(after: last)...], as: UTF8.self)) {
    case ("hook", _):
      if !isOwn { folderHooks.insert(named) }
    case ("filter", "clean"), ("filter", "smudge"), ("filter", "process"):
      // "git-lfs", the older "git lfs", or a wrapper of the owner's: with an extension, too many off is safe.
      if String(decoding: key + value, as: UTF8.self).lowercased().contains("lfs") { gitLFSFilters.insert(key) }
      if isOwn {
        ownFilters[key] = value
      } else if !Self.gitLFS.contains(value) {
        folderFilters.insert(key)
      }
    default: break
    }
  }

  /// Sorted by name. A filter in the owner's own settings stays, and wins over the folder's value for the same
  /// name. A hook that the folder names is off, also when the owner has one of that name.
  func overrides() throws -> [Override] {
    var values: [Data: Data] = [:]
    func turnOff(_ filter: Data) {
      values[filter] = Data()
      // A blank filter that is `required` is an error in git.
      if let dot = filter.lastIndex(of: UInt8(ascii: ".")) { values[filter[..<dot] + Data(".required".utf8)] = Data("false".utf8) }
    }
    for filter in folderFilters {
      if let own = ownFilters[filter] { values[filter] = own } else { turnOff(filter) }
    }
    if folderHasLFSExtension { gitLFSFilters.forEach(turnOff) }
    // A blank alias is an error in git, as a missing command is.
    for alias in folderAliases { values[alias] = ownAliases[alias] ?? Data() }
    for hook in folderHooks { values[hook + Data(".enabled".utf8)] = Data("false".utf8) }
    return try values.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map { key, value in
      // `Process` changes the bytes of an "é" in an environment variable: git would then turn off another name.
      guard key.allSatisfy({ $0 < 0x80 }), let value = String(data: value, encoding: .utf8) else {
        throw GitFolderNotReadable.unsupportedName(String(decoding: key, as: UTF8.self))
      }
      return Override(key: String(decoding: key, as: UTF8.self), value: value)
    }
  }
}

/// Corc can't make sure that a folder's own programs stay off, so it did not run git there.
public enum GitFolderNotReadable: Error, Equatable, Sendable, LocalizedError {
  /// The folder's settings name a filter or a hook with other characters than plain ASCII.
  case unsupportedName(String)
  /// Corc could not look at a submodule's folder.
  case submodule(String)
  /// Git would enter this submodule more than once, and perhaps without end.
  case repeatedSubmodule(String)
  /// More levels of submodules than Corc follows.
  case submodulesTooDeep(String)
  /// Git's list of settings or submodules was cut short, or not in the form that Corc knows.
  case incompleteAnswer

  public var errorDescription: String? {
    switch self {
    case .unsupportedName(let setting):
      "Corc did not read this folder's Git state: it can't turn off \(setting) in the folder's Git settings. Corc supports only plain ASCII names there."
    case .repeatedSubmodule(let path):
      "Corc did not run Git in this folder: its submodules lead back to each other at \(path), so Git could go round without end."
    case .submodulesTooDeep(let path):
      "Corc did not run Git in this folder: it has more than \(GitSubmoduleWalk.maximumDepth) levels of submodules, at \(path)."
    case .submodule(let path):
      "Corc did not read this folder's Git state: it can't open the submodule at \(path)."
    case .incompleteAnswer:
      "Corc did not run Git in this folder: Git's answer about the folder's settings or submodules was not complete. Try again."
    }
  }
}
