import AgentBridgeCore
import Foundation

/// Corc's one file in a user's Codex folder (CT-111, issue #57; Codex automation plan CX2, A7, A8, A13). Pure: what a
/// file's bytes and Corc's record of it say. `CodexMessageToolsProfileStore` does the disk work.
///
/// Why a file at all. Codex's `/recap` and its thread title run a temporary thread with
/// `mcp_servers = {commandos = {enabled = false}}` over every other layer, so a server that only `-c` keys define loses
/// its `command` there and the thread can't start ("invalid transport"; 0.164.0 `tui/src/temporary_structured_request.rs`,
/// `docs/evidence/codex-0164-recheck-2026-11-02.md`). A disabled stub in a profile layer gives that entry its `command`:
/// `-p corc-message-tools` plus the pane's `-c` keys and `enabled=true` keeps the tools, and `/recap` and titles work.
///
/// Measured on Codex 0.164.0, and what follows from it:
/// - Under `-p`, Codex's own writes land in this file: on each launch `[tui] screen_reader_detection_done` and
///   `[tui.model_availability_nux]`; on the user's say `/model` (top-level keys ABOVE any comment header), notice
///   choices and the trust answer. So the header can't be "the first line", and the file's bytes change at each launch.
/// - A `-p` whose file is missing is a plain run with no error, so a launch passes `-p` only for state `ours`.
///
/// Who owns what (the lane's D2, updating A7; owner ruling G2): the file is Corc's when a marker line sits anywhere in
/// it AND its `[mcp_servers.commandos]` table is exactly Corc's stub, line for line. A short, exact list of what Codex's
/// bookkeeping writes does not count as the user's (`isBookkeeping`): the key AND its value's shape, with nothing after
/// it. EVERYTHING else does, unknown or future keys, comments and a comment on one of those lines included (fail closed):
/// Remove refuses while such lines exist, and says what is there. A file this reader can't follow for sure is not Corc's.
/// So a mistake here makes Remove refuse; it never makes Remove delete.
public enum CodexMessageToolsProfile: Sendable, Equatable {
  /// Nothing at the path, and no record of a write. A launch that gets the tools writes the file now.
  case notWritten
  /// Corc's file. `userLines`: what it holds beyond Corc's lines and Codex's bookkeeping, in file order.
  case ours(userLines: [String])
  /// Something else is at the path: another file, a link, a folder. Corc never touches it.
  case notOurs
  /// Corc wrote the file and it is gone, by the user's hand or Remove. Never written again until Add the File Again.
  case removedByUser
  /// Corc could not look, could not write, or could not keep its record; the reason is for the status line.
  case unwritable(String)

  /// The name `-p` takes. A plain name: Codex 0.164.0 refuses anything but `[A-Za-z0-9_-]+`.
  public static let profileName = "corc-message-tools"
  /// `<CODEX_HOME>/<name>.config.toml`, where `-p <name>` reads it.
  public static let fileName = "\(profileName).config.toml"

  /// Where the file goes in `codexHome`.
  public static func path(codexHome: String) -> String {
    URL(fileURLWithPath: codexHome, isDirectory: true).appendingPathComponent(fileName).path
  }

  /// A launch passes `-p` only for this state; every other falls back to today's `-c` form.
  public var isOurs: Bool {
    if case .ours = self { return true }
    return false
  }

  // MARK: The file

  /// The ownership marker: this exact comment line, anywhere in the file.
  static let markerLine = "# Corc the Cyborg wrote this file (corc-message-tools)."
  /// Corc's other comment lines, which also never count as the user's.
  static let otherCommentLines = [
    "# It keeps Corc's message tools and Codex's /recap working together in Codex sessions Corc starts.",
    "# Codex can save your /model, notice and folder trust choices here when you run it from Corc.",
    "# To undo this, use Settings > Automation > Remove Corc's Codex File in Corc.",
  ]
  static let stubTable = ["mcp_servers", BridgeTool.serverName]
  /// The stub never runs: it is off, and a pane's `-c` key gives the real command. `/recap`'s entry needs a transport,
  /// and a command that only fails says so if anyone turns the stub on by hand (A8).
  static let stubCommand = "/usr/bin/false"

  /// The file's whole text as Corc writes it.
  public static let contents: String = {
    let header = ([markerLine] + otherCommentLines).joined(separator: "\n")
    return "\(header)\n\(stubHeaderLine)\ncommand = \"\(stubCommand)\"\nenabled = false\n"
  }()

  /// Codex's own bookkeeping, which it adds on every launch: not the user's (the lane's D2). Only what Codex 0.164.0 writes
  /// (`tui/src/screen_reader.rs:95`; `core/src/config/edit.rs:182-200`, model slugs mapped to integers), as measured:
  /// `screen_reader_detection_done = true` in `[tui]`, and `"<model slug>" = <count>` in `[tui.model_availability_nux]`.
  /// Another key, another value, a comment after it: the user's. That covers `animations = false`, which Codex adds beside
  /// the first when it detects a screen reader: Remove refuses and shows it, the safe way to be wrong.
  static func isBookkeeping(table: [String], key: [String], value: String) -> Bool {
    if table == ["tui"] { return key == ["screen_reader_detection_done"] && value == "= true" }
    if table == ["tui", "model_availability_nux"] { return key.count == 1 && isModelSlug(key[0]) && isCount(value) }
    return false
  }

  /// A Codex model slug's shape, such as `gpt-6.1-sol`: lowercase letters, digits, dots and at least one hyphen.
  static func isModelSlug(_ word: String) -> Bool {
    let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
    return word.contains("-") && word.allSatisfy(allowed.contains)
  }

  /// `= <count>` and nothing else: a plain decimal `u32`, as Codex writes it.
  static func isCount(_ value: String) -> Bool {
    guard value.hasPrefix("= ") else { return false }
    let digits = value.dropFirst(2)
    guard let count = UInt32(digits), String(count) == digits else { return false }
    return true
  }

  /// The headers that are bookkeeping too, each this exact line: one with a comment after it is the user's.
  static let bookkeepingHeaderLines = ["[tui]", "[tui.model_availability_nux]"]
  /// The stub's header, this exact line.
  static let stubHeaderLine = "[\(stubTable.joined(separator: "."))]"

  /// What a regular file's bytes are.
  enum FileReading: Sendable, Equatable {
    case ours(userLines: [String])
    case notOurs
  }

  /// Whose the file with these bytes is (see the type). Reads only: nothing here can change a file.
  static func reading(ofFile data: Data) -> FileReading {
    guard let text = String(data: data, encoding: .utf8), let paths = try? TOMLKeyPaths.paths(in: text),
      onlyTheStubNamesOurServer(paths), let lines = TrustTOML.topLevelLines(text)
    else { return .notOurs }
    var walk = FileWalk()
    for raw in lines {
      guard walk.take(TrustTOML.trimmed(raw)) else { return .notOurs }
    }
    return walk.hasMarker && walk.stubIsWhole ? .ours(userLines: walk.userLines) : .notOurs
  }

  /// Every key path in the file that names Corc's server is one of the stub's three, once each: a user's `env` beside
  /// the stub, or the name under a legacy profile's table, makes the file not Corc's (A8: Codex would merge it).
  private static func onlyTheStubNamesOurServer(_ paths: [[String]]) -> Bool {
    let named = paths.filter { path in zip(path, path.dropFirst()).contains { $0 == stubTable[0] && $1 == stubTable[1] } }
    let expected = [stubTable, stubTable + ["command"], stubTable + ["enabled"]]
    return named.count == expected.count && expected.allSatisfy(named.contains)
  }

  /// One pass over the file's top-level lines.
  private struct FileWalk {
    var hasMarker = false
    var userLines: [String] = []
    private var table: [String] = []
    private var hasStubHeader = false
    private var hasStubCommand = false
    private var hasStubEnabled = false

    var stubIsWhole: Bool { hasStubHeader && hasStubCommand && hasStubEnabled }

    /// False when this reader can't follow the line, or the stub isn't exactly Corc's.
    mutating func take(_ line: TrustTOML.Scalars) -> Bool {
      if line.isEmpty { return true }
      let shown = String(String.UnicodeScalarView(line))
      if line.first == "#" {
        if shown == markerLine {
          hasMarker = true
        } else if !otherCommentLines.contains(shown) {
          userLines.append(shown)
        }
        return true
      }
      if line.first == "[" { return takeHeader(line, shown: shown) }
      guard let key = TrustTOML.keyPath(line) else { return false }
      let value = String(String.UnicodeScalarView(key.rest))
      if table == stubTable { return takeStubKey(key.path, value: value) }
      if !isBookkeeping(table: table, key: key.path, value: value) { userLines.append(shown) }
      return true
    }

    private mutating func takeHeader(_ line: TrustTOML.Scalars, shown: String) -> Bool {
      guard let header = CodexProjectTrust.tableHeader(line) else { return false }
      table = header.path
      if table == stubTable {
        // Exactly Corc's line: a comment on it, or `[[…]]`, makes the file not Corc's.
        guard shown == stubHeaderLine, !hasStubHeader else { return false }
        hasStubHeader = true
        return true
      }
      if !bookkeepingHeaderLines.contains(shown) { userLines.append(shown) }
      return true
    }

    /// The stub's keys hold exactly Corc's values; `onlyTheStubNamesOurServer` already refused any other key.
    private mutating func takeStubKey(_ key: [String], value: String) -> Bool {
      switch key {
      case ["command"] where value == "= \"\(stubCommand)\"" && !hasStubCommand:
        hasStubCommand = true
        return true
      case ["enabled"] where value == "= false" && !hasStubEnabled:
        hasStubEnabled = true
        return true
      default:
        return false
      }
    }
  }

  // MARK: The state

  /// What is at the path, read with no link followed (`CodexMessageToolsProfileStore`).
  enum Disk: Sendable, Equatable {
    case missing
    case file(Data)
    /// A link, a folder, anything but a regular file; or a regular file Corc can't read or that is too big to be Corc's.
    case other
    /// Corc can't tell what is there.
    case unreadable(String)
  }

  /// What Corc's data folder says of the file. Never kept in the Codex folder.
  enum Record: String, Sendable, Equatable {
    case neverWritten
    case written
    case removed
    /// The record exists and can't be read: a missing file can't be told from a deleted one.
    case unreadable
    /// The record reads, but it replaced one that didn't and has no word for this folder: the same doubt.
    case forgotten
  }

  /// The state of the path. A file decides by its own bytes, whatever the record says; only a missing one needs the
  /// record, which tells "never written" from "the user took it away".
  static func state(disk: Disk, record: Record, recordProblem: String? = nil) -> CodexMessageToolsProfile {
    switch disk {
    case .file(let data):
      switch reading(ofFile: data) {
      case .ours(let userLines): return .ours(userLines: userLines)
      case .notOurs: return .notOurs
      }
    case .other: return .notOurs
    case .unreadable(let why): return .unwritable(why)
    case .missing:
      switch record {
      case .neverWritten: return .notWritten
      case .written, .removed: return .removedByUser
      case .unreadable:
        return .unwritable(recordProblem ?? "Corc can't read its note about this file, so it won't write the file by itself.")
      case .forgotten:
        return .unwritable("Corc lost its older notes, so it can't tell whether this file was removed. It won't write the file by itself.")
      }
    }
  }

  // MARK: The gate

  /// Whether the owner's own click may write the file: Codex automation is on, or this is a Debug test-home run (the
  /// lane's D1). A launch needs no such check: it writes only when it gets the tools (`Parts.mcpServer`), which the same
  /// flag already decides through the write gate.
  public static func mayAddByHand(codexWritesEnabled: Bool, testHome: String?) -> Bool {
    codexWritesEnabled || testHome != nil
  }
}

/// What Remove did.
public enum CodexProfileRemoval: Sendable, Equatable {
  case removed
  /// Corc's file is gone, and a new file took its name while it went: a Codex session saved a choice. It stays.
  case removedAndNewFileAppeared
  /// The file holds lines Corc did not write: nothing changed. They are here, in file order.
  case refused(userLines: [String])
  /// The file at the path isn't Corc's: nothing changed.
  case notOurs
  /// The file held the user's lines, and a new file took its name while Corc was checking. Neither is touched: the lines
  /// stay in the file at `path`, beside it.
  case setAside(path: String, userLines: [String])
  /// Nothing is there.
  case nothingThere
  case failed(String)
}
